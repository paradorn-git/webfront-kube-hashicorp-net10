# Mode 3 (Direct mTLS + PKCS#12 .pfx File): Starts Vault 1.21.4, initializes/unseals,
# enables KV v2 ('secret/webfront-net10'), writes 'webfront-net10-read' policy, and configures
# 'auth/cert' for CN=webfront-net10.iis.local. Verifies authorized/unauthorized .pfx mTLS logins.
[CmdletBinding()]
param(
    [switch]$ForceCerts,
    [switch]$VerifyPersistence,
    [string]$PfxPassword = "changeit"
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$repoRoot = Split-Path -Parent $PSScriptRoot
$certsDir = Join-Path $repoRoot "certs"
$vaultDataDir = Join-Path $repoRoot "vault\data"
$vaultInitDir = Join-Path $repoRoot "vault\init"
$initKeysPath = Join-Path $vaultInitDir "init-keys.json"
$policyPath = Join-Path $repoRoot "vault\policies\webfront-net10-read.hcl"

$generateCertsScript = Join-Path $PSScriptRoot "generate-certs.ps1"
$unsealVaultScript = Join-Path $PSScriptRoot "unseal-vault.ps1"

$vaultBaseUrl = "https://localhost:8200"
$expectedSecretMessage = "Secret from HashiCorp Vault 1.21.4 (mTLS Auth Passed!)"

if (-not ("Webfront.VaultHttpClient" -as [type])) {
    Add-Type -TypeDefinition @"
using System;
using System.IO;
using System.Net;
using System.Net.Security;
using System.Security.Cryptography.X509Certificates;
using System.Text;

namespace Webfront
{
    public sealed class VaultHttpResponse
    {
        public int StatusCode { get; set; }
        public string Body { get; set; }
    }

    public static class VaultHttpClient
    {
        public static VaultHttpResponse Send(
            string url,
            string method,
            string rootCaPath,
            string clientPfxPath,
            string clientPfxPassword,
            string vaultToken,
            string jsonBody,
            int timeoutMs)
        {
            ServicePointManager.SecurityProtocol |= SecurityProtocolType.Tls12;

            X509Certificate2 rootCa = new X509Certificate2(rootCaPath);
            X509Certificate2 clientCert = null;

            try
            {
                HttpWebRequest request = (HttpWebRequest)WebRequest.Create(url);
                request.Method = method;
                request.Timeout = timeoutMs;
                request.ReadWriteTimeout = timeoutMs;
                request.KeepAlive = false;
                request.ConnectionGroupName = Guid.NewGuid().ToString("N");
                request.ServicePoint.Expect100Continue = false;
                request.Accept = "application/json";

                if (!string.IsNullOrEmpty(vaultToken))
                {
                    request.Headers["X-Vault-Token"] = vaultToken;
                }

                if (!string.IsNullOrEmpty(clientPfxPath))
                {
                    clientCert = new X509Certificate2(
                        clientPfxPath,
                        clientPfxPassword ?? string.Empty,
                        X509KeyStorageFlags.UserKeySet);
                    request.ClientCertificates.Add(clientCert);
                }

                request.ServerCertificateValidationCallback = (sender, certificate, chain, sslPolicyErrors) =>
                {
                    if (certificate == null)
                    {
                        return false;
                    }

                    if ((sslPolicyErrors & SslPolicyErrors.RemoteCertificateNameMismatch) != 0 ||
                        (sslPolicyErrors & SslPolicyErrors.RemoteCertificateNotAvailable) != 0)
                    {
                        return false;
                    }

                    X509Certificate2 serverCert = new X509Certificate2(certificate);
                    using (X509Chain customChain = new X509Chain())
                    {
                        customChain.ChainPolicy.RevocationMode = X509RevocationMode.NoCheck;
                        customChain.ChainPolicy.VerificationFlags = X509VerificationFlags.AllowUnknownCertificateAuthority;
                        customChain.ChainPolicy.ExtraStore.Add(rootCa);

                        if (!customChain.Build(serverCert))
                        {
                            return false;
                        }

                        if (customChain.ChainElements.Count == 0)
                        {
                            return false;
                        }

                        X509Certificate2 chainRoot = customChain.ChainElements[customChain.ChainElements.Count - 1].Certificate;
                        return string.Equals(chainRoot.Thumbprint, rootCa.Thumbprint, StringComparison.OrdinalIgnoreCase);
                    }
                };

                if (!string.IsNullOrEmpty(jsonBody))
                {
                    byte[] payload = Encoding.UTF8.GetBytes(jsonBody);
                    request.ContentType = "application/json";
                    request.ContentLength = payload.Length;
                    using (Stream reqStream = request.GetRequestStream())
                    {
                        reqStream.Write(payload, 0, payload.Length);
                    }
                }
                else if (string.Equals(method, "POST", StringComparison.OrdinalIgnoreCase) ||
                         string.Equals(method, "PUT", StringComparison.OrdinalIgnoreCase))
                {
                    request.ContentLength = 0;
                }

                try
                {
                    using (HttpWebResponse response = (HttpWebResponse)request.GetResponse())
                    {
                        return ReadResponse(response);
                    }
                }
                catch (WebException ex)
                {
                    HttpWebResponse errorResponse = ex.Response as HttpWebResponse;
                    if (errorResponse != null)
                    {
                        using (errorResponse)
                        {
                            return ReadResponse(errorResponse);
                        }
                    }

                    throw;
                }
            }
            finally
            {
                if (clientCert != null)
                {
                    clientCert.Dispose();
                }
                rootCa.Dispose();
            }
        }

        private static VaultHttpResponse ReadResponse(HttpWebResponse response)
        {
            string body = string.Empty;
            using (Stream respStream = response.GetResponseStream())
            {
                if (respStream != null)
                {
                    using (StreamReader reader = new StreamReader(respStream, Encoding.UTF8))
                    {
                        body = reader.ReadToEnd();
                    }
                }
            }

            return new VaultHttpResponse
            {
                StatusCode = (int)response.StatusCode,
                Body = body
            };
        }
    }
}
"@
}

function Invoke-VaultApi {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Path,
        [string]$Method = "GET",
        [string]$ClientPfxPath = $null,
        [string]$VaultToken = $null,
        [object]$BodyObject = $null,
        [int]$TimeoutMs = 10000
    )

    $rootCaCrt = Join-Path $certsDir "root-ca.crt"
    $jsonBody = $null
    if ($null -ne $BodyObject) {
        $jsonBody = $BodyObject | ConvertTo-Json -Depth 10 -Compress
    }

    return [Webfront.VaultHttpClient]::Send(
        "$vaultBaseUrl$Path",
        $Method,
        $rootCaCrt,
        $ClientPfxPath,
        $PfxPassword,
        $VaultToken,
        $jsonBody,
        $TimeoutMs
    )
}

