[CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = "Medium")]
param(
    [string]$ServiceName = "WebfrontVaultAgent",

    [string]$DisplayName = "Webfront Vault Agent (1.21.4)",

    [string]$Description = "HashiCorp Vault Agent 1.21.4 for Webfront (.NET 10 on IIS) mTLS auth/cert secret rendering.",

    [ValidateSet("Authorized", "Unauthorized")]
    [string]$CertType = "Authorized",

    [string]$OutputPath = "vault/agent/appsettings.vault.json",

    [string]$RuntimeConfigPath = "vault/agent/vault-agent.runtime.hcl",

    [ValidateSet("Auto", "NSSM", "SC")]
    [string]$ServiceManager = "Auto",

    [string]$NssmPath = "nssm.exe",

    [string]$ServiceAccount = "LocalSystem",

    [switch]$StartService,

    [switch]$DryRun
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$isDryRun = $DryRun -or [bool]$WhatIfPreference
$repoRoot = Split-Path -Parent $PSScriptRoot
$vaultExePath = Join-Path $repoRoot "tools\vault.exe"
$certsDir = Join-Path $repoRoot "certs"
$caCertPath = Join-Path $certsDir "root-ca.crt"

if ($CertType -eq "Authorized") {
    $clientCertPath = Join-Path $certsDir "webfront-net10.crt"
    $clientKeyPath = Join-Path $certsDir "webfront-net10.key"
}
else {
    $clientCertPath = Join-Path $certsDir "unauthorized-service.crt"
    $clientKeyPath = Join-Path $certsDir "unauthorized-service.key"
}

$agentDir = Join-Path $repoRoot "vault\agent"
$templateSourcePath = Join-Path $agentDir "appsettings.vault.json.ctmpl"
$hclTemplatePath = Join-Path $agentDir "vault-agent.template.hcl"
$tokenSinkPath = Join-Path $agentDir "token"
$logsDir = Join-Path $repoRoot "vault\logs"

$resolvedOutputPath = if ([System.IO.Path]::IsPathRooted($OutputPath)) {
    [System.IO.Path]::GetFullPath($OutputPath)
}
else {
    [System.IO.Path]::GetFullPath((Join-Path $repoRoot $OutputPath))
}

$resolvedRuntimeConfigPath = if ([System.IO.Path]::IsPathRooted($RuntimeConfigPath)) {
    [System.IO.Path]::GetFullPath($RuntimeConfigPath)
}
else {
    [System.IO.Path]::GetFullPath((Join-Path $repoRoot $RuntimeConfigPath))
}

foreach ($requiredFile in @($vaultExePath, $caCertPath, $clientCertPath, $clientKeyPath, $templateSourcePath, $hclTemplatePath)) {
    if (-not (Test-Path -LiteralPath $requiredFile)) {
        throw "Required file not found: '$requiredFile'. Ensure '.\scripts\install-vault-agent.ps1' and '.\scripts\bootstrap-vault.ps1' have been run."
    }
}

function ConvertTo-HclPath {
    param([Parameter(Mandatory = $true)][string]$Path)
    return ([System.IO.Path]::GetFullPath($Path)).Replace('\', '/')
}

$hclContent = Get-Content -LiteralPath $hclTemplatePath -Raw
$replacements = @{
    "__EXIT_AFTER_AUTH__"       = "false"
    "__EXIT_ON_RETRY_FAILURE__" = "false"
    "__CA_CERT__"               = (ConvertTo-HclPath -Path $caCertPath)
    "__CLIENT_CERT__"           = (ConvertTo-HclPath -Path $clientCertPath)
    "__CLIENT_KEY__"            = (ConvertTo-HclPath -Path $clientKeyPath)
    "__TOKEN_SINK__"            = (ConvertTo-HclPath -Path $tokenSinkPath)
    "__TEMPLATE_SOURCE__"       = (ConvertTo-HclPath -Path $templateSourcePath)
    "__TEMPLATE_DEST__"         = (ConvertTo-HclPath -Path $resolvedOutputPath)
}

foreach ($key in $replacements.Keys) {
    $hclContent = $hclContent.Replace($key, $replacements[$key])
}

$resolvedNssmCmd = Get-Command -Name $NssmPath -ErrorAction SilentlyContinue
$effectiveManager = switch ($ServiceManager) {
    "NSSM" { "NSSM" }
    "SC"   { "SC" }
    "Auto" { if ($null -ne $resolvedNssmCmd) { "NSSM" } else { "SC" } }
}

if ($effectiveManager -eq "NSSM" -and $null -eq $resolvedNssmCmd -and -not $isDryRun) {
    throw "ServiceManager 'NSSM' was requested, but '$NssmPath' was not found in PATH."
}

$nssmExeDisplay = if ($null -ne $resolvedNssmCmd) { $resolvedNssmCmd.Source } else { $NssmPath }
$stdoutLogPath = Join-Path $logsDir "vault-agent-service.out.log"
$stderrLogPath = Join-Path $logsDir "vault-agent-service.err.log"
$scBinPath = "`"$vaultExePath`" agent `"-config=$resolvedRuntimeConfigPath`""

if ($isDryRun) {
    Write-Host "=== [DRY-RUN] Vault Agent Windows Service Registration Plan ==="
    Write-Host "Service Name    : $ServiceName"
    Write-Host "Display Name    : $DisplayName"
    Write-Host "Service Account : $ServiceAccount"
    Write-Host "Service Wrapper : $effectiveManager"
    Write-Host "Vault Binary    : $vaultExePath"
    Write-Host "Runtime HCL     : $resolvedRuntimeConfigPath"
    Write-Host "Rendered Secret : $resolvedOutputPath"
    Write-Host ""
    Write-Host "--- Planned Runtime HCL (continuous mode) ---"
    Write-Host $hclContent.TrimEnd()
    Write-Host "---------------------------------------------"
    Write-Host ""
    Write-Host "--- Planned Service Commands ---"
    if ($effectiveManager -eq "NSSM") {
        Write-Host "$nssmExeDisplay install $ServiceName `"$vaultExePath`" agent `"-config=$resolvedRuntimeConfigPath`""
        Write-Host "$nssmExeDisplay set $ServiceName DisplayName `"$DisplayName`""
        Write-Host "$nssmExeDisplay set $ServiceName Description `"$Description`""
        Write-Host "$nssmExeDisplay set $ServiceName AppDirectory `"$repoRoot`""
        Write-Host "$nssmExeDisplay set $ServiceName AppStdout `"$stdoutLogPath`""
        Write-Host "$nssmExeDisplay set $ServiceName AppStderr `"$stderrLogPath`""
        Write-Host "$nssmExeDisplay set $ServiceName Start SERVICE_AUTO_START"
    }
    else {
        Write-Host "# Note: vault.exe is a console binary; NSSM is recommended for production IIS hosts if SCM timeout occurs."
        Write-Host "sc.exe create $ServiceName binPath= '$scBinPath' start= auto DisplayName= `"$DisplayName`" obj= `"$ServiceAccount`""
        Write-Host "sc.exe description $ServiceName `"$Description`""
    }
    if ($StartService) {
        Write-Host "Start-Service -Name $ServiceName"
    }
    Write-Host "--------------------------------"
    Write-Host "[DRY-RUN] Completed without modifying files or Windows Services."
    return
}

$identity = [Security.Principal.WindowsIdentity]::GetCurrent()
$principal = New-Object Security.Principal.WindowsPrincipal($identity)
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    throw "Administrator privileges are required to register a Windows Service. Re-run in an elevated PowerShell prompt or use -DryRun."
}

$runtimeDir = Split-Path -Parent $resolvedRuntimeConfigPath
if (-not (Test-Path -LiteralPath $runtimeDir)) {
    New-Item -ItemType Directory -Path $runtimeDir -Force | Out-Null
}

$outputDir = Split-Path -Parent $resolvedOutputPath
if (-not (Test-Path -LiteralPath $outputDir)) {
    New-Item -ItemType Directory -Path $outputDir -Force | Out-Null
}

if ($PSCmdlet.ShouldProcess($resolvedRuntimeConfigPath, "Write continuous Vault Agent runtime HCL")) {
    [System.IO.File]::WriteAllText($resolvedRuntimeConfigPath, $hclContent, [System.Text.UTF8Encoding]::new($false))
    Write-Host "Wrote runtime config: '$resolvedRuntimeConfigPath'"
}

$existingService = Get-Service -Name $ServiceName -ErrorAction SilentlyContinue
if ($null -ne $existingService) {
    throw "Windows Service '$ServiceName' already exists (Status: $($existingService.Status)). Remove or stop it before re-registering."
}

if ($effectiveManager -eq "NSSM") {
    if (-not (Test-Path -LiteralPath $logsDir)) {
        New-Item -ItemType Directory -Path $logsDir -Force | Out-Null
    }

    if ($PSCmdlet.ShouldProcess($ServiceName, "Register Windows Service via NSSM")) {
        & $resolvedNssmCmd.Source install $ServiceName $vaultExePath "agent" "-config=$resolvedRuntimeConfigPath"
        if ($LASTEXITCODE -ne 0) { throw "nssm install failed with exit code $LASTEXITCODE." }

        & $resolvedNssmCmd.Source set $ServiceName DisplayName $DisplayName
        & $resolvedNssmCmd.Source set $ServiceName Description $Description
        & $resolvedNssmCmd.Source set $ServiceName AppDirectory $repoRoot
        & $resolvedNssmCmd.Source set $ServiceName AppStdout $stdoutLogPath
        & $resolvedNssmCmd.Source set $ServiceName AppStderr $stderrLogPath
        & $resolvedNssmCmd.Source set $ServiceName Start SERVICE_AUTO_START
        Write-Host "Registered Windows Service '$ServiceName' via NSSM."
    }
}
else {
    if ($PSCmdlet.ShouldProcess($ServiceName, "Register Windows Service via sc.exe")) {
        & sc.exe create $ServiceName "binPath=" $scBinPath "start=" "auto" "DisplayName=" $DisplayName "obj=" $ServiceAccount
        if ($LASTEXITCODE -ne 0) { throw "sc.exe create failed with exit code $LASTEXITCODE." }

        & sc.exe description $ServiceName $Description
        if ($LASTEXITCODE -ne 0) { throw "sc.exe description failed with exit code $LASTEXITCODE." }

        Write-Host "Registered Windows Service '$ServiceName' via sc.exe."
    }
}

if ($StartService -and $PSCmdlet.ShouldProcess($ServiceName, "Start Windows Service")) {
    Start-Service -Name $ServiceName
    Write-Host "Started Windows Service '$ServiceName'."
}
