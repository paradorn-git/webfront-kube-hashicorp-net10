<#
.SYNOPSIS
    End-to-end IIS setup, certificate import, deployment, private key ACL grant, and live verification
    for Webfront.Net10 Mode 2 (Direct mTLS + Windows Certificate Store).

.DESCRIPTION
    Idempotently installs missing IIS features and .NET 10 Hosting Bundle (AspNetCoreModuleV2),
    imports the authorized client certificate (from transient .pfx) into Cert:\LocalMachine\My and
    Root CA into Cert:\LocalMachine\Root, deploys WebfrontNet10-DirectMtls (:8086) using Subject CN
    auto-rotation lookup (or optional Thumbprint), grants Read-only Private Key ACL to
    IIS AppPool\WebfrontNet10DirectPool, and runs live HTTP & antiforgery POST verification.

    Zero .pfx files and zero PFX passwords are used by the .NET 10 runtime.
#>
[CmdletBinding()]
param(
    [switch]$DryRun,

    [string]$VaultAddress = "https://localhost:8200",

    [ValidateRange(1, 65535)]
    [int]$Port = 8086,

    [ValidateSet("LocalMachine", "CurrentUser")]
    [string]$CertStoreLocation = "LocalMachine",

    [string]$CertStoreName = "My",

    [string]$CertSubjectName = "webfront-net10.iis.local",

    [string]$CertThumbprint = "",

    [string]$ClientPfxPath = "",

    [string]$CaCertPath = "",

    [SecureString]$PfxImportPassword = $null
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$isDryRun = $DryRun.IsPresent
$repoRoot = Split-Path -Parent $PSScriptRoot
$deployIisScript = Join-Path $PSScriptRoot "deploy-iis.ps1"
$unsealVaultScript = Join-Path $PSScriptRoot "unseal-vault.ps1"

$certsDir = Join-Path $repoRoot "certs"
$resolvedCaCertPath = if ([string]::IsNullOrWhiteSpace($CaCertPath)) {
    Join-Path $certsDir "root-ca.crt"
}
else {
    [System.IO.Path]::GetFullPath($CaCertPath)
}
$resolvedClientPfxPath = if ([string]::IsNullOrWhiteSpace($ClientPfxPath)) {
    Join-Path $certsDir "webfront-net10.pfx"
}
else {
    [System.IO.Path]::GetFullPath($ClientPfxPath)
}

$directSiteName = "WebfrontNet10-DirectMtls"
$directAppPoolName = "WebfrontNet10DirectPool"
$directPublishPath = "C:\inetpub\wwwroot\WebfrontNet10-DirectMtls"
$vaultContainer = "webfront-vault"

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

function Find-StoreCertificate {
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
        return $null
    }

    $normalizedThumb = Normalize-Thumbprint -Value $Thumbprint
    $targetCn = if ($SubjectName -match '^CN=(.+)$') { $Matches[1].Trim() } else { $SubjectName.Trim() }
    $nowUtc = [DateTime]::UtcNow
    $certs = @(Get-ChildItem -Path $storePath -ErrorAction SilentlyContinue)

    if (-not [string]::IsNullOrEmpty($normalizedThumb)) {
        return ($certs | Where-Object { $_.Thumbprint -eq $normalizedThumb -and $_.HasPrivateKey } | Select-Object -First 1)
    }

    return ($certs |
        Where-Object {
            $_.HasPrivateKey -and
            $_.GetNameInfo([System.Security.Cryptography.X509Certificates.X509NameType]::SimpleName, $false) -eq $targetCn -and
            $_.NotBefore.ToUniversalTime() -le $nowUtc -and
            $_.NotAfter.ToUniversalTime() -ge $nowUtc
        } |
        Sort-Object -Property NotAfter -Descending |
        Select-Object -First 1)
}

