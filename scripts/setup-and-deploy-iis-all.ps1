# Mode 3 (Direct mTLS + PKCS#12 .pfx File): End-to-end IIS host setup and deployment orchestrator.
# Enables IIS & .NET 10 Hosting Bundle (if missing), deploys a single DirectMtls site using PKCS#12
# (.pfx) client certificates with least-privilege NTFS Read ACLs, and runs live HTTP/antiforgery checks.
# No Windows Certificate Store import, no Vault Agent, and no Kubernetes dependencies.
[CmdletBinding()]
param(
    [switch]$DryRun,

    [string]$VaultAddress = "https://localhost:8200",

    [string]$SiteName = "WebfrontNet10-DirectMtls",

    [string]$AppPoolName = "WebfrontNet10DirectPool",

    [ValidateRange(1, 65535)]
    [int]$Port = 8086,

    [string]$PublishPath = "C:\inetpub\wwwroot\WebfrontNet10-DirectMtls",

    [string]$CaCertPath = "",

    [string]$ClientPfxPath = "",

    [string]$ClientPfxPassword = "changeit",

    [string]$UnauthorizedPfxPath = "",

    [string]$UnauthorizedPfxPassword = "changeit"
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$isDryRun = $DryRun.IsPresent
$repoRoot = Split-Path -Parent $PSScriptRoot
$deployIisScript = Join-Path $PSScriptRoot "deploy-iis.ps1"

function Resolve-TargetPath {
    param([Parameter(Mandatory = $true)][string]$PathValue)
    $resolved = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($PathValue)
    return [System.IO.Path]::GetFullPath($resolved)
}

$resolvedCaCertPath = if ([string]::IsNullOrWhiteSpace($CaCertPath)) {
    [System.IO.Path]::GetFullPath((Join-Path $repoRoot "certs\root-ca.crt"))
}
else {
    Resolve-TargetPath -PathValue $CaCertPath
}
$resolvedClientPfxPath = if ([string]::IsNullOrWhiteSpace($ClientPfxPath)) {
    [System.IO.Path]::GetFullPath((Join-Path $repoRoot "certs\webfront-net10.pfx"))
}
else {
    Resolve-TargetPath -PathValue $ClientPfxPath
}
$resolvedUnauthorizedPfxPath = if ([string]::IsNullOrWhiteSpace($UnauthorizedPfxPath)) {
    [System.IO.Path]::GetFullPath((Join-Path $repoRoot "certs\unauthorized-service.pfx"))
}
else {
    Resolve-TargetPath -PathValue $UnauthorizedPfxPath
}
$resolvedPublishPath = Resolve-TargetPath -PathValue $PublishPath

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

    $outputText = (@($output) | ForEach-Object { $_.ToString() }) -join [Environment]::NewLine
    if (-not $IgnoreExitCode -and $exitCode -ne 0) {
        throw "Command failed (exit code $exitCode): $FilePath $($Arguments -join ' ')`n$outputText"
    }

    return [pscustomobject]@{
        ExitCode = $exitCode
        Output   = $outputText.Trim()
    }
}

