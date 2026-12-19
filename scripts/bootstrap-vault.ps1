<#
.SYNOPSIS
    Bootstraps HashiCorp Vault 1.21.4 for Mode 2 (Direct mTLS + Windows Certificate Store).

.DESCRIPTION
    Idempotently ensures local PKI certificates exist, starts the Vault Docker Compose container,
    initializes and unseals Vault, enables KV v2 at secret/, seeds secret/webfront-net10, uploads
    the webfront-net10-read policy, enables auth/cert with role webfront-net10, and verifies both
    authorized and unauthorized mTLS login via `docker exec webfront-vault`.
#>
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

$vaultContainer = "webfront-vault"
$vaultInternalAddr = "https://127.0.0.1:8200"
$vaultInternalCa = "/vault/certs/root-ca.crt"
$expectedSecretMessage = "Secret from HashiCorp Vault 1.21.4 (mTLS Auth Passed!)"

function Invoke-VaultCli {
    param(
        [Parameter(Mandatory = $true)]
        [string[]]$Arguments,

        [string]$VaultToken = $null,

        [string]$StdinContent = $null,

        [switch]$IgnoreExitCode
    )

    $dockerArgs = @("exec")
    if ($null -ne $StdinContent) {
        $dockerArgs += "-i"
    }
    $dockerArgs += @(
        "-e", "VAULT_ADDR=$vaultInternalAddr",
        "-e", "VAULT_CACERT=$vaultInternalCa"
    )
    if (-not [string]::IsNullOrWhiteSpace($VaultToken)) {
        $dockerArgs += @("-e", "VAULT_TOKEN=$VaultToken")
    }
    $dockerArgs += $vaultContainer
    $dockerArgs += "vault"
    $dockerArgs += $Arguments

    $prevEap = $ErrorActionPreference
    $ErrorActionPreference = "Continue"
    try {
        if ($null -ne $StdinContent) {
            $output = $StdinContent | & docker @dockerArgs 2>&1
        }
        else {
            $output = & docker @dockerArgs 2>&1
        }
        $exitCode = $LASTEXITCODE
    }
    finally {
        $ErrorActionPreference = $prevEap
    }

    $outputText = (@($output) | ForEach-Object { "$_" }) -join "`n"
    if (-not $IgnoreExitCode -and $exitCode -ne 0) {
        $redacted = [regex]::Replace($outputText, 'hvs\.[A-Za-z0-9_-]+', '[REDACTED_VAULT_TOKEN]')
        throw "Vault CLI failed (exit code $exitCode): vault $($Arguments -join ' ')`n$redacted"
    }

    return [pscustomobject]@{
        ExitCode = $exitCode
        Output   = $outputText.Trim()
    }
}

function Wait-VaultStatus {
    param(
        [int]$MaxAttempts = 30,
        [int]$DelaySeconds = 2
    )

    for ($attempt = 1; $attempt -le $MaxAttempts; $attempt++) {
        $res = Invoke-VaultCli -Arguments @("status", "-format=json") -IgnoreExitCode
        # Vault CLI exit codes: 0=unsealed, 2=sealed (uninitialized also returns 2 with initialized=false)
        if (($res.ExitCode -eq 0 -or $res.ExitCode -eq 2) -and -not [string]::IsNullOrWhiteSpace($res.Output)) {
            $status = $res.Output | ConvertFrom-Json
            Write-Host "Vault listener reachable (initialized=$($status.initialized), sealed=$($status.sealed), version=$($status.version))."
            return $status
        }

        Start-Sleep -Seconds $DelaySeconds
    }

    throw "Timed out waiting for Vault status inside container '$vaultContainer'."
}

function Invoke-AuthorizedMtlsVerification {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Label
    )

    foreach ($file in @("webfront-net10.crt", "webfront-net10.key")) {
        $fullPath = Join-Path $certsDir $file
        if (-not (Test-Path -LiteralPath $fullPath)) {
            throw "Required authorized client cert artifact missing: $fullPath"
        }
    }

    Write-Host "[$Label] Testing authorized mTLS login via docker exec (CN=webfront-net10.iis.local)..."
    $loginRes = Invoke-VaultCli -Arguments @(
        "write", "-format=json", "auth/cert/login",
        "-client-cert=/vault/certs/webfront-net10.crt",
        "-client-key=/vault/certs/webfront-net10.key",
        "name=webfront-net10"
    ) -IgnoreExitCode

    if ($loginRes.ExitCode -ne 0) {
        throw "[$Label] Authorized mTLS login failed (exit code $($loginRes.ExitCode))."
    }

    $loginJson = $loginRes.Output | ConvertFrom-Json
    $clientToken = $loginJson.auth.client_token
    if ([string]::IsNullOrWhiteSpace($clientToken)) {
        throw "[$Label] Authorized mTLS login returned without auth.client_token."
    }

    $policies = ($loginJson.auth.policies -join ", ")
    Write-Host "[$Label] Authorized mTLS login PASSED (policies: [$policies]; token redacted)."

    $secretRes = Invoke-VaultCli -Arguments @("kv", "get", "-format=json", "secret/webfront-net10") -VaultToken $clientToken
    $secretJson = $secretRes.Output | ConvertFrom-Json
    $data = $secretJson.data.data
    if ($data.VaultSecretMessage -ne $expectedSecretMessage) {
        throw "[$Label] Unexpected VaultSecretMessage length=$($data.VaultSecretMessage.Length)."
    }

    Write-Host "[$Label] KV v2 read PASSED (secretLen=$($data.VaultSecretMessage.Length), SecretSource='$($data.SecretSource)', ServiceIdentity='$($data.ServiceIdentity)')."
}

