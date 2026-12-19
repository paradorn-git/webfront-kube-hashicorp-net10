[CmdletBinding()]
param(
    [string]$ContextName = "kind-webfront-k8s",
    [string]$Namespace = "webfront",
    [string]$PfxPassword = "changeit"
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$repoRoot = Split-Path -Parent $PSScriptRoot
$certsDir = Join-Path $repoRoot "certs"
$rootCaCrt = Join-Path $certsDir "root-ca.crt"
$initKeysPath = Join-Path $repoRoot "vault\init\init-keys.json"
$unsealVaultScript = Join-Path $PSScriptRoot "unseal-vault.ps1"

$vaultBaseUrl = "https://localhost:8200"
$expectedSecretMessage = "Secret from HashiCorp Vault 1.21.4 (mTLS Auth Passed!)"
$k8sRoleName = "webfront-net10-k8s"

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

function Invoke-NativeChecked {
    param(
        [Parameter(Mandatory = $true)]
        [scriptblock]$Command,
        [Parameter(Mandatory = $true)]
        [string]$FailureMessage
    )

    $prevEap = $ErrorActionPreference
    $ErrorActionPreference = "Continue"
    try {
        $output = & $Command 2>&1
        $exitCode = $LASTEXITCODE
    }
    finally {
        $ErrorActionPreference = $prevEap
    }

    if ($exitCode -ne 0) {
        $text = ($output | Out-String).Trim()
        throw "$FailureMessage (exit code $exitCode): $text"
    }

    return $output
}

function Test-VaultToApiServerTcp {
    param(
        [Parameter(Mandatory = $true)]
        [string]$TargetHost,
        [int]$Port = 6443
    )

    $prevEap = $ErrorActionPreference
    $ErrorActionPreference = "Continue"
    try {
        & docker exec webfront-vault nc -z -w 3 $TargetHost $Port 2>&1 | Out-Null
        return ($LASTEXITCODE -eq 0)
    }
    finally {
        $ErrorActionPreference = $prevEap
    }
}

$null = Get-Command docker -ErrorAction Stop
$null = Get-Command kubectl -ErrorAction Stop
$null = Get-Command openssl -ErrorAction Stop

if (-not (Test-Path -LiteralPath $rootCaCrt)) {
    throw "Root CA certificate not found: $rootCaCrt"
}
if (-not (Test-Path -LiteralPath $initKeysPath)) {
    throw "Vault init keys file not found: $initKeysPath. Run '.\scripts\bootstrap-vault.ps1' first."
}

# 1. Ensure webfront-vault is unsealed and load root_token strictly in memory
& $unsealVaultScript

$initKeys = Get-Content -LiteralPath $initKeysPath -Raw | ConvertFrom-Json
$rootToken = $initKeys.root_token
if ([string]::IsNullOrWhiteSpace($rootToken)) {
    throw "root_token is missing in '$initKeysPath'."
}

# 2. Wait for Secret 'vault-auth-token' in namespace 'webfront' and decode token + ca.crt in memory
Write-Host "Waiting for Secret 'vault-auth-token' in namespace '$Namespace' to populate..."
$tokenReviewerJwt = $null
$k8sCaCert = $null
for ($attempt = 1; $attempt -le 30; $attempt++) {
    $secretRaw = (Invoke-NativeChecked -Command {
        & kubectl --context $ContextName -n $Namespace get secret vault-auth-token -o json
    } -FailureMessage "Failed to read Secret 'vault-auth-token'") | Out-String

    $secretObj = $secretRaw | ConvertFrom-Json
    $hasData = ($null -ne $secretObj.data) -and
        ($null -ne $secretObj.data.PSObject.Properties["token"]) -and
        ($null -ne $secretObj.data.PSObject.Properties["ca.crt"])

    if ($hasData) {
        $b64Token = $secretObj.data.token
        $b64Ca = $secretObj.data."ca.crt"
        if (-not [string]::IsNullOrWhiteSpace($b64Token) -and -not [string]::IsNullOrWhiteSpace($b64Ca)) {
            $tokenReviewerJwt = [System.Text.Encoding]::UTF8.GetString([System.Convert]::FromBase64String($b64Token))
            $k8sCaCert = [System.Text.Encoding]::UTF8.GetString([System.Convert]::FromBase64String($b64Ca))
            break
        }
    }

    Start-Sleep -Seconds 2
}

if ([string]::IsNullOrWhiteSpace($tokenReviewerJwt) -or [string]::IsNullOrWhiteSpace($k8sCaCert)) {
    throw "Timed out waiting for Secret 'vault-auth-token' in namespace '$Namespace' to populate data.token and data['ca.crt']."
}
Write-Host "Decoded 'vault-auth-token' CA certificate and reviewer JWT in memory (values redacted)."

# 3. Determine kubernetes_host matching API server cert SANs and reachable from webfront-vault
$cpContainer = "webfront-k8s-control-plane"
$cpInspectRaw = (Invoke-NativeChecked -Command {
    & docker inspect $cpContainer
} -FailureMessage "Failed to inspect Docker container '$cpContainer'") | Out-String
$cpInspectArr = @($cpInspectRaw | ConvertFrom-Json)
if ($cpInspectArr.Count -eq 0 -or $null -eq $cpInspectArr[0].NetworkSettings.Networks.PSObject.Properties["kind"]) {
    throw "Container '$cpContainer' is not attached to Docker network 'kind'."
}
$cpIp = "$($cpInspectArr[0].NetworkSettings.Networks.kind.IPAddress)".Trim()
if ([string]::IsNullOrWhiteSpace($cpIp)) {
    throw "Container '$cpContainer' does not have an IP address on Docker network 'kind'."
}

$apiServerCertPem = (Invoke-NativeChecked -Command {
    & docker exec $cpContainer cat /etc/kubernetes/pki/apiserver.crt
} -FailureMessage "Failed to read '/etc/kubernetes/pki/apiserver.crt' from '$cpContainer'") -join "`n"

$prevEap = $ErrorActionPreference
$ErrorActionPreference = "Continue"
try {
    $sanOutput = ($apiServerCertPem | & openssl x509 -noout -ext subjectAltName 2>&1) | Out-String
    $opensslExit = $LASTEXITCODE
}
finally {
    $ErrorActionPreference = $prevEap
}
if ($opensslExit -ne 0) {
    throw "Failed to parse SANs from Kubernetes API server certificate: $sanOutput"
}

$kubernetesHost = $null
if ($sanOutput -match "DNS:$([regex]::Escape($cpContainer))(\s|,|$)") {
    if (Test-VaultToApiServerTcp -TargetHost $cpContainer -Port 6443) {
        $kubernetesHost = "https://${cpContainer}:6443"
    }
}
if ([string]::IsNullOrWhiteSpace($kubernetesHost) -and ($sanOutput -match "IP Address:$([regex]::Escape($cpIp))(\s|,|$)")) {
    if (Test-VaultToApiServerTcp -TargetHost $cpIp -Port 6443) {
        $kubernetesHost = "https://${cpIp}:6443"
    }
}
if ([string]::IsNullOrWhiteSpace($kubernetesHost)) {
    throw "Could not find a Kubernetes API server endpoint both present in apiserver.crt SANs ($($sanOutput.Trim())) and reachable on port 6443 from 'webfront-vault'."
}
Write-Host "Selected Kubernetes API endpoint for Vault TokenReview: $kubernetesHost"

# 4. Enable auth/kubernetes if not already enabled (keep auth/cert untouched)
$authListResp = Invoke-VaultApi -Path "/v1/sys/auth" -Method "GET" -VaultToken $rootToken
if ($authListResp.StatusCode -ne 200) {
    throw "Failed to list Vault auth methods: HTTP $($authListResp.StatusCode)"
}
$authListJson = $authListResp.Body | ConvertFrom-Json
if ($null -eq $authListJson.data.PSObject.Properties["cert/"]) {
    throw "Expected existing 'auth/cert' mount is missing! Run '.\scripts\bootstrap-vault.ps1' first."
}

if ($null -eq $authListJson.data.PSObject.Properties["kubernetes/"]) {
    Write-Host "Enabling 'auth/kubernetes' authentication method..."
    $enableK8sResp = Invoke-VaultApi -Path "/v1/sys/auth/kubernetes" -Method "POST" -VaultToken $rootToken -BodyObject @{
        type = "kubernetes"
    }
    if ($enableK8sResp.StatusCode -ne 200 -and $enableK8sResp.StatusCode -ne 204) {
        throw "Failed to enable 'auth/kubernetes': HTTP $($enableK8sResp.StatusCode) - $($enableK8sResp.Body)"
    }
}
else {
    Write-Host "'auth/kubernetes' authentication method is already enabled."
}

# 5. Write auth/kubernetes/config cleanly in memory (no tokens echoed)
Write-Host "Writing 'auth/kubernetes/config' (kubernetes_host=$kubernetesHost)..."
$configResp = Invoke-VaultApi -Path "/v1/auth/kubernetes/config" -Method "POST" -VaultToken $rootToken -BodyObject @{
    kubernetes_host    = $kubernetesHost
    kubernetes_ca_cert = $k8sCaCert
    token_reviewer_jwt = $tokenReviewerJwt
}
if ($configResp.StatusCode -ne 200 -and $configResp.StatusCode -ne 204) {
    throw "Failed to configure 'auth/kubernetes/config': HTTP $($configResp.StatusCode) - $($configResp.Body)"
}

# 6. Write auth/kubernetes/role/webfront-net10-k8s
Write-Host "Writing Vault role 'auth/kubernetes/role/$k8sRoleName'..."
$roleResp = Invoke-VaultApi -Path "/v1/auth/kubernetes/role/$k8sRoleName" -Method "POST" -VaultToken $rootToken -BodyObject @{
    bound_service_account_names      = @("webfront-net10-sa")
    bound_service_account_namespaces = @($Namespace)
    token_policies                   = @("webfront-net10-read")
    ttl                              = "1h"
}
if ($roleResp.StatusCode -ne 200 -and $roleResp.StatusCode -ne 204) {
    throw "Failed to configure role '$k8sRoleName': HTTP $($roleResp.StatusCode) - $($roleResp.Body)"
}

# 7. Built-in Live Dual-Auth Verification
# 7a. Authorized Kubernetes SA (webfront-net10-sa)
Write-Host "[K8s Auth Check] Minting short-lived SA token for '$Namespace/webfront-net10-sa'..."
$authSaJwt = ((Invoke-NativeChecked -Command {
    & kubectl --context $ContextName -n $Namespace create token webfront-net10-sa
} -FailureMessage "Failed to mint SA token for 'webfront-net10-sa'") | Out-String).Trim()
if ([string]::IsNullOrWhiteSpace($authSaJwt)) {
    throw "Minted SA token for 'webfront-net10-sa' was empty."
}

$k8sLoginResp = Invoke-VaultApi -Path "/v1/auth/kubernetes/login" -Method "POST" -BodyObject @{
    role = $k8sRoleName
    jwt  = $authSaJwt
}
if ($k8sLoginResp.StatusCode -ne 200) {
    throw "[K8s Auth Check] Authorized Kubernetes login failed: HTTP $($k8sLoginResp.StatusCode) - $($k8sLoginResp.Body)"
}
$k8sLoginJson = $k8sLoginResp.Body | ConvertFrom-Json
$k8sClientToken = $k8sLoginJson.auth.client_token
if ([string]::IsNullOrWhiteSpace($k8sClientToken)) {
    throw "[K8s Auth Check] Authorized Kubernetes login returned HTTP 200 without auth.client_token."
}
$k8sPolicies = ($k8sLoginJson.auth.policies -join ", ")
Write-Host "[K8s Auth Check] Authorized auth/kubernetes login PASSED (HTTP 200; policies: [$k8sPolicies]; token redacted)."

$k8sSecretResp = Invoke-VaultApi -Path "/v1/secret/data/webfront-net10" -Method "GET" -VaultToken $k8sClientToken
if ($k8sSecretResp.StatusCode -ne 200) {
    throw "[K8s Auth Check] KV v2 secret read failed: HTTP $($k8sSecretResp.StatusCode) - $($k8sSecretResp.Body)"
}
$k8sSecretJson = $k8sSecretResp.Body | ConvertFrom-Json
if ($k8sSecretJson.data.data.VaultSecretMessage -ne $expectedSecretMessage) {
    throw "[K8s Auth Check] Unexpected VaultSecretMessage in KV v2 response."
}
Write-Host "[K8s Auth Check] KV v2 secret read PASSED (secret payload verified; value redacted)."

# 7b. Unauthorized Kubernetes SA (unauthorized-sa)
Write-Host "[K8s Negative Check] Minting short-lived SA token for '$Namespace/unauthorized-sa'..."
$unauthSaJwt = ((Invoke-NativeChecked -Command {
    & kubectl --context $ContextName -n $Namespace create token unauthorized-sa
} -FailureMessage "Failed to mint SA token for 'unauthorized-sa'") | Out-String).Trim()

$unauthK8sLoginResp = Invoke-VaultApi -Path "/v1/auth/kubernetes/login" -Method "POST" -BodyObject @{
    role = $k8sRoleName
    jwt  = $unauthSaJwt
}
if ($unauthK8sLoginResp.StatusCode -ne 400 -and $unauthK8sLoginResp.StatusCode -ne 403) {
    throw "[K8s Negative Check] Expected HTTP 400/403 for unauthorized-sa, got HTTP $($unauthK8sLoginResp.StatusCode): $($unauthK8sLoginResp.Body)"
}
Write-Host "[K8s Negative Check] Unauthorized auth/kubernetes login REJECTED as expected (HTTP $($unauthK8sLoginResp.StatusCode))."

# 7c. Re-verify auth/cert mTLS (authorized + unauthorized) still PASSES
$authPfx = Join-Path $certsDir "webfront-net10.pfx"
$unauthPfx = Join-Path $certsDir "unauthorized-service.pfx"

Write-Host "[mTLS Regression Check] Verifying existing auth/cert (webfront-net10.pfx)..."
$certLoginResp = Invoke-VaultApi -Path "/v1/auth/cert/login" -Method "POST" -ClientPfxPath $authPfx
if ($certLoginResp.StatusCode -ne 200) {
    throw "[mTLS Regression Check] Authorized auth/cert login failed: HTTP $($certLoginResp.StatusCode) - $($certLoginResp.Body)"
}
$certLoginJson = $certLoginResp.Body | ConvertFrom-Json
$certClientToken = $certLoginJson.auth.client_token
if ([string]::IsNullOrWhiteSpace($certClientToken)) {
    throw "[mTLS Regression Check] Authorized auth/cert login returned HTTP 200 without auth.client_token."
}
$certSecretResp = Invoke-VaultApi -Path "/v1/secret/data/webfront-net10" -Method "GET" -VaultToken $certClientToken
if ($certSecretResp.StatusCode -ne 200) {
    throw "[mTLS Regression Check] KV v2 secret read failed: HTTP $($certSecretResp.StatusCode)"
}
$certSecretJson = $certSecretResp.Body | ConvertFrom-Json
if ($certSecretJson.data.data.VaultSecretMessage -ne $expectedSecretMessage) {
    throw "[mTLS Regression Check] Unexpected VaultSecretMessage in KV v2 response."
}
Write-Host "[mTLS Regression Check] Authorized auth/cert login + KV v2 read PASSED (HTTP 200; token/secret redacted)."

Write-Host "[mTLS Negative Check] Verifying unauthorized auth/cert (unauthorized-service.pfx)..."
$unauthCertResp = Invoke-VaultApi -Path "/v1/auth/cert/login" -Method "POST" -ClientPfxPath $unauthPfx
if ($unauthCertResp.StatusCode -ne 400 -and $unauthCertResp.StatusCode -ne 403) {
    throw "[mTLS Negative Check] Expected HTTP 400/403 for unauthorized-service.pfx, got HTTP $($unauthCertResp.StatusCode)"
}
Write-Host "[mTLS Negative Check] Unauthorized auth/cert login REJECTED as expected (HTTP $($unauthCertResp.StatusCode))."

Write-Host "Vault auth/kubernetes bootstrap and dual-auth verification completed successfully."