function Get-VaultServerProbe {
    $res = Invoke-NativeCommand -FilePath "docker" -Arguments @(
        "exec",
        "-e", "VAULT_ADDR=https://127.0.0.1:8200",
        "-e", "VAULT_CACERT=/vault/certs/root-ca.crt",
        $vaultContainer,
        "vault", "status", "-format=json"
    ) -IgnoreExitCode

    if ($res.ExitCode -eq 0 -and -not [string]::IsNullOrWhiteSpace($res.Output)) {
        try {
            $parsed = $res.Output | ConvertFrom-Json
            return [pscustomobject]@{
                State  = "Unsealed"
                Detail = "Initialized=$($parsed.initialized), Sealed=$($parsed.sealed), Version=$($parsed.version)"
            }
        }
        catch {
            return [pscustomobject]@{ State = "Unsealed"; Detail = "Reachable and unsealed" }
        }
    }
    elseif ($res.ExitCode -eq 2) {
        return [pscustomobject]@{ State = "Sealed"; Detail = "Reachable but sealed (run .\scripts\unseal-vault.ps1)" }
    }
    else {
        return [pscustomobject]@{ State = "Unreachable"; Detail = "ExitCode=$($res.ExitCode) ($($res.Output))" }
    }
}

function Get-CertificateThumbprintFromFile {
    param(
        [Parameter(Mandatory = $true)]
        [string]$FilePath
    )

    $cert = New-Object System.Security.Cryptography.X509Certificates.X509Certificate2($FilePath)
    try {
        return $cert.Thumbprint
    }
    finally {
        $cert.Dispose()
    }
}

function Get-MachineKeyFilePath {
    param(
        [Parameter(Mandatory = $true)]
        [System.Security.Cryptography.X509Certificates.X509Certificate2]$Certificate
    )

    $uniqueName = $null

    $rsaKey = [System.Security.Cryptography.X509Certificates.RSACertificateExtensions]::GetRSAPrivateKey($Certificate)
    if ($null -ne $rsaKey) {
        try {
            if ($rsaKey -is [System.Security.Cryptography.RSACng]) {
                $uniqueName = $rsaKey.Key.UniqueName
            }
            elseif ($rsaKey -is [System.Security.Cryptography.RSACryptoServiceProvider]) {
                $uniqueName = $rsaKey.CspKeyContainerInfo.UniqueKeyContainerName
            }
        }
        finally {
            $rsaKey.Dispose()
        }
    }

    if ([string]::IsNullOrWhiteSpace($uniqueName)) {
        $ecdsaKey = [System.Security.Cryptography.X509Certificates.ECDsaCertificateExtensions]::GetECDsaPrivateKey($Certificate)
        if ($null -ne $ecdsaKey) {
            try {
                if ($ecdsaKey -is [System.Security.Cryptography.ECDsaCng]) {
                    $uniqueName = $ecdsaKey.Key.UniqueName
                }
            }
            finally {
                $ecdsaKey.Dispose()
            }
        }
    }

    if ([string]::IsNullOrWhiteSpace($uniqueName)) {
        return $null
    }

    $candidateDirs = @(
        (Join-Path $env:ProgramData "Microsoft\Crypto\Keys"),
        (Join-Path $env:ProgramData "Microsoft\Crypto\RSA\MachineKeys"),
        (Join-Path $env:ProgramData "Microsoft\Crypto\DSS\MachineKeys")
    )

    foreach ($dir in $candidateDirs) {
        $candidateFile = Join-Path $dir $uniqueName
        if (Test-Path -LiteralPath $candidateFile) {
            return $candidateFile
        }
    }

    return $null
}

function Invoke-HttpGetWithRetry {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Url,

        [int]$MaxAttempts = 10,

        [int]$DelaySeconds = 2
    )

    $lastError = $null
    for ($attempt = 1; $attempt -le $MaxAttempts; $attempt++) {
        try {
            return Invoke-WebRequest -Uri $Url -UseBasicParsing -TimeoutSec 15
        }
        catch {
            $lastError = $_
            if ($attempt -lt $MaxAttempts) {
                Start-Sleep -Seconds $DelaySeconds
            }
        }
    }

    throw "HTTP GET failed after $MaxAttempts attempts for '$Url': $($lastError.Exception.Message)"
}