function Invoke-UnauthorizedMtlsVerification {
    foreach ($file in @("unauthorized-service.crt", "unauthorized-service.key")) {
        $fullPath = Join-Path $certsDir $file
        if (-not (Test-Path -LiteralPath $fullPath)) {
            throw "Required unauthorized client cert artifact missing: $fullPath"
        }
    }

    Write-Host "[Negative Test] Testing unauthorized mTLS login via docker exec (CN=unauthorized-service.iis.local)..."
    $loginRes = Invoke-VaultCli -Arguments @(
        "write", "-format=json", "auth/cert/login",
        "-client-cert=/vault/certs/unauthorized-service.crt",
        "-client-key=/vault/certs/unauthorized-service.key",
        "name=webfront-net10"
    ) -IgnoreExitCode

    if ($loginRes.ExitCode -eq 0) {
        throw "[Negative Test] Unauthorized client cert was unexpectedly ACCEPTED."
    }

    Write-Host "[Negative Test] Unauthorized mTLS login REJECTED as expected (exit code $($loginRes.ExitCode))."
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

    $initState = Wait-VaultStatus

    # 3. Initialize Vault if uninitialized
    if (-not $initState.initialized) {
        Write-Host "Initializing Vault (key-shares=1, key-threshold=1)..."
        $initRes = Invoke-VaultCli -Arguments @("operator", "init", "-key-shares=1", "-key-threshold=1", "-format=json")
        [System.IO.File]::WriteAllText($initKeysPath, $initRes.Output, [System.Text.UTF8Encoding]::new($false))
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
    $secretsListRes = Invoke-VaultCli -Arguments @("secrets", "list", "-format=json") -VaultToken $rootToken
    $secretsJson = $secretsListRes.Output | ConvertFrom-Json
    if ($null -eq $secretsJson.PSObject.Properties["secret/"]) {
        Write-Host "Enabling KV v2 secrets engine at 'secret/'..."
        [void](Invoke-VaultCli -Arguments @("secrets", "enable", "-path=secret", "-version=2", "kv") -VaultToken $rootToken)
    }
    else {
        Write-Host "KV secrets engine already enabled at 'secret/'."
    }

    # 7. Seed initial secret at secret/webfront-net10
    Write-Host "Writing initial secret at 'secret/webfront-net10'..."
    [void](Invoke-VaultCli -Arguments @(
        "kv", "put", "secret/webfront-net10",
        "VaultSecretMessage=$expectedSecretMessage",
        "SecretSource=HashiCorp Vault 1.21.4 KV v2",
        "ServiceIdentity=webfront-net10.iis.local"
    ) -VaultToken $rootToken)

    # 8. Write policy webfront-net10-read from HCL file
    if (-not (Test-Path -LiteralPath $policyPath)) {
        throw "Policy file not found: $policyPath"
    }
    Write-Host "Writing Vault policy 'webfront-net10-read'..."
    $policyHcl = Get-Content -LiteralPath $policyPath -Raw
    [void](Invoke-VaultCli -Arguments @("policy", "write", "webfront-net10-read", "-") -VaultToken $rootToken -StdinContent $policyHcl)

    # 9. Enable auth/cert (idempotent)
    $authListRes = Invoke-VaultCli -Arguments @("auth", "list", "-format=json") -VaultToken $rootToken
    $authJson = $authListRes.Output | ConvertFrom-Json
    if ($null -eq $authJson.PSObject.Properties["cert/"]) {
        Write-Host "Enabling 'auth/cert' authentication method..."
        [void](Invoke-VaultCli -Arguments @("auth", "enable", "cert") -VaultToken $rootToken)
    }
    else {
        Write-Host "'auth/cert' authentication method is already enabled."
    }

    # 10. Configure auth/cert/certs/webfront-net10
    Write-Host "Configuring 'auth/cert/certs/webfront-net10' (Root CA + allowed_common_names=webfront-net10.iis.local)..."
    [void](Invoke-VaultCli -Arguments @(
        "write", "auth/cert/certs/webfront-net10",
        "certificate=@$vaultInternalCa",
        "allowed_common_names=webfront-net10.iis.local",
        "token_policies=webfront-net10-read"
    ) -VaultToken $rootToken)

    # 11. Built-in mTLS verification checks via docker exec
    Invoke-AuthorizedMtlsVerification -Label "Bootstrap Check"
    Invoke-UnauthorizedMtlsVerification

    # 12. Optional persistence verification across container restart
    if ($VerifyPersistence) {
        Write-Host "[Persistence Check] Restarting Vault container via 'docker compose restart'..."
        & docker compose restart
        if ($LASTEXITCODE -ne 0) {
            throw "docker compose restart failed with exit code $LASTEXITCODE."
        }

        $null = Wait-VaultStatus
        & $unsealVaultScript
        Invoke-AuthorizedMtlsVerification -Label "Persistence Check"
    }

    Write-Host "Vault bootstrap and Mode 2 mTLS verification completed successfully."
}
finally {
    Pop-Location
}
