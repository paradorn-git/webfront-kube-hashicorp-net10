[CmdletBinding()]
param(
    [string]$Version = "1.21.4",
    [switch]$Force
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$repoRoot = Split-Path -Parent $PSScriptRoot
$toolsDir = Join-Path $repoRoot "tools"
$vaultExePath = Join-Path $toolsDir "vault.exe"
$zipFileName = "vault_${Version}_windows_amd64.zip"
$zipPath = Join-Path $toolsDir $zipFileName
$downloadUrl = "https://releases.hashicorp.com/vault/$Version/$zipFileName"

if (-not (Test-Path -LiteralPath $toolsDir)) {
    New-Item -ItemType Directory -Path $toolsDir | Out-Null
}

$needsDownload = $Force -or (-not (Test-Path -LiteralPath $vaultExePath))

if ($needsDownload) {
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12

    $extractTempDir = Join-Path ([System.IO.Path]::GetTempPath()) ("vault-extract-" + [System.Guid]::NewGuid().ToString("N"))
    $prevProgress = $ProgressPreference
    try {
        $ProgressPreference = "SilentlyContinue"
        Write-Host "Downloading HashiCorp Vault $Version from '$downloadUrl'..."
        Invoke-WebRequest -Uri $downloadUrl -OutFile $zipPath -UseBasicParsing

        Write-Host "Extracting vault.exe to '$vaultExePath'..."
        New-Item -ItemType Directory -Path $extractTempDir | Out-Null
        Expand-Archive -LiteralPath $zipPath -DestinationPath $extractTempDir -Force

        $extractedVaultExe = Join-Path $extractTempDir "vault.exe"
        if (-not (Test-Path -LiteralPath $extractedVaultExe)) {
            throw "Expected 'vault.exe' was not found inside '$zipPath'."
        }

        Copy-Item -LiteralPath $extractedVaultExe -Destination $vaultExePath -Force
    }
    finally {
        $ProgressPreference = $prevProgress
        if (Test-Path -LiteralPath $extractTempDir) {
            Remove-Item -LiteralPath $extractTempDir -Recurse -Force -ErrorAction SilentlyContinue
        }
        if (Test-Path -LiteralPath $zipPath) {
            Remove-Item -LiteralPath $zipPath -Force -ErrorAction SilentlyContinue
        }
    }
}
else {
    Write-Host "Vault binary already present at '$vaultExePath' (use -Force to re-download)."
}

$prevEap = $ErrorActionPreference
$ErrorActionPreference = "Continue"
try {
    $versionOutput = (& $vaultExePath version 2>&1 | Out-String).Trim()
    $exitCode = $LASTEXITCODE
}
finally {
    $ErrorActionPreference = $prevEap
}

if ($exitCode -ne 0) {
    throw "'$vaultExePath version' failed with exit code ${exitCode}: $versionOutput"
}

if ($versionOutput -notmatch ("Vault v" + [regex]::Escape($Version))) {
    throw "Unexpected Vault version output: '$versionOutput' (expected 'Vault v$Version')."
}

Write-Host "Verified Vault Agent binary: $versionOutput"