function Invoke-AntiforgeryPostTest {
    param(
        [Parameter(Mandatory = $true)]
        [string]$BaseUrl,

        [Parameter(Mandatory = $true)]
        [string]$Handler,

        [Parameter(Mandatory = $true)]
        [ValidateSet("Pass", "Fail")]
        [string]$ExpectedResult,

        [string]$RequiredSubstring = ""
    )

    $session = $null
    $getResp = Invoke-WebRequest -Uri "$BaseUrl/" -UseBasicParsing -SessionVariable session -TimeoutSec 15
    if ($getResp.StatusCode -ne 200) {
        throw "GET '$BaseUrl/' returned status $($getResp.StatusCode)."
    }

    $tokenMatch = [regex]::Match(
        $getResp.Content,
        '<input\b(?=[^>]*\bname=["'']__RequestVerificationToken["''])(?=[^>]*\bvalue=["'']([^"'']+)["''])[^>]*>',
        [System.Text.RegularExpressions.RegexOptions]::IgnoreCase
    )
    if (-not $tokenMatch.Success) {
        throw "Unable to locate __RequestVerificationToken on '$BaseUrl/'."
    }

    $antiForgeryToken = $tokenMatch.Groups[1].Value
    $postUrl = "$BaseUrl/?handler=$Handler"
    $postResp = Invoke-WebRequest `
        -Uri $postUrl `
        -Method Post `
        -UseBasicParsing `
        -WebSession $session `
        -Body @{ __RequestVerificationToken = $antiForgeryToken } `
        -TimeoutSec 20

    if ($postResp.StatusCode -ne 200) {
        throw "POST '$postUrl' returned HTTP $($postResp.StatusCode)."
    }

    $expectedCss = if ($ExpectedResult -eq "Pass") { "live-result-panel--pass" } else { "live-result-panel--fail" }
    if ($postResp.Content -notmatch [regex]::Escape($expectedCss)) {
        throw "POST '$postUrl' did not render expected result CSS '$expectedCss'."
    }

    if (-not [string]::IsNullOrWhiteSpace($RequiredSubstring) -and ($postResp.Content -notmatch [regex]::Escape($RequiredSubstring))) {
        throw "POST '$postUrl' did not contain expected content '$RequiredSubstring'."
    }

    Write-Host ("[PASS] POST {0} -> HTTP 200, Expected={1}" -f $postUrl, $ExpectedResult)
}

# ==============================================================================
# Step 1: Prerequisite Discovery
# ==============================================================================
$isElevated = Test-IsAdministrator
$normalizedThumbprint = Normalize-Thumbprint -Value $CertThumbprint
$lookupStrategy = if ([string]::IsNullOrEmpty($normalizedThumbprint)) { "Subject CN (auto-rotation)" } else { "Thumbprint (pinned)" }

$w3svc = Get-Service -Name "W3SVC" -ErrorAction SilentlyContinue
$w3svcInstalled = $null -ne $w3svc
$w3svcStatus = if ($w3svcInstalled) { $w3svc.Status.ToString() } else { "NotInstalled" }

$appCmdPath = Join-Path $env:windir "System32\inetsrv\appcmd.exe"
$appCmdExists = Test-Path -LiteralPath $appCmdPath

$programFilesRoot = [Environment]::GetFolderPath([Environment+SpecialFolder]::ProgramFiles)
if ([string]::IsNullOrWhiteSpace($programFilesRoot)) {
    $programFilesRoot = $env:ProgramFiles
}
$ancmV2Path = Join-Path $programFilesRoot "IIS\Asp.Net Core Module\V2\aspnetcorev2.dll"
$ancmV2Exists = Test-Path -LiteralPath $ancmV2Path
$ancmV2Detail = if ($ancmV2Exists) {
    try {
        "Installed ($((Get-Item -LiteralPath $ancmV2Path -ErrorAction Stop).VersionInfo.ProductVersion))"
    }
    catch {
        "Installed"
    }
}
else {
    "Missing ($ancmV2Path)"
}

$hasAspNet10Runtime = $false
$aspNet10Detail = "NotDetected"
$runtimeProbe = Invoke-NativeCommand -FilePath "dotnet" -Arguments @("--list-runtimes") -IgnoreExitCode
if ($runtimeProbe.ExitCode -eq 0 -and -not [string]::IsNullOrWhiteSpace($runtimeProbe.Output)) {
    $matchedRuntimes = @($runtimeProbe.Output -split "`r?`n" | Where-Object { $_ -match '^Microsoft\.AspNetCore\.App\s+10\.' })
    if ($matchedRuntimes.Count -gt 0) {
        $hasAspNet10Runtime = $true
        $aspNet10Detail = ($matchedRuntimes | ForEach-Object { $_.Trim() }) -join "; "
    }
}