function Get-VaultHealthProbe {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Address,

        [Parameter(Mandatory = $true)]
        [string]$CaCert
    )

    if (-not (Test-Path -LiteralPath $CaCert -PathType Leaf)) {
        return [pscustomobject]@{ State = "Unknown"; Detail = "Root CA not found at '$CaCert'" }
    }

    $curlCmd = Get-Command -Name "curl.exe" -ErrorAction SilentlyContinue
    if ($null -eq $curlCmd) {
        return [pscustomobject]@{ State = "Unknown"; Detail = "curl.exe not found" }
    }

    $healthUrl = ($Address.TrimEnd('/')) + "/v1/sys/health"
    $res = Invoke-NativeCommand -FilePath $curlCmd.Source -Arguments @(
        "--silent", "--show-error", "--ssl-no-revoke",
        "--cacert", $CaCert,
        "--connect-timeout", "5",
        "--max-time", "8",
        "-o", "NUL",
        "-w", "%{http_code}",
        $healthUrl
    ) -IgnoreExitCode

    $httpCode = $res.Output.Trim()
    if ($res.ExitCode -eq 0 -and $httpCode -eq "200") {
        return [pscustomobject]@{ State = "Unsealed"; Detail = "HTTP 200 (CA-pinned)" }
    }
    elseif ($httpCode -eq "503") {
        return [pscustomobject]@{ State = "Sealed"; Detail = "HTTP 503 (run .\scripts\unseal-vault.ps1)" }
    }
    elseif ($httpCode -eq "501") {
        return [pscustomobject]@{ State = "Uninitialized"; Detail = "HTTP 501 (run .\scripts\bootstrap-vault.ps1)" }
    }
    else {
        return [pscustomobject]@{ State = "Unreachable"; Detail = "ExitCode=$($res.ExitCode), HttpCode='$httpCode'" }
    }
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

$caCertExists = Test-Path -LiteralPath $resolvedCaCertPath -PathType Leaf
$clientPfxExists = Test-Path -LiteralPath $resolvedClientPfxPath -PathType Leaf
$unauthPfxExists = Test-Path -LiteralPath $resolvedUnauthorizedPfxPath -PathType Leaf
$wingetCmd = Get-Command -Name "winget.exe" -ErrorAction SilentlyContinue
$vaultProbe = Get-VaultHealthProbe -Address $VaultAddress -CaCert $resolvedCaCertPath

$prereqRows = @(
    [pscustomobject]@{ Check = "Administrator Elevation"; Status = $(if ($isElevated) { "PASS" } else { "WARN" }); Detail = $(if ($isElevated) { "Elevated" } else { "Not elevated (required for live mode)" }) },
    [pscustomobject]@{ Check = "IIS Service (W3SVC)"; Status = $(if ($w3svcInstalled -and $w3svcStatus -eq "Running") { "PASS" } elseif ($w3svcInstalled) { "WARN" } else { "FAIL" }); Detail = $w3svcStatus },
    [pscustomobject]@{ Check = "IIS appcmd.exe"; Status = $(if ($appCmdExists) { "PASS" } else { "FAIL" }); Detail = $(if ($appCmdExists) { $appCmdPath } else { "Missing ($appCmdPath)" }) },
    [pscustomobject]@{ Check = "AspNetCoreModuleV2"; Status = $(if ($ancmV2Exists) { "PASS" } else { "FAIL" }); Detail = $ancmV2Detail },
    [pscustomobject]@{ Check = ".NET 10 ASP.NET Runtime"; Status = $(if ($hasAspNet10Runtime) { "PASS" } else { "FAIL" }); Detail = $aspNet10Detail },
    [pscustomobject]@{ Check = "Vault Server ($VaultAddress)"; Status = $(if ($vaultProbe.State -eq "Unsealed") { "PASS" } else { "WARN" }); Detail = "$($vaultProbe.State): $($vaultProbe.Detail)" },
    [pscustomobject]@{ Check = "Root CA (root-ca.crt)"; Status = $(if ($caCertExists) { "PASS" } else { "FAIL" }); Detail = "$resolvedCaCertPath (Exists=$caCertExists)" },
    [pscustomobject]@{ Check = "Authorized PFX"; Status = $(if ($clientPfxExists) { "PASS" } else { "FAIL" }); Detail = "$resolvedClientPfxPath (Exists=$clientPfxExists)" },
    [pscustomobject]@{ Check = "Unauthorized PFX"; Status = $(if ($unauthPfxExists) { "PASS" } else { "FAIL" }); Detail = "$resolvedUnauthorizedPfxPath (Exists=$unauthPfxExists)" },
    [pscustomobject]@{ Check = "winget.exe"; Status = "INFO"; Detail = $(if ($null -ne $wingetCmd) { $wingetCmd.Source } else { "Missing" }) }
)

