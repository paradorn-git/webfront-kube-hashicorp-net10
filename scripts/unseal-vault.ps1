# Mode 3 (Direct mTLS + PKCS#12 .pfx File): Unseals the local Docker Vault container ('webfront-vault')
# using the git-ignored key material in vault/init/init-keys.json.
[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$repoRoot = Split-Path -Parent $PSScriptRoot
$initKeysPath = Join-Path $repoRoot "vault\init\init-keys.json"

if (-not (Test-Path -LiteralPath $initKeysPath)) {
    throw "Vault init keys file not found at '$initKeysPath'. Run '.\scripts\bootstrap-vault.ps1' first."
}

$initData = Get-Content -LiteralPath $initKeysPath -Raw | ConvertFrom-Json
if ($null -eq $initData.unseal_keys_b64 -or $initData.unseal_keys_b64.Count -eq 0) {
    throw "No 'unseal_keys_b64' entries found in '$initKeysPath'."
}

function Get-VaultStatus {
    $prevEap = $ErrorActionPreference
    $ErrorActionPreference = "Continue"
    try {
        $raw = & docker exec `
            -e VAULT_ADDR=https://127.0.0.1:8200 `
            -e VAULT_CACERT=/vault/certs/root-ca.crt `
            webfront-vault vault status -format=json 2>$null
        $exitCode = $LASTEXITCODE
    }
    finally {
        $ErrorActionPreference = $prevEap
    }

    if ($exitCode -ne 0 -and $exitCode -ne 2) {
        return $null
    }

    if ([string]::IsNullOrWhiteSpace(($raw -join ""))) {
        return $null
    }

    return (($raw -join "`n") | ConvertFrom-Json)
}

$status = $null
for ($attempt = 1; $attempt -le 15; $attempt++) {
    $status = Get-VaultStatus
    if ($null -ne $status) {
        break
    }
    Start-Sleep -Seconds 1
}

if ($null -eq $status) {
    throw "Unable to query Vault status from container 'webfront-vault'. Ensure 'docker compose up -d' is running."
}

if (-not $status.initialized) {
    throw "Vault is not initialized yet. Run '.\scripts\bootstrap-vault.ps1' to initialize and configure Vault."
}

if (-not $status.sealed) {
    Write-Host "Vault is already unsealed (version: $($status.version))."
    return
}

$threshold = [int]$status.t
if ($threshold -lt 1) {
    $threshold = 1
}

Write-Host "Unsealing Vault (threshold: $threshold key(s))..."
$applied = 0
foreach ($key in $initData.unseal_keys_b64) {
    if ([string]::IsNullOrWhiteSpace($key)) {
        continue
    }

    $prevEap = $ErrorActionPreference
    $ErrorActionPreference = "Continue"
    try {
        $unsealOut = & docker exec `
            -e VAULT_ADDR=https://127.0.0.1:8200 `
            -e VAULT_CACERT=/vault/certs/root-ca.crt `
            webfront-vault vault operator unseal -format=json $key 2>&1
        $exitCode = $LASTEXITCODE
    }
    finally {
        $ErrorActionPreference = $prevEap
    }

    if ($exitCode -ne 0) {
        throw "vault operator unseal failed with exit code $exitCode."
    }

    $applied++
    $unsealState = ($unsealOut -join "`n") | ConvertFrom-Json
    if (-not $unsealState.sealed) {
        Write-Host "Vault unsealed successfully (applied $applied key(s), version: $($unsealState.version))."
        return
    }

    if ($applied -ge $threshold) {
        break
    }
}

$finalStatus = Get-VaultStatus
if ($null -eq $finalStatus -or $finalStatus.sealed) {
    throw "Vault remains sealed after applying $applied unseal key(s)."
}

Write-Host "Vault unsealed successfully (version: $($finalStatus.version))."