$wingetCmd = Get-Command -Name "winget.exe" -ErrorAction SilentlyContinue
$vaultProbe = Get-VaultServerProbe

$caCertExists = Test-Path -LiteralPath $resolvedCaCertPath
$pfxExists = Test-Path -LiteralPath $resolvedClientPfxPath
$caThumbprint = if ($caCertExists) { Get-CertificateThumbprintFromFile -FilePath $resolvedCaCertPath } else { "" }

$storeCert = Find-StoreCertificate `
    -StoreLocation $CertStoreLocation `
    -StoreName $CertStoreName `
    -SubjectName $CertSubjectName `
    -Thumbprint $normalizedThumbprint
$certInStore = $null -ne $storeCert
$storeCertDetail = if ($certInStore) {
    "Found (Subject='$($storeCert.Subject)', Thumbprint=$($storeCert.Thumbprint), HasPrivateKey=True, NotAfterUtc=$($storeCert.NotAfter.ToUniversalTime().ToString('yyyy-MM-dd HH:mm:ssZ')))"
}
else {
    "NotFound (Lookup=$lookupStrategy, CN=$CertSubjectName)"
}

$caInLocalMachineRoot = $false
if (-not [string]::IsNullOrWhiteSpace($caThumbprint)) {
    $existingRoot = @(Get-ChildItem -Path "Cert:\LocalMachine\Root" -ErrorAction SilentlyContinue | Where-Object { $_.Thumbprint -eq $caThumbprint })
    $caInLocalMachineRoot = $existingRoot.Count -gt 0
}

$prereqRows = @(
    [pscustomobject]@{ Check = "Administrator Elevation"; Status = $(if ($isElevated) { "PASS" } else { "WARN" }); Detail = $(if ($isElevated) { "Elevated" } else { "Not elevated (required for live mode)" }) },
    [pscustomobject]@{ Check = "IIS Service (W3SVC)"; Status = $(if ($w3svcInstalled -and $w3svcStatus -eq "Running") { "PASS" } elseif ($w3svcInstalled) { "WARN" } else { "FAIL" }); Detail = $w3svcStatus },
    [pscustomobject]@{ Check = "IIS appcmd.exe"; Status = $(if ($appCmdExists) { "PASS" } else { "FAIL" }); Detail = $(if ($appCmdExists) { $appCmdPath } else { "Missing ($appCmdPath)" }) },
    [pscustomobject]@{ Check = "AspNetCoreModuleV2"; Status = $(if ($ancmV2Exists) { "PASS" } else { "FAIL" }); Detail = $ancmV2Detail },
    [pscustomobject]@{ Check = ".NET 10 ASP.NET Runtime"; Status = $(if ($hasAspNet10Runtime) { "PASS" } else { "FAIL" }); Detail = $aspNet10Detail },
    [pscustomobject]@{ Check = "Vault Server ($vaultContainer)"; Status = $(if ($vaultProbe.State -eq "Unsealed") { "PASS" } else { "WARN" }); Detail = "$($vaultProbe.State): $($vaultProbe.Detail)" },
    [pscustomobject]@{ Check = "Root CA File"; Status = $(if ($caCertExists) { "PASS" } else { "FAIL" }); Detail = "$resolvedCaCertPath (Thumbprint=$caThumbprint)" },
    [pscustomobject]@{ Check = "Transient Client .pfx"; Status = $(if ($pfxExists) { "PASS" } elseif ($certInStore) { "INFO" } else { "WARN" }); Detail = "$resolvedClientPfxPath (Import-only; NOT used at runtime)" },
    [pscustomobject]@{ Check = "Store Client Cert"; Status = $(if ($certInStore) { "PASS" } else { "WARN" }); Detail = "$CertStoreLocation\$CertStoreName -> $storeCertDetail" },
    [pscustomobject]@{ Check = "LocalMachine\Root CA"; Status = $(if ($caInLocalMachineRoot) { "PASS" } else { "INFO" }); Detail = "Present=$caInLocalMachineRoot" },
    [pscustomobject]@{ Check = "winget.exe"; Status = "INFO"; Detail = $(if ($null -ne $wingetCmd) { $wingetCmd.Source } else { "Missing" }) }
)