function Wait-VaultHealth {
    param(
        [int]$MaxAttempts = 30,
        [int]$DelaySeconds = 2
    )

    $validHealthCodes = @(200, 429, 472, 473, 501, 503)
    for ($attempt = 1; $attempt -le $MaxAttempts; $attempt++) {
        try {
            $resp = Invoke-VaultApi -Path "/v1/sys/health" -Method "GET" -TimeoutMs 3000
            if ($validHealthCodes -contains $resp.StatusCode) {
                Write-Host "Vault health endpoint reachable (HTTP $($resp.StatusCode))."
                return $resp.StatusCode
            }
        }
        catch {
            # Vault TLS listener still starting up
        }

        Start-Sleep -Seconds $DelaySeconds
    }

    throw "Timed out waiting for Vault health endpoint at $vaultBaseUrl/v1/sys/health."
}

function Invoke-AuthorizedMtlsVerification {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Label
    )

    $authCrt = Join-Path $certsDir "webfront-net10.crt"
    $authKey = Join-Path $certsDir "webfront-net10.key"
    $authPfx = Join-Path $certsDir "webfront-net10.pfx"
    foreach ($file in @($authCrt, $authKey, $authPfx)) {
        if (-not (Test-Path -LiteralPath $file)) {
            throw "Required authorized client cert artifact missing: $file"
        }
    }

    Write-Host "[$Label] Testing authorized mTLS login (CN=webfront-net10.iis.local)..."
    $loginResp = Invoke-VaultApi -Path "/v1/auth/cert/login" -Method "POST" -ClientPfxPath $authPfx
    if ($loginResp.StatusCode -ne 200) {
        throw "[$Label] Authorized mTLS login failed: HTTP $($loginResp.StatusCode) - $($loginResp.Body)"
    }

    $loginJson = $loginResp.Body | ConvertFrom-Json
    $clientToken = $loginJson.auth.client_token
    if ([string]::IsNullOrWhiteSpace($clientToken)) {
        throw "[$Label] Authorized mTLS login returned HTTP 200 without auth.client_token."
    }

    $policies = ($loginJson.auth.policies -join ", ")
    Write-Host "[$Label] Authorized mTLS login PASSED (HTTP 200; policies: [$policies]; token redacted)."

    $secretResp = Invoke-VaultApi -Path "/v1/secret/data/webfront-net10" -Method "GET" -VaultToken $clientToken
    if ($secretResp.StatusCode -ne 200) {
        throw "[$Label] KV v2 secret read failed: HTTP $($secretResp.StatusCode) - $($secretResp.Body)"
    }

    $secretJson = $secretResp.Body | ConvertFrom-Json
    $data = $secretJson.data.data
    if ($data.VaultSecretMessage -ne $expectedSecretMessage) {
        throw "[$Label] Unexpected VaultSecretMessage: '$($data.VaultSecretMessage)'"
    }

    Write-Host "[$Label] KV v2 read PASSED (VaultSecretMessage='$($data.VaultSecretMessage)', SecretSource='$($data.SecretSource)', ServiceIdentity='$($data.ServiceIdentity)')."
}

