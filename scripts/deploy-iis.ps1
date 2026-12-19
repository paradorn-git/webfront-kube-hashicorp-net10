<#
.SYNOPSIS
    Publishes and deploys Webfront.Net10 to Windows IIS for Mode 2 (Direct mTLS + Windows Certificate Store).

.DESCRIPTION
    Performs a framework-dependent publish (--no-self-contained) for AspNetCoreModuleV2 (inprocess),
    writes appsettings.Production.json configured exclusively for Direct mTLS with Windows Certificate Store
    (Subject CN auto-rotation lookup or optional Thumbprint) and Root CA pinning, configures the IIS AppPool
    and Site, and applies least-privilege NTFS ACLs (never granting access to .pfx or private key files on disk).
#>
[CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = "Medium")]
param(
    [string]$SiteName = "WebfrontNet10-DirectMtls",

    [string]$AppPoolName = "WebfrontNet10DirectPool",

    [ValidateRange(1, 65535)]
    [int]$Port = 8086,

    [string]$PublishPath = "C:\inetpub\wwwroot\WebfrontNet10-DirectMtls",

    [string]$CertsPath = "",

    [string]$CaCertPath = "",

    [string]$VaultAddress = "https://localhost:8200",

    [ValidateSet("LocalMachine", "CurrentUser")]
    [string]$CertStoreLocation = "LocalMachine",

    [string]$CertStoreName = "My",

    [string]$CertSubjectName = "webfront-net10.iis.local",

    [string]$CertThumbprint = "",

    [string]$UnauthorizedCertSubjectName = "unauthorized-service.iis.local",

    [string]$UnauthorizedCertThumbprint = "",

    [switch]$PublishOnly,

    [switch]$DryRun
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$isDryRun = $DryRun -or [bool]$WhatIfPreference
$repoRoot = Split-Path -Parent $PSScriptRoot
$projectPath = Join-Path $repoRoot "src\Webfront.Net10\Webfront.Net10.csproj"

if (-not (Test-Path -LiteralPath $projectPath)) {
    throw "Project file not found: '$projectPath'."
}

function Resolve-TargetPath {
    param(
        [Parameter(Mandatory = $true)]
        [string]$PathValue
    )

    $resolved = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($PathValue)
    return [System.IO.Path]::GetFullPath($resolved)
}

function Test-IsAdministrator {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object Security.Principal.WindowsPrincipal($identity)
    return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Invoke-NativeCommand {
    param(
        [Parameter(Mandatory = $true)]
        [string]$FilePath,

        [Parameter(Mandatory = $true)]
        [string[]]$Arguments,

        [switch]$IgnoreExitCode
    )

    $prevEap = $ErrorActionPreference
    $ErrorActionPreference = "Continue"
    try {
        $output = & $FilePath @Arguments 2>&1
        $exitCode = $LASTEXITCODE
    }
    finally {
        $ErrorActionPreference = $prevEap
    }

    $outputText = (@($output) | ForEach-Object { "$_" }) -join [Environment]::NewLine
    if (-not $IgnoreExitCode -and $exitCode -ne 0) {
        throw "Command failed (exit code $exitCode): $FilePath $($Arguments -join ' ')`n$outputText"
    }

    return [pscustomobject]@{
        ExitCode = $exitCode
        Output   = $outputText.Trim()
    }
}

function Normalize-Thumbprint {
    param([string]$Value)

    if ([string]::IsNullOrWhiteSpace($Value)) {
        return ""
    }

    return (($Value -replace '[\s:\-\u200E\u200F]', '').ToUpperInvariant())
}

function Find-StoreCertificateInfo {
    param(
        [Parameter(Mandatory = $true)]
        [string]$StoreLocation,

        [Parameter(Mandatory = $true)]
        [string]$StoreName,

        [Parameter(Mandatory = $true)]
        [string]$SubjectName,

        [string]$Thumbprint = ""
    )

    $storePath = "Cert:\$StoreLocation\$StoreName"
    if (-not (Test-Path -LiteralPath $storePath)) {
        return [pscustomobject]@{ Found = $false; Detail = "Store path not accessible: $storePath" }
    }

    $normalizedThumb = Normalize-Thumbprint -Value $Thumbprint
    $targetCn = if ($SubjectName -match '^CN=(.+)$') { $Matches[1].Trim() } else { $SubjectName.Trim() }
    $nowUtc = [DateTime]::UtcNow

    $certs = @(Get-ChildItem -Path $storePath -ErrorAction SilentlyContinue)
    if (-not [string]::IsNullOrEmpty($normalizedThumb)) {
        $match = $certs | Where-Object { $_.Thumbprint -eq $normalizedThumb -and $_.HasPrivateKey } | Select-Object -First 1
        if ($null -ne $match) {
            return [pscustomobject]@{
                Found      = $true
                Thumbprint = $match.Thumbprint
                Detail     = "Thumbprint=$($match.Thumbprint), Subject='$($match.Subject)', HasPrivateKey=True, NotAfterUtc=$($match.NotAfter.ToUniversalTime().ToString('yyyy-MM-dd HH:mm:ssZ'))"
            }
        }
        return [pscustomobject]@{ Found = $false; Detail = "No certificate with Thumbprint='$normalizedThumb' and HasPrivateKey=True in $storePath" }
    }

    $match = $certs |
        Where-Object {
            $_.HasPrivateKey -and
            $_.GetNameInfo([System.Security.Cryptography.X509Certificates.X509NameType]::SimpleName, $false) -eq $targetCn -and
            $_.NotBefore.ToUniversalTime() -le $nowUtc -and
            $_.NotAfter.ToUniversalTime() -ge $nowUtc
        } |
        Sort-Object -Property NotAfter -Descending |
        Select-Object -First 1

    if ($null -ne $match) {
        return [pscustomobject]@{
            Found      = $true
            Thumbprint = $match.Thumbprint
            Detail     = "CN=$targetCn, Thumbprint=$($match.Thumbprint), HasPrivateKey=True, NotAfterUtc=$($match.NotAfter.ToUniversalTime().ToString('yyyy-MM-dd HH:mm:ssZ'))"
        }
    }

    return [pscustomobject]@{ Found = $false; Detail = "No valid certificate with exact CN='$targetCn' and HasPrivateKey=True in $storePath" }
}

function Invoke-FrameworkDependentPublish {
    param(
        [Parameter(Mandatory = $true)]
        [string]$ProjectFile,

        [Parameter(Mandatory = $true)]
        [string]$OutputDir
    )

    Write-Host "Publishing framework-dependent build to '$OutputDir'..."
    $publishArgs = @(
        "publish",
        $ProjectFile,
        "-c", "Release",
        "--no-self-contained",
        "-o", $OutputDir
    )

    $prevEap = $ErrorActionPreference
    $ErrorActionPreference = "Continue"
    try {
        & dotnet @publishArgs
        $exitCode = $LASTEXITCODE
    }
    finally {
        $ErrorActionPreference = $prevEap
    }

    if ($exitCode -ne 0) {
        throw "dotnet publish failed with exit code $exitCode."
    }

    $dllPath = Join-Path $OutputDir "Webfront.Net10.dll"
    $webConfigPath = Join-Path $OutputDir "web.config"
    $appSettingsPath = Join-Path $OutputDir "appsettings.json"
    $coreClrPath = Join-Path $OutputDir "coreclr.dll"

    foreach ($requiredArtifact in @($dllPath, $webConfigPath, $appSettingsPath)) {
        if (-not (Test-Path -LiteralPath $requiredArtifact)) {
            throw "Expected publish artifact missing: '$requiredArtifact'."
        }
    }

    if (Test-Path -LiteralPath $coreClrPath) {
        throw "Validation failed: '$coreClrPath' is present. Expected framework-dependent publish (--no-self-contained) without bundled CoreCLR."
    }

    $webConfigContent = Get-Content -LiteralPath $webConfigPath -Raw
    if ($webConfigContent -notmatch 'AspNetCoreModuleV2') {
        throw "Published web.config at '$webConfigPath' does not reference 'AspNetCoreModuleV2'."
    }
    if ($webConfigContent -notmatch 'hostingModel="inprocess"') {
        throw "Published web.config at '$webConfigPath' does not specify hostingModel=""inprocess""."
    }

    Write-Host ""
    Write-Host "=== Framework-Dependent Publish Verification ==="
    Write-Host ("[PASS] Webfront.Net10.dll : {0}" -f $dllPath)
    Write-Host ("[PASS] web.config         : {0} (AspNetCoreModuleV2, inprocess)" -f $webConfigPath)
    Write-Host ("[PASS] appsettings.json   : {0}" -f $appSettingsPath)
    Write-Host ("[PASS] coreclr.dll absent : Confirmed framework-dependent output ({0})" -f $coreClrPath)
}

function Get-IisPrerequisiteReport {
    param(
        [Parameter(Mandatory = $true)]
        [string]$TargetPublishPath,

        [Parameter(Mandatory = $true)]
        [string]$TargetCaCertPath,

        [Parameter(Mandatory = $true)]
        [string]$TargetStoreLocation,

        [Parameter(Mandatory = $true)]
        [string]$TargetStoreName,

        [Parameter(Mandatory = $true)]
        [string]$TargetSubjectName,

        [string]$TargetThumbprint = ""
    )

    $isElevated = Test-IsAdministrator

    $w3svc = Get-Service -Name "W3SVC" -ErrorAction SilentlyContinue
    $w3svcInstalled = $null -ne $w3svc
    $w3svcStatus = if ($w3svcInstalled) { $w3svc.Status.ToString() } else { "NotInstalled" }

    $appCmdPath = Join-Path $env:windir "System32\inetsrv\appcmd.exe"
    $appCmdExists = Test-Path -LiteralPath $appCmdPath

    $iisModules = @(Get-Module -ListAvailable -Name "WebAdministration", "IISAdministration" -ErrorAction SilentlyContinue)
    $iisModuleNames = @($iisModules | Select-Object -ExpandProperty Name -Unique)
    $iisModulesSummary = if ($iisModuleNames.Count -gt 0) { $iisModuleNames -join ", " } else { "NotAvailable" }

    $programFilesRoot = [Environment]::GetFolderPath([Environment+SpecialFolder]::ProgramFiles)
    if ([string]::IsNullOrWhiteSpace($programFilesRoot)) {
        $programFilesRoot = $env:ProgramFiles
    }
    $ancmV2Path = Join-Path $programFilesRoot "IIS\Asp.Net Core Module\V2\aspnetcorev2.dll"
    $ancmV2Exists = Test-Path -LiteralPath $ancmV2Path
    $ancmV2Detail = if ($ancmV2Exists) {
        try {
            $ver = (Get-Item -LiteralPath $ancmV2Path -ErrorAction Stop).VersionInfo.ProductVersion
            "Installed (Version: $ver)"
        }
        catch {
            "Installed"
        }
    }
    else {
        "Missing ($ancmV2Path)"
    }

    $appHostConfigPath = Join-Path $env:windir "System32\inetsrv\config\applicationHost.config"
    $appHostStatus = "NotChecked"
    $appHostRegistered = $false
    try {
        if (-not (Test-Path -LiteralPath $appHostConfigPath -ErrorAction Stop)) {
            $appHostStatus = "Missing ($appHostConfigPath)"
        }
        else {
            $rawAppHost = [System.IO.File]::ReadAllText($appHostConfigPath)
            if ($rawAppHost -match 'AspNetCoreModuleV2') {
                $appHostRegistered = $true
                $appHostStatus = "Accessible (AspNetCoreModuleV2 registered)"
            }
            else {
                $appHostStatus = "Accessible (AspNetCoreModuleV2 entry not found)"
            }
        }
    }
    catch [System.UnauthorizedAccessException], [System.Security.SecurityException] {
        $appHostStatus = "AccessDenied (Non-elevated; run as Administrator to inspect)"
    }
    catch {
        $appHostStatus = "Unavailable ($($_.Exception.Message))"
    }

    $aspNet10Runtime = "NotDetected"
    $hasAspNet10Runtime = $false
    try {
        $runtimeCheck = Invoke-NativeCommand -FilePath "dotnet" -Arguments @("--list-runtimes") -IgnoreExitCode
        if ($runtimeCheck.ExitCode -eq 0 -and -not [string]::IsNullOrWhiteSpace($runtimeCheck.Output)) {
            $matchedRuntimes = @(
                $runtimeCheck.Output -split "`r?`n" |
                Where-Object { $_ -match '^Microsoft\.AspNetCore\.App\s+10\.' }
            )
            if ($matchedRuntimes.Count -gt 0) {
                $hasAspNet10Runtime = $true
                $aspNet10Runtime = ($matchedRuntimes | ForEach-Object { $_.Trim() }) -join "; "
            }
        }
    }
    catch {
        $aspNet10Runtime = "CheckFailed ($($_.Exception.Message))"
    }

    $publishArtifactReady = (Test-Path -LiteralPath (Join-Path $TargetPublishPath "Webfront.Net10.dll")) -and
                            (Test-Path -LiteralPath (Join-Path $TargetPublishPath "web.config")) -and
                            (Test-Path -LiteralPath (Join-Path $TargetPublishPath "appsettings.json"))
    $caCertExists = Test-Path -LiteralPath $TargetCaCertPath
    $storeInfo = Find-StoreCertificateInfo `
        -StoreLocation $TargetStoreLocation `
        -StoreName $TargetStoreName `
        -SubjectName $TargetSubjectName `
        -Thumbprint $TargetThumbprint

    $checks = @(
        [pscustomobject]@{ Check = "Administrator Elevation"; Status = $(if ($isElevated) { "PASS" } else { "WARN" }); Detail = $(if ($isElevated) { "Elevated" } else { "Not elevated (required for live IIS deploy)" }) },
        [pscustomobject]@{ Check = "IIS Service (W3SVC)"; Status = $(if ($w3svcInstalled -and $w3svcStatus -eq "Running") { "PASS" } elseif ($w3svcInstalled) { "WARN" } else { "FAIL" }); Detail = $w3svcStatus },
        [pscustomobject]@{ Check = "IIS appcmd.exe"; Status = $(if ($appCmdExists) { "PASS" } else { "FAIL" }); Detail = $(if ($appCmdExists) { $appCmdPath } else { "Missing ($appCmdPath)" }) },
        [pscustomobject]@{ Check = "IIS PS Modules"; Status = $(if ($iisModuleNames.Count -gt 0) { "PASS" } else { "WARN" }); Detail = $iisModulesSummary },
        [pscustomobject]@{ Check = "AspNetCoreModuleV2 DLL"; Status = $(if ($ancmV2Exists) { "PASS" } else { "FAIL" }); Detail = $ancmV2Detail },
        [pscustomobject]@{ Check = "applicationHost.config"; Status = $(if ($appHostRegistered) { "PASS" } else { "INFO" }); Detail = $appHostStatus },
        [pscustomobject]@{ Check = ".NET 10 Hosting Runtime"; Status = $(if ($hasAspNet10Runtime) { "PASS" } else { "FAIL" }); Detail = $aspNet10Runtime },
        [pscustomobject]@{ Check = "Publish Path"; Status = $(if ($publishArtifactReady) { "PASS" } else { "INFO" }); Detail = "$TargetPublishPath (ArtifactsReady=$publishArtifactReady)" },
        [pscustomobject]@{ Check = "Root CA Cert File"; Status = $(if ($caCertExists) { "PASS" } else { "WARN" }); Detail = "$TargetCaCertPath (Exists=$caCertExists)" },
        [pscustomobject]@{ Check = "Windows Cert Store"; Status = $(if ($storeInfo.Found) { "PASS" } else { "WARN" }); Detail = "$TargetStoreLocation\$TargetStoreName -> $($storeInfo.Detail)" }
    )

    Write-Host ""
    Write-Host "=== IIS & Mode 2 (Windows Cert Store) Prerequisite Report ==="
    foreach ($item in $checks) {
        Write-Host ("[{0,-4}] {1,-26} : {2}" -f $item.Status, $item.Check, $item.Detail)
    }

    return [pscustomobject]@{
        IsElevated           = $isElevated
        W3svcInstalled       = $w3svcInstalled
        W3svcStatus          = $w3svcStatus
        AppCmdPath           = $appCmdPath
        AppCmdExists         = $appCmdExists
        IisModules           = $iisModuleNames
        AncmV2Path           = $ancmV2Path
        AncmV2Exists         = $ancmV2Exists
        HasAspNet10Runtime   = $hasAspNet10Runtime
        AppHostStatus        = $appHostStatus
        PublishArtifactReady = $publishArtifactReady
        StoreCertFound       = $storeInfo.Found
        IsIisReady           = ($w3svcInstalled -and $appCmdExists -and $ancmV2Exists)
    }
}

$resolvedPublishPath = Resolve-TargetPath -PathValue $PublishPath
$resolvedCertsPath = if ([string]::IsNullOrWhiteSpace($CertsPath)) {
    [System.IO.Path]::GetFullPath((Join-Path $repoRoot "certs"))
}
else {
    Resolve-TargetPath -PathValue $CertsPath
}
$resolvedCaCertPath = if ([string]::IsNullOrWhiteSpace($CaCertPath)) {
    [System.IO.Path]::GetFullPath((Join-Path $resolvedCertsPath "root-ca.crt"))
}
else {
    Resolve-TargetPath -PathValue $CaCertPath
}

if ($PublishOnly) {
    Invoke-FrameworkDependentPublish -ProjectFile $projectPath -OutputDir $resolvedPublishPath
    Write-Host ""
    Write-Host "PublishOnly completed successfully."
    exit 0
}

$normalizedCertThumbprint = Normalize-Thumbprint -Value $CertThumbprint
$normalizedUnauthThumbprint = Normalize-Thumbprint -Value $UnauthorizedCertThumbprint
$lookupMode = if ([string]::IsNullOrEmpty($normalizedCertThumbprint)) { "Subject CN (auto-rotation)" } else { "Thumbprint (pinned)" }

$prereq = Get-IisPrerequisiteReport `
    -TargetPublishPath $resolvedPublishPath `
    -TargetCaCertPath $resolvedCaCertPath `
    -TargetStoreLocation $CertStoreLocation `
    -TargetStoreName $CertStoreName `
    -TargetSubjectName $CertSubjectName `
    -TargetThumbprint $normalizedCertThumbprint

$appCmdExe = $prereq.AppCmdPath
$appPoolIdentity = "IIS AppPool\$AppPoolName"
$siteBinding = "http/*:${Port}:"
$productionConfigPath = Join-Path $resolvedPublishPath "appsettings.Production.json"
$productionConfigObject = [ordered]@{
    Vault = [ordered]@{
        Mode                        = "DirectMtls"
        Address                     = $VaultAddress
        CaCertPath                  = $resolvedCaCertPath
        CertStoreLocation           = $CertStoreLocation
        CertStoreName               = $CertStoreName
        CertSubjectName             = $CertSubjectName
        CertThumbprint              = $normalizedCertThumbprint
        UnauthorizedCertSubjectName = $UnauthorizedCertSubjectName
        UnauthorizedCertThumbprint  = $normalizedUnauthThumbprint
    }
}
$productionConfigJson = $productionConfigObject | ConvertTo-Json -Depth 4

$plannedCommands = [ordered]@{
    Publish = @(
        "dotnet publish `"$projectPath`" -c Release --no-self-contained -o `"$resolvedPublishPath`""
    )
    AppPool = @(
        "`"$appCmdExe`" add apppool /name:`"$AppPoolName`" /managedRuntimeVersion:",
        "`"$appCmdExe`" set apppool /apppool.name:`"$AppPoolName`" /managedRuntimeVersion: /enable32BitAppOnWin64:false /processModel.identityType:ApplicationPoolIdentity"
    )
    Site = @(
        "`"$appCmdExe`" add site /name:`"$SiteName`" /bindings:`"$siteBinding`" /physicalPath:`"$resolvedPublishPath`"",
        "`"$appCmdExe`" set site /site.name:`"$SiteName`" /bindings:`"$siteBinding`"",
        "`"$appCmdExe`" set vdir /vdir.name:`"$SiteName/`" /physicalPath:`"$resolvedPublishPath`"",
        "`"$appCmdExe`" set app /app.name:`"$SiteName/`" /applicationPool:`"$AppPoolName`"",
        "`"$appCmdExe`" start apppool /apppool.name:`"$AppPoolName`"",
        "`"$appCmdExe`" start site /site.name:`"$SiteName`""
    )
    NtfsAcls = @(
        "icacls `"$resolvedPublishPath`" /grant `"${appPoolIdentity}:(OI)(CI)RX`"",
        "icacls `"$resolvedCaCertPath`" /grant `"${appPoolIdentity}:R`""
    )
}

if ($isDryRun) {
    Write-Host ""
    Write-Host "=== [DRY-RUN] IIS Deployment Execution Plan (Mode 2: Direct mTLS + Windows Cert Store) ==="
    Write-Host "Site Name         : $SiteName"
    Write-Host "AppPool Name      : $AppPoolName (Identity: $appPoolIdentity, No Managed Code, 64-bit)"
    Write-Host "Binding           : $siteBinding (http://localhost:$Port/)"
    Write-Host "Publish Path      : $resolvedPublishPath (ArtifactsReady=$($prereq.PublishArtifactReady))"
    Write-Host "Vault Mode        : DirectMtls"
    Write-Host "Vault Address     : $VaultAddress"
    Write-Host "Root CA Path      : $resolvedCaCertPath"
    Write-Host "Cert Store        : $CertStoreLocation\$CertStoreName"
    Write-Host "Lookup Strategy   : $lookupMode"
    Write-Host "Cert Subject CN   : $CertSubjectName"
    Write-Host "Cert Thumbprint   : $(if ([string]::IsNullOrEmpty($normalizedCertThumbprint)) { '(empty — lookup by Subject CN)' } else { $normalizedCertThumbprint })"
    Write-Host ""
    Write-Host "--- 1. Framework-Dependent Publish ---"
    foreach ($cmd in $plannedCommands.Publish) { Write-Host $cmd }
    Write-Host ""
    Write-Host "--- 2. IIS AppPool Configuration (No Managed Code, 64-bit) ---"
    foreach ($cmd in $plannedCommands.AppPool) { Write-Host $cmd }
    Write-Host ""
    Write-Host "--- 3. IIS Site Configuration ---"
    foreach ($cmd in $plannedCommands.Site) { Write-Host $cmd }
    Write-Host ""
    Write-Host "--- 4. IIS Production Overrides ($productionConfigPath) ---"
    Write-Host $productionConfigJson
    Write-Host ""
    Write-Host "--- 5. Least-Privilege NTFS ACLs (Public Root CA Only; Zero Private Keys on Disk) ---"
    foreach ($cmd in $plannedCommands.NtfsAcls) { Write-Host $cmd }
    Write-Host "# Note: Ensure '$appPoolIdentity' has Read-only ACL on the CNG/RSA machine private key in Cert:\$CertStoreLocation\$CertStoreName."
    Write-Host "#       Run .\scripts\setup-and-deploy-iis-all.ps1 (elevated) to automate import and key ACL grant."
    Write-Host ""
    Write-Host "[DRY-RUN] Completed without modifying IIS or the filesystem."
    exit 0
}

# Live IIS Deployment guards
if (-not $prereq.IsElevated) {
    throw "Administrator privileges are required for live IIS deployment. Re-run in an elevated PowerShell prompt, or use -PublishOnly / -DryRun."
}

if (-not $prereq.IsIisReady) {
    $missingParts = @()
    if (-not $prereq.W3svcInstalled) { $missingParts += "IIS W3SVC service" }
    if (-not $prereq.AppCmdExists) { $missingParts += "appcmd.exe ($($prereq.AppCmdPath))" }
    if (-not $prereq.AncmV2Exists) { $missingParts += "AspNetCoreModuleV2 ($($prereq.AncmV2Path) - install .NET 10 ASP.NET Core Hosting Bundle)" }
    throw "IIS prerequisites are missing: $($missingParts -join ', '). See docs/iis-deployment-guide.md for setup instructions."
}

if ($prereq.W3svcStatus -ne "Running") {
    Write-Host "Starting W3SVC service..."
    Start-Service -Name "W3SVC"
}

if (-not (Test-Path -LiteralPath $resolvedCaCertPath)) {
    throw "Root CA certificate not found: '$resolvedCaCertPath'. Run '.\scripts\generate-certs.ps1' or '.\scripts\bootstrap-vault.ps1' first."
}

if (-not $prereq.StoreCertFound) {
    Write-Warning "No matching client certificate with HasPrivateKey=True found in Cert:\$CertStoreLocation\$CertStoreName. The app will safely fail-back to empty secret until imported and granted Private Key Read ACL."
}

# Stop AppPool before publishing so in-process Webfront.Net10.dll is not locked on re-deploy
$appPoolProbe = Invoke-NativeCommand -FilePath $appCmdExe -Arguments @("list", "apppool", $AppPoolName) -IgnoreExitCode
$appPoolExists = ($appPoolProbe.ExitCode -eq 0) -and (-not [string]::IsNullOrWhiteSpace($appPoolProbe.Output))

if ($appPoolExists -and $appPoolProbe.Output -match 'state:Started') {
    if ($PSCmdlet.ShouldProcess($AppPoolName, "Stop running IIS AppPool before publish")) {
        [void](Invoke-NativeCommand -FilePath $appCmdExe -Arguments @("stop", "apppool", "/apppool.name:$AppPoolName") -IgnoreExitCode)
        for ($waitAttempt = 0; $waitAttempt -lt 15; $waitAttempt++) {
            $stateCheck = Invoke-NativeCommand -FilePath $appCmdExe -Arguments @("list", "apppool", $AppPoolName) -IgnoreExitCode
            if ($stateCheck.Output -match 'state:Stopped') {
                break
            }
            Start-Sleep -Seconds 1
        }
    }
}

if ($PSCmdlet.ShouldProcess($resolvedPublishPath, "Publish framework-dependent Webfront.Net10 build")) {
    Invoke-FrameworkDependentPublish -ProjectFile $projectPath -OutputDir $resolvedPublishPath
}

if ($PSCmdlet.ShouldProcess($productionConfigPath, "Write IIS Mode 2 (Windows Cert Store) overrides")) {
    [System.IO.File]::WriteAllText($productionConfigPath, $productionConfigJson + [Environment]::NewLine, [System.Text.UTF8Encoding]::new($false))
    Write-Host "Wrote IIS production overrides: '$productionConfigPath' (Mode=DirectMtls, Store=$CertStoreLocation\$CertStoreName, Lookup=$lookupMode)"
}

# Configure AppPool
if (-not $appPoolExists) {
    if ($PSCmdlet.ShouldProcess($AppPoolName, "Create IIS AppPool")) {
        [void](Invoke-NativeCommand -FilePath $appCmdExe -Arguments @("add", "apppool", "/name:$AppPoolName", "/managedRuntimeVersion:"))
        Write-Host "Created IIS AppPool '$AppPoolName'."
    }
}

if ($PSCmdlet.ShouldProcess($AppPoolName, "Configure IIS AppPool (No Managed Code, 64-bit, ApplicationPoolIdentity)")) {
    [void](Invoke-NativeCommand -FilePath $appCmdExe -Arguments @(
        "set", "apppool",
        "/apppool.name:$AppPoolName",
        "/managedRuntimeVersion:",
        "/enable32BitAppOnWin64:false",
        "/processModel.identityType:ApplicationPoolIdentity"
    ))
    Write-Host "Configured IIS AppPool '$AppPoolName' (managedRuntimeVersion='', enable32BitAppOnWin64=false)."
}

# Configure IIS Site
$siteProbe = Invoke-NativeCommand -FilePath $appCmdExe -Arguments @("list", "site", $SiteName) -IgnoreExitCode
$siteExists = ($siteProbe.ExitCode -eq 0) -and (-not [string]::IsNullOrWhiteSpace($siteProbe.Output))

if (-not $siteExists) {
    if ($PSCmdlet.ShouldProcess($SiteName, "Create IIS Site on port $Port")) {
        [void](Invoke-NativeCommand -FilePath $appCmdExe -Arguments @(
            "add", "site",
            "/name:$SiteName",
            "/bindings:$siteBinding",
            "/physicalPath:$resolvedPublishPath"
        ))
        Write-Host "Created IIS Site '$SiteName' ($siteBinding -> $resolvedPublishPath)."
    }
}
else {
    if ($PSCmdlet.ShouldProcess($SiteName, "Update IIS Site binding and physical path")) {
        [void](Invoke-NativeCommand -FilePath $appCmdExe -Arguments @("set", "site", "/site.name:$SiteName", "/bindings:$siteBinding"))
        [void](Invoke-NativeCommand -FilePath $appCmdExe -Arguments @("set", "vdir", "/vdir.name:$SiteName/", "/physicalPath:$resolvedPublishPath"))
        Write-Host "Updated IIS Site '$SiteName' ($siteBinding -> $resolvedPublishPath)."
    }
}

if ($PSCmdlet.ShouldProcess("$SiteName/", "Bind site root application to AppPool '$AppPoolName'")) {
    [void](Invoke-NativeCommand -FilePath $appCmdExe -Arguments @("set", "app", "/app.name:$SiteName/", "/applicationPool:$AppPoolName"))
}

# Least-privilege NTFS ACLs: Read+Execute on publish dir, Read-only on public Root CA cert only
if ($PSCmdlet.ShouldProcess($resolvedPublishPath, "Grant $appPoolIdentity ReadAndExecute (OI)(CI)RX")) {
    [void](Invoke-NativeCommand -FilePath "icacls.exe" -Arguments @($resolvedPublishPath, "/grant", "${appPoolIdentity}:(OI)(CI)RX"))
    Write-Host "Applied NTFS ACL on '$resolvedPublishPath': ${appPoolIdentity}:(OI)(CI)RX"
}

if ($PSCmdlet.ShouldProcess($resolvedCaCertPath, "Grant $appPoolIdentity Read-only R")) {
    [void](Invoke-NativeCommand -FilePath "icacls.exe" -Arguments @($resolvedCaCertPath, "/grant", "${appPoolIdentity}:R"))
    Write-Host "Applied NTFS ACL on '$resolvedCaCertPath': ${appPoolIdentity}:R"
}

# Start or recycle AppPool and Site
if ($PSCmdlet.ShouldProcess($AppPoolName, "Start/Recycle IIS AppPool")) {
    $poolState = Invoke-NativeCommand -FilePath $appCmdExe -Arguments @("list", "apppool", $AppPoolName) -IgnoreExitCode
    if ($poolState.Output -match 'state:Started') {
        [void](Invoke-NativeCommand -FilePath $appCmdExe -Arguments @("recycle", "apppool", "/apppool.name:$AppPoolName"))
    }
    else {
        [void](Invoke-NativeCommand -FilePath $appCmdExe -Arguments @("start", "apppool", "/apppool.name:$AppPoolName"))
    }
}

if ($PSCmdlet.ShouldProcess($SiteName, "Start IIS Site")) {
    $siteState = Invoke-NativeCommand -FilePath $appCmdExe -Arguments @("list", "site", $SiteName) -IgnoreExitCode
    if ($siteState.Output -notmatch 'state:Started') {
        [void](Invoke-NativeCommand -FilePath $appCmdExe -Arguments @("start", "site", "/site.name:$SiteName"))
    }
}

Write-Host ""
Write-Host "=== IIS Mode 2 (Direct mTLS + Windows Cert Store) Deployment Complete ==="
Write-Host "Site URL        : http://localhost:$Port/"
Write-Host "Health API      : http://localhost:$Port/api/status"
Write-Host "AppPool         : $AppPoolName ($appPoolIdentity)"
Write-Host "Publish Path    : $resolvedPublishPath"
Write-Host "Vault Mode      : DirectMtls"
Write-Host "Vault Address   : $VaultAddress"
Write-Host "Root CA Path    : $resolvedCaCertPath"
Write-Host "Cert Store      : $CertStoreLocation\$CertStoreName"
Write-Host "Lookup Strategy : $lookupMode"
Write-Host "Cert Subject CN : $CertSubjectName"
if (-not [string]::IsNullOrEmpty($normalizedCertThumbprint)) {
    Write-Host "Cert Thumbprint : $normalizedCertThumbprint"
}