Write-Host ""
Write-Host "=== Step 1: Mode 2 IIS (Direct mTLS + Windows Cert Store) Prerequisite Report ==="
foreach ($row in $prereqRows) {
    Write-Host ("[{0,-4}] {1,-26} : {2}" -f $row.Status, $row.Check, $row.Detail)
}

if ($isDryRun) {
    Write-Host ""
    Write-Host "=== [DRY-RUN] Mode 2 IIS Setup & Deployment Plan ==="
    Write-Host ""
    Write-Host "--- Step 2: Ensure IIS Windows Features ---"
    if (-not $w3svcInstalled -or -not $appCmdExists) {
        Write-Host "Enable-WindowsOptionalFeature -Online -FeatureName IIS-WebServerRole, IIS-WebServer, IIS-CommonHttpFeatures, IIS-HttpErrors, IIS-ApplicationDevelopment, IIS-WebSockets, IIS-ManagementConsole, IIS-ManagementScriptingTools -All -NoRestart"
    }
    else {
        Write-Host "[SKIP] IIS (W3SVC and appcmd.exe) is already installed."
    }

    Write-Host ""
    Write-Host "--- Step 3: Ensure .NET 10 ASP.NET Core Hosting Bundle (AspNetCoreModuleV2) ---"
    if (-not $ancmV2Exists) {
        Write-Host "winget install --id Microsoft.DotNet.HostingBundle.10 --exact --silent --accept-package-agreements --accept-source-agreements"
        Write-Host "net stop was /y"
        Write-Host "net start w3svc"
        Write-Host "# Verify: Test-Path `"$ancmV2Path`""
    }
    else {
        Write-Host "[SKIP] AspNetCoreModuleV2 is already installed at '$ancmV2Path'."
    }

    Write-Host ""
    Write-Host "--- Step 4: Ensure Client Cert in Cert:\$CertStoreLocation\$CertStoreName & Root CA in Cert:\LocalMachine\Root ---"
    if (-not $certInStore) {
        Write-Host "Import-PfxCertificate -FilePath `"$resolvedClientPfxPath`" -CertStoreLocation `"Cert:\$CertStoreLocation\$CertStoreName`" -Password <PFX_IMPORT_PASSWORD> -Exportable:`$false"
    }
    else {
        Write-Host "[SKIP] Client certificate already exists in Cert:\$CertStoreLocation\$CertStoreName ($($storeCert.Thumbprint))."
    }
    if (-not $caInLocalMachineRoot) {
        Write-Host "Import-Certificate -FilePath `"$resolvedCaCertPath`" -CertStoreLocation `"Cert:\LocalMachine\Root`""
    }
    else {
        Write-Host "[SKIP] Root CA certificate already exists in Cert:\LocalMachine\Root."
    }

    Write-Host ""
    Write-Host "--- Step 5: Deploy Mode 2 IIS Site ($directSiteName on :$Port) ---"
    $thumbArg = if ([string]::IsNullOrEmpty($normalizedThumbprint)) { "" } else { " -CertThumbprint `"$normalizedThumbprint`"" }
    Write-Host ".\scripts\deploy-iis.ps1 -SiteName `"$directSiteName`" -AppPoolName `"$directAppPoolName`" -Port $Port -PublishPath `"$directPublishPath`" -CaCertPath `"$resolvedCaCertPath`" -VaultAddress `"$VaultAddress`" -CertStoreLocation `"$CertStoreLocation`" -CertStoreName `"$CertStoreName`" -CertSubjectName `"$CertSubjectName`"$thumbArg"

    Write-Host ""
    Write-Host "--- Step 6: Grant Read-Only Private Key ACL & Recycle AppPool ---"
    $thumbDisplay = if ($certInStore) { $storeCert.Thumbprint } elseif (-not [string]::IsNullOrEmpty($normalizedThumbprint)) { $normalizedThumbprint } else { "<THUMBPRINT>" }
    Write-Host "icacls.exe `"<MachineKeyPath_For_$thumbDisplay>`" /grant `"IIS AppPool\${directAppPoolName}:R`""
    Write-Host "`"$appCmdPath`" recycle apppool /apppool.name:`"$directAppPoolName`""

    Write-Host ""
    Write-Host "--- Step 7: Live HTTP & Antiforgery POST Verification ---"
    Write-Host "GET  http://localhost:$Port/api/status -> Server~Microsoft-IIS, mode=DirectMtls, certSource=WindowsStore, authStatus=Pass, directVaultApiCalled=true, secretLen>0 (no agentFileInfo)"
    Write-Host "GET  http://localhost:$Port/           -> Server~Microsoft-IIS, HTTP 200"
    Write-Host "POST http://localhost:$Port/?handler=TestDirectAuthorized   (with antiforgery token -> Pass)"
    Write-Host "POST http://localhost:$Port/?handler=TestDirectUnauthorized (with antiforgery token -> Fail)"
    Write-Host "POST http://localhost:$Port/?handler=TestDirectNoCert       (with antiforgery token -> Fail)"
    Write-Host ""
    Write-Host "[DRY-RUN] Completed without modifying IIS, certificates, or files."
    exit 0
}

# ==============================================================================
# Live Execution Guards
# ==============================================================================
if (-not $isElevated) {
    throw "Administrator privileges are required for full IIS setup and deployment. Re-run in an elevated PowerShell prompt, or use -DryRun."
}

if (-not (Test-Path -LiteralPath $deployIisScript)) {
    throw "Required script not found: '$deployIisScript'."
}

if (-not $caCertExists) {
    throw "Root CA certificate is missing at '$resolvedCaCertPath'. Run '.\scripts\bootstrap-vault.ps1' first."
}

if ($vaultProbe.State -eq "Sealed") {
    Write-Host "Vault Server is sealed; running unseal-vault.ps1..."
    & $unsealVaultScript
    $vaultProbe = Get-VaultServerProbe
}
if ($vaultProbe.State -ne "Unsealed") {
    throw "Vault Server ($vaultContainer) is not ready ($($vaultProbe.State): $($vaultProbe.Detail)). Start Docker Vault and run '.\scripts\bootstrap-vault.ps1' first."
}

# ==============================================================================
# Step 2: Enable IIS Features if missing
# ==============================================================================
Write-Host ""
Write-Host "=== Step 2: Ensuring IIS Role & Features ==="
if (-not $w3svcInstalled -or -not $appCmdExists) {
    $iisFeatures = @(
        "IIS-WebServerRole",
        "IIS-WebServer",
        "IIS-CommonHttpFeatures",
        "IIS-HttpErrors",
        "IIS-ApplicationDevelopment",
        "IIS-WebSockets",
        "IIS-ManagementConsole",
        "IIS-ManagementScriptingTools"
    )
    $featureResult = Enable-WindowsOptionalFeature -Online -FeatureName $iisFeatures -All -NoRestart
    if ($null -ne $featureResult -and $featureResult.RestartNeeded) {
        Write-Warning "Windows reported a pending restart after enabling IIS features. Continuing verification..."
    }
    if (-not (Test-Path -LiteralPath $appCmdPath)) {
        throw "IIS feature installation completed, but '$appCmdPath' is still missing."
    }
}
else {
    Write-Host "IIS (W3SVC and appcmd.exe) is already installed."
}

$w3svcAfter = Get-Service -Name "W3SVC" -ErrorAction SilentlyContinue
if ($null -eq $w3svcAfter) {
    throw "W3SVC service was not found after IIS installation."
}
if ($w3svcAfter.Status -ne "Running") {
    Start-Service -Name "W3SVC"
}

# ==============================================================================
# Step 3: Install .NET 10 ASP.NET Core Hosting Bundle if AspNetCoreModuleV2 missing
# ==============================================================================
Write-Host ""
Write-Host "=== Step 3: Ensuring .NET 10 ASP.NET Core Hosting Bundle (AspNetCoreModuleV2) ==="
if (-not (Test-Path -LiteralPath $ancmV2Path)) {
    if ($null -eq $wingetCmd) {
        throw "AspNetCoreModuleV2 is missing ('$ancmV2Path') and winget.exe is not available."
    }
    $wingetInstall = Invoke-NativeCommand -FilePath $wingetCmd.Source -Arguments @(
        "install", "--id", "Microsoft.DotNet.HostingBundle.10",
        "--exact", "--silent", "--accept-package-agreements", "--accept-source-agreements"
    ) -IgnoreExitCode
    if ($wingetInstall.ExitCode -ne 0) {
        throw "winget failed to install Microsoft.DotNet.HostingBundle.10 (exit code $($wingetInstall.ExitCode)).`n$($wingetInstall.Output)"
    }
    $wasService = Get-Service -Name "WAS" -ErrorAction SilentlyContinue
    if ($null -ne $wasService -and $wasService.Status -ne "Stopped") {
        [void](Invoke-NativeCommand -FilePath "net.exe" -Arguments @("stop", "was", "/y") -IgnoreExitCode)
    }
    [void](Invoke-NativeCommand -FilePath "net.exe" -Arguments @("start", "w3svc"))
    if (-not (Test-Path -LiteralPath $ancmV2Path)) {
        throw "Hosting Bundle installation finished, but '$ancmV2Path' is still missing."
    }
}
else {
    Write-Host "AspNetCoreModuleV2 is already installed at '$ancmV2Path'."
}

# ==============================================================================
# Step 4: Ensure Client Certificate in Windows Store & Root CA in LocalMachine\Root
# ==============================================================================
Write-Host ""
Write-Host "=== Step 4: Ensuring Certificates in Windows Certificate Store ==="
if ($null -eq $storeCert) {
    if (-not $pfxExists) {
        throw "Client certificate not found in Cert:\$CertStoreLocation\$CertStoreName and transient import file '$resolvedClientPfxPath' does not exist."
    }
    $importPass = $PfxImportPassword
    if ($null -eq $importPass) {
        $importPass = Read-Host -Prompt "Enter password for transient .pfx import '$resolvedClientPfxPath'" -AsSecureString
    }
    Write-Host "Importing '$resolvedClientPfxPath' into Cert:\$CertStoreLocation\$CertStoreName (non-exportable)..."
    $storeCert = Import-PfxCertificate `
        -FilePath $resolvedClientPfxPath `
        -CertStoreLocation "Cert:\$CertStoreLocation\$CertStoreName" `
        -Password $importPass `
        -Exportable:$false
    Write-Host "Imported client certificate (Thumbprint: $($storeCert.Thumbprint))."
}
else {
    Write-Host "Client certificate already present in Cert:\$CertStoreLocation\$CertStoreName (Thumbprint: $($storeCert.Thumbprint))."
}

if (-not $caInLocalMachineRoot) {
    Write-Host "Importing '$resolvedCaCertPath' into Cert:\LocalMachine\Root..."
    [void](Import-Certificate -FilePath $resolvedCaCertPath -CertStoreLocation "Cert:\LocalMachine\Root")
}
else {
    Write-Host "Root CA already present in Cert:\LocalMachine\Root (Thumbprint: $caThumbprint)."
}

# ==============================================================================
# Step 5: Deploy Mode 2 IIS Site (:8086)
# ==============================================================================
Write-Host ""
Write-Host "=== Step 5: Deploying IIS Site ($directSiteName on :$Port) ==="
& $deployIisScript `
    -SiteName $directSiteName `
    -AppPoolName $directAppPoolName `
    -Port $Port `
    -PublishPath $directPublishPath `
    -CaCertPath $resolvedCaCertPath `
    -VaultAddress $VaultAddress `
    -CertStoreLocation $CertStoreLocation `
    -CertStoreName $CertStoreName `
    -CertSubjectName $CertSubjectName `
    -CertThumbprint $normalizedThumbprint

# ==============================================================================
# Step 6: Grant Read-only Private Key ACL to AppPool & Recycle
# ==============================================================================
Write-Host ""
Write-Host "=== Step 6: Granting Private Key Read ACL ==="
$machineKeyFilePath = Get-MachineKeyFilePath -Certificate $storeCert
if ([string]::IsNullOrWhiteSpace($machineKeyFilePath)) {
    throw "Unable to resolve CNG/RSA machine key file path for certificate '$($storeCert.Thumbprint)'."
}

$directAppPoolIdentity = "IIS AppPool\$directAppPoolName"
[void](Invoke-NativeCommand -FilePath "icacls.exe" -Arguments @($machineKeyFilePath, "/grant", "${directAppPoolIdentity}:R"))
Write-Host "Granted Read-only private key ACL on '$machineKeyFilePath' to '$directAppPoolIdentity'."

[void](Invoke-NativeCommand -FilePath $appCmdPath -Arguments @("recycle", "apppool", "/apppool.name:$directAppPoolName") -IgnoreExitCode)

# ==============================================================================
# Step 7: Live HTTP & Antiforgery POST Verification
# ==============================================================================
Write-Host ""
Write-Host "=== Step 7: Live HTTP & Antiforgery POST Verification ==="
$directBaseUrl = "http://localhost:$Port"

$respStatus = Invoke-HttpGetWithRetry -Url "$directBaseUrl/api/status"
$respHome = Invoke-HttpGetWithRetry -Url "$directBaseUrl/"

foreach ($item in @(
    @{ Url = "$directBaseUrl/api/status"; Resp = $respStatus },
    @{ Url = "$directBaseUrl/"; Resp = $respHome }
)) {
    if ($item.Resp.StatusCode -ne 200) {
        throw "Expected HTTP 200 from '$($item.Url)', got $($item.Resp.StatusCode)."
    }
    $serverHeader = [string]$item.Resp.Headers["Server"]
    if ($serverHeader -notmatch "Microsoft-IIS") {
        throw "Expected 'Server' header containing 'Microsoft-IIS' from '$($item.Url)', got '$serverHeader'."
    }
    Write-Host ("[PASS] GET {0} -> HTTP 200 (Server: {1})" -f $item.Url, $serverHeader)
}

$json = $respStatus.Content | ConvertFrom-Json
if ($json.mode -ne "DirectMtls") { throw "Expected mode='DirectMtls', got '$($json.mode)'." }
if ($json.certSource -ne "WindowsStore") { throw "Expected certSource='WindowsStore', got '$($json.certSource)'." }
if ($json.authStatus -ne "Pass") { throw "Expected authStatus='Pass', got '$($json.authStatus)'." }
if ($json.directVaultApiCalled -ne $true) { throw "Expected directVaultApiCalled=true, got '$($json.directVaultApiCalled)'." }
if ([string]::IsNullOrWhiteSpace($json.effectiveSecretMessage)) { throw "Expected non-empty effectiveSecretMessage." }
if ($null -ne $json.PSObject.Properties["agentFileInfo"]) { throw "Unexpected 'agentFileInfo' property in Mode 2 /api/status response." }

Write-Host ("[PASS] :{0} /api/status -> mode={1}, certSource={2}, authStatus={3}, directVaultApiCalled={4}, secretLen={5}" -f `
    $Port, $json.mode, $json.certSource, $json.authStatus, $json.directVaultApiCalled, $json.effectiveSecretMessage.Length)

Invoke-AntiforgeryPostTest -BaseUrl $directBaseUrl -Handler "TestDirectAuthorized" -ExpectedResult "Pass"
Invoke-AntiforgeryPostTest -BaseUrl $directBaseUrl -Handler "TestDirectUnauthorized" -ExpectedResult "Fail"
Invoke-AntiforgeryPostTest -BaseUrl $directBaseUrl -Handler "TestDirectNoCert" -ExpectedResult "Fail"

Write-Host ""
Write-Host "=== Mode 2 IIS Setup, Deployment, and Live Verification Complete ==="
Write-Host "Site URL   : $directBaseUrl/ (Site=$directSiteName, Pool=$directAppPoolName)"
Write-Host "Cert Store : $CertStoreLocation\$CertStoreName (Lookup=$lookupStrategy, CN=$CertSubjectName, Thumbprint=$($storeCert.Thumbprint))"