function Invoke-UnauthorizedMtlsVerification {
    $unauthCrt = Join-Path $certsDir "unauthorized-service.crt"
    $unauthKey = Join-Path $certsDir "unauthorized-service.key"
    $unauthPfx = Join-Path $certsDir "unauthorized-service.pfx"
    foreach ($file in @($unauthCrt, $unauthKey, $unauthPfx)) {
        if (-not (Test-Path -LiteralPath $file)) {
            throw "Required unauthorized client cert artifact missing: $file"
        }
    }

    Write-Host "[Negative Test] Testing unauthorized mTLS login (CN=unauthorized-service.iis.local)..."
    $loginResp = Invoke-VaultApi -Path "/v1/auth/cert/login" -Method "POST" -ClientPfxPath $unauthPfx
    if ($loginResp.StatusCode -ne 400 -and $loginResp.StatusCode -ne 403) {
        throw "[Negative Test] Expected HTTP 400/403 for unauthorized cert, but received HTTP $($loginResp.StatusCode): $($loginResp.Body)"
    }

    Write-Host "[Negative Test] Unauthorized mTLS login REJECTED as expected (HTTP $($loginResp.StatusCode))."
}

# 1. Ensure PKI certificates exist (or regenerate if -ForceCerts / missing)
$expectedCertFiles = @(
    "root-ca.key", "root-ca.crt",
    "vault-server.key", "vault-server.crt",
    "webfront-net10.key", "webfront-net10.crt", "webfront-net10.pfx",
    "unauthorized-service.key", "unauthorized-service.crt", "unauthorized-service.pfx"
)
$missingCert = $false
foreach ($name in $expectedCertFiles) {
    if (-not (Test-Path -LiteralPath (Join-Path $certsDir $name))) {
        $missingCert = $true
        break
    }
}

$shouldForceCerts = $ForceCerts -or $missingCert
& $generateCertsScript -Force:$shouldForceCerts -PfxPassword $PfxPassword

# 2. Ensure runtime directories exist and start Docker Compose Vault service
foreach ($dir in @($vaultDataDir, $vaultInitDir)) {
    if (-not (Test-Path -LiteralPath $dir)) {
        New-Item -ItemType Directory -Path $dir | Out-Null
    }
}