Write-Host ""
Write-Host "=== Step 1: Mode 3 (Direct mTLS + PKCS#12 .pfx) IIS Prerequisite Report ==="
foreach ($row in $prereqRows) {
    Write-Host ("[{0,-4}] {1,-28} : {2}" -f $row.Status, $row.Check, $row.Detail)
}

if ($isDryRun) {
    Write-Host ""
    Write-Host "=== [DRY-RUN] Mode 3 IIS Full Setup & Deployment Plan ==="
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
    Write-Host "--- Step 4: Deploy Mode 3 IIS Site (DirectMtls + PKCS#12 .pfx File on :$Port) ---"
    Write-Host ".\scripts\deploy-iis.ps1 -SiteName `"$SiteName`" -AppPoolName `"$AppPoolName`" -Port $Port -PublishPath `"$resolvedPublishPath`" -CaCertPath `"$resolvedCaCertPath`" -ClientPfxPath `"$resolvedClientPfxPath`" -UnauthorizedPfxPath `"$resolvedUnauthorizedPfxPath`" -VaultAddress `"$VaultAddress`""
    Write-Host "# Note: Grants least-privilege NTFS Read (:R) ACLs on root-ca.crt and .pfx files to IIS AppPool\$AppPoolName."
    Write-Host "# Guardrail: Zero Windows Certificate Store import, zero Vault Agent, zero Kubernetes."

    Write-Host ""
    Write-Host "--- Step 5: Live HTTP & Antiforgery POST Verification ---"
    Write-Host "GET  http://localhost:$Port/api/status                  -> Server~Microsoft-IIS, mode=DirectMtls, certSource=Pkcs12File, authStatus=Pass, directVaultApiCalled=true, non-empty effectiveSecretMessage"
    Write-Host "GET  http://localhost:$Port/                            -> Server~Microsoft-IIS, HTTP 200"
    Write-Host "POST http://localhost:$Port/?handler=TestDirectAuthorized   (with antiforgery token -> Pass)"
    Write-Host "POST http://localhost:$Port/?handler=TestDirectUnauthorized (with antiforgery token -> Fail)"
    Write-Host "POST http://localhost:$Port/?handler=TestDirectNoCert       (with antiforgery token -> Fail)"
    Write-Host ""
    Write-Host "[DRY-RUN] Completed without modifying IIS, certificates, services, or files."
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

foreach ($requiredFile in @($resolvedCaCertPath, $resolvedClientPfxPath, $resolvedUnauthorizedPfxPath)) {
    if (-not (Test-Path -LiteralPath $requiredFile -PathType Leaf)) {
        throw "Required PKI file missing: '$requiredFile'. Run '.\scripts\bootstrap-vault.ps1' or pass explicit certificate paths."
    }
}

if ($vaultProbe.State -ne "Unsealed") {
    throw "Vault Server at '$VaultAddress' is not ready ($($vaultProbe.State): $($vaultProbe.Detail)). Ensure Docker Vault is running and unsealed."
}

# ==============================================================================
# Step 2: Enable IIS Features if missing
# ==============================================================================
Write-Host ""
Write-Host "=== Step 2: Ensuring IIS Role & Features ==="
if (-not $w3svcInstalled -or -not $appCmdExists) {
    Write-Host "Enabling IIS optional Windows features..."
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
    Write-Host "Starting W3SVC service..."
    Start-Service -Name "W3SVC"
}

# ==============================================================================
# Step 3: Install .NET 10 ASP.NET Core Hosting Bundle if AspNetCoreModuleV2 missing
# ==============================================================================
Write-Host ""
Write-Host "=== Step 3: Ensuring .NET 10 ASP.NET Core Hosting Bundle (AspNetCoreModuleV2) ==="
if (-not (Test-Path -LiteralPath $ancmV2Path)) {
    if ($null -eq $wingetCmd) {
        throw "AspNetCoreModuleV2 is missing ('$ancmV2Path') and winget.exe is not available. Install the .NET 10 ASP.NET Core Hosting Bundle manually and restart WAS/W3SVC."
    }

    Write-Host "Installing Microsoft.DotNet.HostingBundle.10 via winget..."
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
    Write-Host "Verified AspNetCoreModuleV2 installed at '$ancmV2Path'."
}
else {
    Write-Host "AspNetCoreModuleV2 is already installed at '$ancmV2Path'."
}

# ==============================================================================
# Step 4: Deploy Mode 3 IIS Site (DirectMtls + PKCS#12 .pfx File)
# ==============================================================================
Write-Host ""
Write-Host "=== Step 4: Deploying Mode 3 IIS Site ($SiteName on :$Port) ==="
& $deployIisScript `
    -SiteName $SiteName `
    -AppPoolName $AppPoolName `
    -Port $Port `
    -PublishPath $resolvedPublishPath `
    -CaCertPath $resolvedCaCertPath `
    -ClientPfxPath $resolvedClientPfxPath `
    -ClientPfxPassword $ClientPfxPassword `
    -UnauthorizedPfxPath $resolvedUnauthorizedPfxPath `
    -UnauthorizedPfxPassword $UnauthorizedPfxPassword `
    -VaultAddress $VaultAddress

# ==============================================================================
# Step 5: Live HTTP & Antiforgery POST Verification
# ==============================================================================
Write-Host ""
Write-Host "=== Step 5: Verifying Live Mode 3 IIS Site (http://localhost:$Port) ==="
$baseUrl = "http://localhost:$Port"

$statusResp = Invoke-HttpGetWithRetry -Url "$baseUrl/api/status"
$serverHeader = "$($statusResp.Headers['Server'])"
if ($serverHeader -notmatch 'Microsoft-IIS') {
    throw "Expected Server header matching 'Microsoft-IIS' on '$baseUrl/api/status', got '$serverHeader'."
}

$status = $statusResp.Content | ConvertFrom-Json
if ($status.mode -ne "DirectMtls") { throw "Expected mode='DirectMtls', got '$($status.mode)'." }
if ($status.certSource -ne "Pkcs12File") { throw "Expected certSource='Pkcs12File', got '$($status.certSource)'." }
if ($status.authStatus -ne "Pass") { throw "Expected authStatus='Pass', got '$($status.authStatus)'." }
if ($status.directVaultApiCalled -ne $true) { throw "Expected directVaultApiCalled=true, got '$($status.directVaultApiCalled)'." }
if ([string]::IsNullOrWhiteSpace($status.effectiveSecretMessage)) { throw "Expected non-empty effectiveSecretMessage." }

Write-Host "[PASS] GET $baseUrl/api/status -> Server=$serverHeader, mode=$($status.mode), certSource=$($status.certSource), authStatus=$($status.authStatus), directVaultApiCalled=$($status.directVaultApiCalled), secret=non-empty (redacted)"

$homeResp = Invoke-HttpGetWithRetry -Url "$baseUrl/"
if ($homeResp.StatusCode -ne 200) {
    throw "GET '$baseUrl/' returned HTTP $($homeResp.StatusCode)."
}
Write-Host "[PASS] GET $baseUrl/ -> HTTP 200"

Invoke-AntiforgeryPostTest -BaseUrl $baseUrl -Handler "TestDirectAuthorized" -ExpectedResult "Pass" -RequiredSubstring "secret-box--populated"
Invoke-AntiforgeryPostTest -BaseUrl $baseUrl -Handler "TestDirectUnauthorized" -ExpectedResult "Fail" -RequiredSubstring "Fallback to appsettings.json"
Invoke-AntiforgeryPostTest -BaseUrl $baseUrl -Handler "TestDirectNoCert" -ExpectedResult "Fail" -RequiredSubstring "Fallback to appsettings.json"

Write-Host ""
Write-Host "Mode 3 IIS setup, deployment, and live verification completed successfully."