Push-Location $repoRoot
try {
    Write-Host "Starting HashiCorp Vault 1.21.4 container via Docker Compose..."
    if ($ForceCerts) {
        & docker compose up -d --force-recreate
    }
    else {
        & docker compose up -d
    }
    if ($LASTEXITCODE -ne 0) {
        throw "docker compose up -d failed with exit code $LASTEXITCODE."
    }

    $null = Wait-VaultHealth

    # 3. Initialize Vault if uninitialized
    $initCheckResp = Invoke-VaultApi -Path "/v1/sys/init" -Method "GET"
    if ($initCheckResp.StatusCode -ne 200) {
        throw "Failed to check Vault initialization state: HTTP $($initCheckResp.StatusCode)"
    }

    $initState = $initCheckResp.Body | ConvertFrom-Json
    if (-not $initState.initialized) {
        Write-Host "Initializing Vault (key-shares=1, key-threshold=1)..."
        $prevEap = $ErrorActionPreference
        $ErrorActionPreference = "Continue"
        try {
            $initOutput = & docker exec `
                -e VAULT_ADDR=https://127.0.0.1:8200 `
                -e VAULT_CACERT=/vault/certs/root-ca.crt `
                webfront-vault vault operator init -key-shares=1 -key-threshold=1 -format=json
            $initExitCode = $LASTEXITCODE
        }
        finally {
            $ErrorActionPreference = $prevEap
        }

        if ($initExitCode -ne 0) {
            throw "vault operator init failed with exit code $initExitCode."
        }

        $initJsonText = ($initOutput -join "`n").Trim()
        [System.IO.File]::WriteAllText($initKeysPath, $initJsonText, [System.Text.UTF8Encoding]::new($false))
        Write-Host "Vault initialized. Keys saved to git-ignored path: vault/init/init-keys.json (contents redacted)."
    }
    else {
        Write-Host "Vault is already initialized."
        if (-not (Test-Path -LiteralPath $initKeysPath)) {
            throw "Vault is initialized, but '$initKeysPath' is missing."
        }
    }

    # 4. Unseal Vault
    & $unsealVaultScript

    # 5. Load root_token in-memory (never printed)
    $initKeys = Get-Content -LiteralPath $initKeysPath -Raw | ConvertFrom-Json
    $rootToken = $initKeys.root_token
    if ([string]::IsNullOrWhiteSpace($rootToken)) {
        throw "root_token is missing in '$initKeysPath'."
    }

    # 6. Enable KV v2 at secret/ (idempotent)
    $mountsResp = Invoke-VaultApi -Path "/v1/sys/mounts" -Method "GET" -VaultToken $rootToken
    if ($mountsResp.StatusCode -ne 200) {
        throw "Failed to list Vault secret mounts: HTTP $($mountsResp.StatusCode)"
    }
    $mountsJson = $mountsResp.Body | ConvertFrom-Json
    $secretMount = $mountsJson.data.PSObject.Properties["secret/"]
    if ($null -eq $secretMount) {
        Write-Host "Enabling KV v2 secrets engine at 'secret/'..."
        $enableKvResp = Invoke-VaultApi -Path "/v1/sys/mounts/secret" -Method "POST" -VaultToken $rootToken -BodyObject @{
            type    = "kv"
            options = @{ version = "2" }
        }
        if ($enableKvResp.StatusCode -ne 200 -and $enableKvResp.StatusCode -ne 204) {
            throw "Failed to enable KV v2 at 'secret/': HTTP $($enableKvResp.StatusCode) - $($enableKvResp.Body)"
        }
    }
    else {
        Write-Host "KV secrets engine already enabled at 'secret/'."
    }

    # 7. Write initial secret at secret/webfront-net10
    Write-Host "Writing initial secret at 'secret/webfront-net10'..."
    $putSecretResp = Invoke-VaultApi -Path "/v1/secret/data/webfront-net10" -Method "POST" -VaultToken $rootToken -BodyObject @{
        data = @{
            VaultSecretMessage = $expectedSecretMessage
            SecretSource       = "HashiCorp Vault 1.21.4 KV v2"
            ServiceIdentity    = "webfront-net10.iis.local"
        }
    }
    if ($putSecretResp.StatusCode -ne 200 -and $putSecretResp.StatusCode -ne 204) {
        throw "Failed to write secret at 'secret/webfront-net10': HTTP $($putSecretResp.StatusCode) - $($putSecretResp.Body)"
    }

    # 8. Write policy webfront-net10-read from HCL file
    if (-not (Test-Path -LiteralPath $policyPath)) {
        throw "Policy file not found: $policyPath"
    }
    Write-Host "Writing Vault policy 'webfront-net10-read'..."
    $prevEap = $ErrorActionPreference
    $ErrorActionPreference = "Continue"
    try {
        Get-Content -LiteralPath $policyPath -Raw | & docker exec -i `
            -e VAULT_ADDR=https://127.0.0.1:8200 `
            -e VAULT_CACERT=/vault/certs/root-ca.crt `
            -e VAULT_TOKEN=$rootToken `
            webfront-vault vault policy write webfront-net10-read -
        $policyExitCode = $LASTEXITCODE
    }
    finally {
        $ErrorActionPreference = $prevEap
    }
    if ($policyExitCode -ne 0) {
        throw "Failed to write policy 'webfront-net10-read' (exit code $policyExitCode)."
    }

    # 9. Enable auth/cert (idempotent)
    $authListResp = Invoke-VaultApi -Path "/v1/sys/auth" -Method "GET" -VaultToken $rootToken
    if ($authListResp.StatusCode -ne 200) {
        throw "Failed to list Vault auth methods: HTTP $($authListResp.StatusCode)"
    }
    $authListJson = $authListResp.Body | ConvertFrom-Json
    $certAuthMount = $authListJson.data.PSObject.Properties["cert/"]
    if ($null -eq $certAuthMount) {
        Write-Host "Enabling 'auth/cert' authentication method..."
        $enableAuthResp = Invoke-VaultApi -Path "/v1/sys/auth/cert" -Method "POST" -VaultToken $rootToken -BodyObject @{
            type = "cert"
        }
        if ($enableAuthResp.StatusCode -ne 200 -and $enableAuthResp.StatusCode -ne 204) {
            throw "Failed to enable auth/cert: HTTP $($enableAuthResp.StatusCode) - $($enableAuthResp.Body)"
        }
    }
    else {
        Write-Host "'auth/cert' authentication method is already enabled."
    }

    # 10. Configure auth/cert/certs/webfront-net10
    Write-Host "Configuring 'auth/cert/certs/webfront-net10' (Root CA + allowed_common_names=webfront-net10.iis.local)..."
    $prevEap = $ErrorActionPreference
    $ErrorActionPreference = "Continue"
    try {
        & docker exec `
            -e VAULT_ADDR=https://127.0.0.1:8200 `
            -e VAULT_CACERT=/vault/certs/root-ca.crt `
            -e VAULT_TOKEN=$rootToken `
            webfront-vault vault write auth/cert/certs/webfront-net10 `
            certificate=@/vault/certs/root-ca.crt `
            allowed_common_names="webfront-net10.iis.local" `
            token_policies="webfront-net10-read"
        $writeCertExitCode = $LASTEXITCODE
    }
    finally {
        $ErrorActionPreference = $prevEap
    }

    if ($writeCertExitCode -ne 0) {
        throw "Failed to configure auth/cert/certs/webfront-net10 (exit code $writeCertExitCode)."
    }

    # 11. Built-in verification checks
    Invoke-AuthorizedMtlsVerification -Label "Bootstrap Check"
    Invoke-UnauthorizedMtlsVerification

    # 12. Optional persistence verification across container restart
    if ($VerifyPersistence) {
        Write-Host "[Persistence Check] Restarting Vault container via 'docker compose restart'..."
        & docker compose restart
        if ($LASTEXITCODE -ne 0) {
            throw "docker compose restart failed with exit code $LASTEXITCODE."
        }

        $null = Wait-VaultHealth
        & $unsealVaultScript
        Invoke-AuthorizedMtlsVerification -Label "Persistence Check"
    }

    Write-Host "Vault bootstrap and verification completed successfully."
}
finally {
    Pop-Location
}
