[CmdletBinding()]
param(
    [switch]$DryRun,

    [string]$VaultAddress = "https://localhost:8200",

    [ValidateRange(1, 65535)]
    [int]$AgentPort = 8085,

    [ValidateRange(1, 65535)]
    [int]$DirectPort = 8086
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$isDryRun = $DryRun.IsPresent
$repoRoot = Split-Path -Parent $PSScriptRoot
$deployIisScript = Join-Path $PSScriptRoot "deploy-iis.ps1"
$installVaultAgentScript = Join-Path $PSScriptRoot "install-vault-agent.ps1"
$registerVaultServiceScript = Join-Path $PSScriptRoot "register-vault-agent-service.ps1"
$unsealVaultScript = Join-Path $PSScriptRoot "unseal-vault.ps1"

$vaultExePath = Join-Path $repoRoot "tools\vault.exe"
$certsDir = Join-Path $repoRoot "certs"
$caCertPath = Join-Path $certsDir "root-ca.crt"
$clientPfxPath = Join-Path $certsDir "webfront-net10.pfx"
$clientCertPath = Join-Path $certsDir "webfront-net10.crt"
$clientKeyPath = Join-Path $certsDir "webfront-net10.key"
$unauthorizedPfxPath = Join-Path $certsDir "unauthorized-service.pfx"

$agentDir = Join-Path $repoRoot "vault\agent"
$agentOutputPath = Join-Path $agentDir "appsettings.vault.json"
$agentTemplateHclPath = Join-Path $agentDir "vault-agent.template.hcl"
$agentTemplateSourcePath = Join-Path $agentDir "appsettings.vault.json.ctmpl"
$agentRuntimeHclPath = Join-Path $agentDir "vault-agent.runtime.hcl"
$agentTokenSinkPath = Join-Path $agentDir "token"

$agentSiteName = "WebfrontNet10-Agent"
$agentAppPoolName = "WebfrontNet10AgentPool"
$agentPublishPath = "C:\inetpub\wwwroot\WebfrontNet10-Agent"

$directSiteName = "WebfrontNet10-DirectMtls"
$directAppPoolName = "WebfrontNet10DirectPool"
$directPublishPath = "C:\inetpub\wwwroot\WebfrontNet10-DirectMtls"

$serviceOrTaskName = "WebfrontVaultAgent"
$pfxPasswordPlain = "changeit"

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

function Refresh-ProcessPath {
    $machinePath = [Environment]::GetEnvironmentVariable("Path", "Machine")
    $userPath = [Environment]::GetEnvironmentVariable("Path", "User")
    $combined = @($machinePath, $userPath) | Where-Object { -not [string]::IsNullOrWhiteSpace($_) }
    if ($combined.Count -gt 0) {
        $env:Path = $combined -join ";"
    }
}

function Resolve-NssmPath {
    Refresh-ProcessPath

    $cmd = Get-Command -Name "nssm.exe" -ErrorAction SilentlyContinue
    if ($null -ne $cmd -and (Test-Path -LiteralPath $cmd.Source)) {
        return $cmd.Source
    }

    $candidatePaths = @(
        (Join-Path $env:LOCALAPPDATA "Microsoft\WinGet\Links\nssm.exe"),
        (Join-Path $env:ProgramFiles "NSSM\win64\nssm.exe"),
        (Join-Path $env:ProgramFiles "NSSM\nssm.exe"),
        (Join-Path $env:ProgramFiles "nssm\nssm.exe"),
        (Join-Path $env:ProgramData "chocolatey\bin\nssm.exe"),
        (Join-Path $repoRoot "tools\nssm.exe")
    )

    foreach ($candidate in $candidatePaths) {
        if (-not [string]::IsNullOrWhiteSpace($candidate) -and (Test-Path -LiteralPath $candidate)) {
            return $candidate
        }
    }

    $wingetPackagesDir = Join-Path $env:LOCALAPPDATA "Microsoft\WinGet\Packages"
    if (Test-Path -LiteralPath $wingetPackagesDir) {
        $found = Get-ChildItem -Path $wingetPackagesDir -Filter "nssm.exe" -Recurse -ErrorAction SilentlyContinue |
            Sort-Object { if ($_.FullName -match 'win64') { 0 } else { 1 } } |
            Select-Object -First 1
        if ($null -ne $found) {
            return $found.FullName
        }
    }

    return $null
}

function ConvertTo-HclPath {
    param([Parameter(Mandatory = $true)][string]$Path)
    return ([System.IO.Path]::GetFullPath($Path)).Replace('\', '/')
}

function Get-CertificateThumbprintFromFile {
    param(
        [Parameter(Mandatory = $true)]
        [string]$FilePath,

        [string]$Password = ""
    )

    $cert = $null
    try {
        if ([string]::IsNullOrEmpty($Password)) {
            $cert = New-Object System.Security.Cryptography.X509Certificates.X509Certificate2($FilePath)
        }
        else {
            $cert = New-Object System.Security.Cryptography.X509Certificates.X509Certificate2(
                $FilePath,
                $Password,
                [System.Security.Cryptography.X509Certificates.X509KeyStorageFlags]::EphemeralKeySet
            )
        }
        return $cert.Thumbprint
    }
    finally {
        if ($null -ne $cert) {
            $cert.Dispose()
        }
    }
}

function Get-VaultServerProbe {
    param(
        [Parameter(Mandatory = $true)]
        [string]$VaultBinary,

        [Parameter(Mandatory = $true)]
        [string]$Address,

        [Parameter(Mandatory = $true)]
        [string]$CaCert
    )

    if (-not (Test-Path -LiteralPath $VaultBinary)) {
        return [pscustomobject]@{ State = "Unknown"; Detail = "tools\vault.exe not present yet" }
    }

    $prevAddr = $env:VAULT_ADDR
    $prevCa = $env:VAULT_CACERT
    $prevEap = $ErrorActionPreference
    try {
        $env:VAULT_ADDR = $Address
        if (Test-Path -LiteralPath $CaCert) {
            $env:VAULT_CACERT = $CaCert
        }
        $ErrorActionPreference = "Continue"
        $raw = & $VaultBinary status -format=json 2>&1
        $exitCode = $LASTEXITCODE
    }
    catch {
        return [pscustomobject]@{ State = "Unreachable"; Detail = $_.Exception.Message }
    }
    finally {
        $ErrorActionPreference = $prevEap
        $env:VAULT_ADDR = $prevAddr
        $env:VAULT_CACERT = $prevCa
    }

    $text = (@($raw) | ForEach-Object { $_.ToString() }) -join "`n"
    if ($exitCode -eq 0) {
        try {
            $parsed = $text | ConvertFrom-Json
            return [pscustomobject]@{ State = "Unsealed"; Detail = "Initialized=$($parsed.initialized), Sealed=$($parsed.sealed), Version=$($parsed.version)" }
        }
        catch {
            return [pscustomobject]@{ State = "Unsealed"; Detail = "Reachable and unsealed" }
        }
    }
    elseif ($exitCode -eq 2) {
        return [pscustomobject]@{ State = "Sealed"; Detail = "Reachable but sealed (needs unseal-vault.ps1)" }
    }
    else {
        return [pscustomobject]@{ State = "Unreachable"; Detail = "ExitCode=$exitCode ($($text.Trim()))" }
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

    if ([string]::IsNullOrWhiteSpace($uniqueName) -and $null -ne $Certificate.PrivateKey) {
        try {
            if ($null -ne $Certificate.PrivateKey.CspKeyContainerInfo) {
                $uniqueName = $Certificate.PrivateKey.CspKeyContainerInfo.UniqueKeyContainerName
            }
        }
        catch {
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
            $resp = Invoke-WebRequest -Uri $Url -UseBasicParsing -TimeoutSec 15
            return $resp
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

    $tokenMatch = [regex]::Match($getResp.Content, 'name="__RequestVerificationToken"[^>]*value="([^"]+)"')
    if (-not $tokenMatch.Success) {
        $tokenMatch = [regex]::Match($getResp.Content, 'value="([^"]+)"[^>]*name="__RequestVerificationToken"')
    }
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

$vaultExeExists = Test-Path -LiteralPath $vaultExePath
$vaultExeDetail = "Missing ($vaultExePath)"
if ($vaultExeExists) {
    $vaultVerProbe = Invoke-NativeCommand -FilePath $vaultExePath -Arguments @("version") -IgnoreExitCode
    $vaultExeDetail = if ($vaultVerProbe.ExitCode -eq 0) { $vaultVerProbe.Output } else { "Present ($vaultExePath)" }
}

$pfxExists = Test-Path -LiteralPath $clientPfxPath
$caCertExists = Test-Path -LiteralPath $caCertPath
$unauthPfxExists = Test-Path -LiteralPath $unauthorizedPfxPath
$agentTemplatesExist = (Test-Path -LiteralPath $agentTemplateHclPath) -and (Test-Path -LiteralPath $agentTemplateSourcePath)

$pfxThumbprint = $null
if ($pfxExists) {
    $pfxThumbprint = Get-CertificateThumbprintFromFile -FilePath $clientPfxPath -Password $pfxPasswordPlain
}
$caThumbprint = $null
if ($caCertExists) {
    $caThumbprint = Get-CertificateThumbprintFromFile -FilePath $caCertPath
}

$certInLocalMachineMy = $false
if (-not [string]::IsNullOrWhiteSpace($pfxThumbprint)) {
    $existingMy = @(Get-ChildItem -Path "Cert:\LocalMachine\My" -ErrorAction SilentlyContinue | Where-Object { $_.Thumbprint -eq $pfxThumbprint -and $_.HasPrivateKey })
    $certInLocalMachineMy = $existingMy.Count -gt 0
}

$caInLocalMachineRoot = $false
if (-not [string]::IsNullOrWhiteSpace($caThumbprint)) {
    $existingRoot = @(Get-ChildItem -Path "Cert:\LocalMachine\Root" -ErrorAction SilentlyContinue | Where-Object { $_.Thumbprint -eq $caThumbprint })
    $caInLocalMachineRoot = $existingRoot.Count -gt 0
}

$nssmPath = Resolve-NssmPath
$wingetCmd = Get-Command -Name "winget.exe" -ErrorAction SilentlyContinue
$vaultService = Get-Service -Name $serviceOrTaskName -ErrorAction SilentlyContinue
$vaultTask = Get-ScheduledTask -TaskName $serviceOrTaskName -ErrorAction SilentlyContinue
$vaultProbe = Get-VaultServerProbe -VaultBinary $vaultExePath -Address $VaultAddress -CaCert $caCertPath

$prereqRows = @(
    [pscustomobject]@{ Check = "Administrator Elevation"; Status = $(if ($isElevated) { "PASS" } else { "WARN" }); Detail = $(if ($isElevated) { "Elevated" } else { "Not elevated (required for live mode)" }) },
    [pscustomobject]@{ Check = "IIS Service (W3SVC)"; Status = $(if ($w3svcInstalled -and $w3svcStatus -eq "Running") { "PASS" } elseif ($w3svcInstalled) { "WARN" } else { "FAIL" }); Detail = $w3svcStatus },
    [pscustomobject]@{ Check = "IIS appcmd.exe"; Status = $(if ($appCmdExists) { "PASS" } else { "FAIL" }); Detail = $(if ($appCmdExists) { $appCmdPath } else { "Missing ($appCmdPath)" }) },
    [pscustomobject]@{ Check = "AspNetCoreModuleV2"; Status = $(if ($ancmV2Exists) { "PASS" } else { "FAIL" }); Detail = $ancmV2Detail },
    [pscustomobject]@{ Check = ".NET 10 ASP.NET Runtime"; Status = $(if ($hasAspNet10Runtime) { "PASS" } else { "FAIL" }); Detail = $aspNet10Detail },
    [pscustomobject]@{ Check = "tools\vault.exe"; Status = $(if ($vaultExeExists) { "PASS" } else { "WARN" }); Detail = $vaultExeDetail },
    [pscustomobject]@{ Check = "Vault Server ($VaultAddress)"; Status = $(if ($vaultProbe.State -eq "Unsealed") { "PASS" } elseif ($vaultProbe.State -eq "Sealed") { "WARN" } else { "WARN" }); Detail = "$($vaultProbe.State): $($vaultProbe.Detail)" },
    [pscustomobject]@{ Check = "certs\webfront-net10.pfx"; Status = $(if ($pfxExists) { "PASS" } else { "FAIL" }); Detail = $(if ($pfxExists) { "$clientPfxPath (Thumbprint=$pfxThumbprint)" } else { "Missing ($clientPfxPath)" }) },
    [pscustomobject]@{ Check = "certs\root-ca.crt"; Status = $(if ($caCertExists) { "PASS" } else { "FAIL" }); Detail = $(if ($caCertExists) { "$caCertPath (Thumbprint=$caThumbprint)" } else { "Missing ($caCertPath)" }) },
    [pscustomobject]@{ Check = "LocalMachine\My Client Cert"; Status = $(if ($certInLocalMachineMy) { "PASS" } else { "INFO" }); Detail = "PresentWithPrivateKey=$certInLocalMachineMy" },
    [pscustomobject]@{ Check = "LocalMachine\Root CA Cert"; Status = $(if ($caInLocalMachineRoot) { "PASS" } else { "INFO" }); Detail = "Present=$caInLocalMachineRoot" },
    [pscustomobject]@{ Check = "nssm.exe / winget.exe"; Status = "INFO"; Detail = "NSSM=$(if ($null -ne $nssmPath) { $nssmPath } else { 'Missing' }); winget=$(if ($null -ne $wingetCmd) { $wingetCmd.Source } else { 'Missing' })" },
    [pscustomobject]@{ Check = "Vault Agent Host Runner"; Status = "INFO"; Detail = "Service=$(if ($null -ne $vaultService) { $vaultService.Status } else { 'NotRegistered' }); Task=$(if ($null -ne $vaultTask) { $vaultTask.State } else { 'NotRegistered' })" }
)

Write-Host ""
Write-Host "=== Step 1: Dual-Site IIS & Vault Prerequisite Report ==="
foreach ($row in $prereqRows) {
    Write-Host ("[{0,-4}] {1,-28} : {2}" -f $row.Status, $row.Check, $row.Detail)
}

if ($isDryRun) {
    Write-Host ""
    Write-Host "=== [DRY-RUN] Dual-Site IIS Full Setup & Deployment Plan ==="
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
    Write-Host "--- Step 4: Ensure Continuous Vault Agent (1.21.4) ---"
    if (-not $vaultExeExists) {
        Write-Host ".\scripts\install-vault-agent.ps1"
    }
    if ($vaultProbe.State -eq "Sealed") {
        Write-Host ".\scripts\unseal-vault.ps1"
    }
    elseif ($vaultProbe.State -eq "Unreachable") {
        Write-Host "# Ensure Docker Vault is up & bootstrapped, and unseal if needed: .\scripts\unseal-vault.ps1"
    }
    if ($null -eq $nssmPath) {
        Write-Host "winget install --id NSSM.NSSM --exact --silent --accept-package-agreements --accept-source-agreements"
        Write-Host "# If NSSM is available after install:"
        Write-Host ".\scripts\register-vault-agent-service.ps1 -CertType Authorized -ServiceManager NSSM -StartService"
        Write-Host "# Fallback if NSSM remains unavailable: render '$agentRuntimeHclPath' (exit_after_auth=false, exit_on_retry_failure=false) and register SYSTEM Scheduled Task '$serviceOrTaskName' (AtStartup, RestartCount=3, ExecutionTimeLimit=PT0S) + Start-ScheduledTask"
    }
    elseif ($null -eq $vaultService) {
        Write-Host ".\scripts\register-vault-agent-service.ps1 -CertType Authorized -ServiceManager NSSM -NssmPath `"$nssmPath`" -StartService"
    }
    elseif ($vaultService.Status -ne "Running") {
        Write-Host "Start-Service -Name $serviceOrTaskName"
    }
    else {
        Write-Host "[SKIP] Windows Service '$serviceOrTaskName' is already Running."
    }
    Write-Host "# Verify '$agentOutputPath' is rendered within 20s."

    Write-Host ""
    Write-Host "--- Step 5: Deploy IIS Site 1 (Mode 1: VaultAgent on :$AgentPort) ---"
    Write-Host ".\scripts\deploy-iis.ps1 -SiteName `"$agentSiteName`" -AppPoolName `"$agentAppPoolName`" -Port $AgentPort -PublishPath `"$agentPublishPath`" -VaultMode VaultAgent -VaultAddress `"$VaultAddress`""

    Write-Host ""
    Write-Host "--- Step 6: Import Certs, Deploy IIS Site 2 (Mode 2: DirectMtls on :$DirectPort), & Grant Key ACL ---"
    $thumbDisplay = if ([string]::IsNullOrWhiteSpace($pfxThumbprint)) { "<THUMBPRINT>" } else { $pfxThumbprint }
    if (-not $certInLocalMachineMy) {
        Write-Host "Import-PfxCertificate -FilePath `"$clientPfxPath`" -CertStoreLocation `"Cert:\LocalMachine\My`" -Password (ConvertTo-SecureString `"$pfxPasswordPlain`" -AsPlainText -Force) -Exportable:`$false"
    }
    else {
        Write-Host "[SKIP] Client certificate '$thumbDisplay' already exists in Cert:\LocalMachine\My."
    }
    if (-not $caInLocalMachineRoot) {
        Write-Host "Import-Certificate -FilePath `"$caCertPath`" -CertStoreLocation `"Cert:\LocalMachine\Root`""
    }
    else {
        Write-Host "[SKIP] Root CA certificate already exists in Cert:\LocalMachine\Root."
    }
    Write-Host ".\scripts\deploy-iis.ps1 -SiteName `"$directSiteName`" -AppPoolName `"$directAppPoolName`" -Port $DirectPort -PublishPath `"$directPublishPath`" -VaultMode DirectMtls -CertSource File -CertThumbprint `"$thumbDisplay`" -VaultAddress `"$VaultAddress`""
    Write-Host "icacls.exe `"<MachineKeyPath_For_$thumbDisplay>`" /grant `"IIS AppPool\${directAppPoolName}:R`""

    Write-Host ""
    Write-Host "--- Step 7: Live HTTP & Antiforgery POST Verification ---"
    Write-Host "GET http://localhost:$AgentPort/api/status   -> Server~Microsoft-IIS, mode=VaultAgent, authStatus=Pass, directVaultApiCalled=false, non-empty effectiveSecretMessage"
    Write-Host "GET http://localhost:$AgentPort/             -> Server~Microsoft-IIS, HTTP 200"
    Write-Host "GET http://localhost:$DirectPort/api/status  -> Server~Microsoft-IIS, mode=DirectMtls, authStatus=Pass, directVaultApiCalled=true, non-empty effectiveSecretMessage"
    Write-Host "GET http://localhost:$DirectPort/            -> Server~Microsoft-IIS, HTTP 200"
    Write-Host "POST http://localhost:$AgentPort/?handler=InspectAgentFile       (with antiforgery token -> Pass)"
    Write-Host "POST http://localhost:$DirectPort/?handler=TestDirectAuthorized  (with antiforgery token -> Pass)"
    Write-Host "POST http://localhost:$DirectPort/?handler=TestDirectUnauthorized (with antiforgery token -> Fail)"
    Write-Host "POST http://localhost:$DirectPort/?handler=TestDirectNoCert      (with antiforgery token -> Fail)"
    Write-Host "POST http://localhost:$DirectPort/?handler=TestDirectWindowsStore (with antiforgery token -> Pass)"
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

foreach ($requiredScript in @($deployIisScript, $installVaultAgentScript, $registerVaultServiceScript, $unsealVaultScript)) {
    if (-not (Test-Path -LiteralPath $requiredScript)) {
        throw "Required script not found: '$requiredScript'."
    }
}

if (-not $pfxExists -or -not $caCertExists -or -not $unauthPfxExists -or -not (Test-Path -LiteralPath $clientCertPath) -or -not (Test-Path -LiteralPath $clientKeyPath)) {
    throw "Required PKI certificates are missing in '$certsDir'. Run '.\scripts\bootstrap-vault.ps1' first."
}

if (-not $agentTemplatesExist) {
    throw "Required Vault Agent templates are missing in '$agentDir'."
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
        throw "AspNetCoreModuleV2 is missing ('$ancmV2Path') and winget.exe is not available. Please install the .NET 10 ASP.NET Core Hosting Bundle manually from https://dotnet.microsoft.com/en-us/download/dotnet/10.0, run 'net stop was /y; net start w3svc', and re-run this script."
    }

    Write-Host "Installing Microsoft.DotNet.HostingBundle.10 via winget..."
    $wingetInstall = Invoke-NativeCommand -FilePath $wingetCmd.Source -Arguments @(
        "install", "--id", "Microsoft.DotNet.HostingBundle.10",
        "--exact", "--silent", "--accept-package-agreements", "--accept-source-agreements"
    ) -IgnoreExitCode

    if ($wingetInstall.ExitCode -ne 0) {
        throw "winget failed to install Microsoft.DotNet.HostingBundle.10 (exit code $($wingetInstall.ExitCode)). Fallback: download and install the .NET 10 ASP.NET Core Hosting Bundle manually from https://dotnet.microsoft.com/en-us/download/dotnet/10.0, run 'net stop was /y; net start w3svc', and re-run this script.`n$($wingetInstall.Output)"
    }

    Write-Host "Restarting WAS and W3SVC so IIS loads AspNetCoreModuleV2..."
    $wasService = Get-Service -Name "WAS" -ErrorAction SilentlyContinue
    if ($null -ne $wasService -and $wasService.Status -ne "Stopped") {
        [void](Invoke-NativeCommand -FilePath "net.exe" -Arguments @("stop", "was", "/y") -IgnoreExitCode)
    }
    [void](Invoke-NativeCommand -FilePath "net.exe" -Arguments @("start", "w3svc"))

    if (-not (Test-Path -LiteralPath $ancmV2Path)) {
        throw "Microsoft.DotNet.HostingBundle.10 installation finished, but '$ancmV2Path' is still missing. Reboot or reinstall the .NET 10 Hosting Bundle manually."
    }
    Write-Host "Verified AspNetCoreModuleV2 installed at '$ancmV2Path'."
}
else {
    Write-Host "AspNetCoreModuleV2 is already installed at '$ancmV2Path'."
}

# ==============================================================================
# Step 4: Ensure Continuous Vault Agent (1.21.4)
# ==============================================================================
Write-Host ""
Write-Host "=== Step 4: Ensuring Continuous Vault Agent (1.21.4) ==="
if (-not (Test-Path -LiteralPath $vaultExePath)) {
    Write-Host "Installing Vault Agent binary via install-vault-agent.ps1..."
    & $installVaultAgentScript
}

$vaultProbeLive = Get-VaultServerProbe -VaultBinary $vaultExePath -Address $VaultAddress -CaCert $caCertPath
if ($vaultProbeLive.State -eq "Sealed") {
    Write-Host "Vault Server is sealed; running unseal-vault.ps1..."
    & $unsealVaultScript
    $vaultProbeLive = Get-VaultServerProbe -VaultBinary $vaultExePath -Address $VaultAddress -CaCert $caCertPath
}

if ($vaultProbeLive.State -ne "Unsealed") {
    throw "Vault Server at '$VaultAddress' is not ready ($($vaultProbeLive.State): $($vaultProbeLive.Detail)). Start Docker Vault ('docker compose up -d') and run '.\scripts\bootstrap-vault.ps1' first."
}
Write-Host "Verified Vault Server is reachable and unsealed ($($vaultProbeLive.Detail))."

$nssmPath = Resolve-NssmPath
if ($null -eq $nssmPath -and $null -ne $wingetCmd) {
    Write-Host "nssm.exe not found; attempting installation via winget (NSSM.NSSM)..."
    $nssmInstall = Invoke-NativeCommand -FilePath $wingetCmd.Source -Arguments @(
        "install", "--id", "NSSM.NSSM",
        "--exact", "--silent", "--accept-package-agreements", "--accept-source-agreements"
    ) -IgnoreExitCode
    if ($nssmInstall.ExitCode -ne 0) {
        Write-Warning "winget NSSM.NSSM returned exit code $($nssmInstall.ExitCode); will fall back to Scheduled Task if nssm.exe is unavailable."
    }
    $nssmPath = Resolve-NssmPath
}

$agentWaitMarkerUtc = [DateTime]::UtcNow.AddSeconds(-2)
$agentStartedOrRestarted = $false

if ($null -ne $nssmPath) {
    Write-Host "Using NSSM at '$nssmPath' for Windows Service '$serviceOrTaskName'."
    $existingSvc = Get-Service -Name $serviceOrTaskName -ErrorAction SilentlyContinue
    if ($null -eq $existingSvc) {
        $agentWaitMarkerUtc = [DateTime]::UtcNow.AddSeconds(-2)
        & $registerVaultServiceScript -CertType Authorized -ServiceManager NSSM -NssmPath $nssmPath -StartService
        $agentStartedOrRestarted = $true
    }
    elseif ($existingSvc.Status -ne "Running") {
        Write-Host "Starting existing Windows Service '$serviceOrTaskName'..."
        $agentWaitMarkerUtc = [DateTime]::UtcNow.AddSeconds(-2)
        Start-Service -Name $serviceOrTaskName
        $agentStartedOrRestarted = $true
    }
    else {
        Write-Host "Windows Service '$serviceOrTaskName' is already Running."
    }
}
else {
    Write-Host "nssm.exe unavailable; configuring continuous SYSTEM Scheduled Task '$serviceOrTaskName'..."
    $hclContent = Get-Content -LiteralPath $agentTemplateHclPath -Raw
    $hclReplacements = @{
        "__EXIT_AFTER_AUTH__"       = "false"
        "__EXIT_ON_RETRY_FAILURE__" = "false"
        "__CA_CERT__"               = (ConvertTo-HclPath -Path $caCertPath)
        "__CLIENT_CERT__"           = (ConvertTo-HclPath -Path $clientCertPath)
        "__CLIENT_KEY__"            = (ConvertTo-HclPath -Path $clientKeyPath)
        "__TOKEN_SINK__"            = (ConvertTo-HclPath -Path $agentTokenSinkPath)
        "__TEMPLATE_SOURCE__"       = (ConvertTo-HclPath -Path $agentTemplateSourcePath)
        "__TEMPLATE_DEST__"         = (ConvertTo-HclPath -Path $agentOutputPath)
    }
    foreach ($key in $hclReplacements.Keys) {
        $hclContent = $hclContent.Replace($key, $hclReplacements[$key])
    }

    $runtimeDir = Split-Path -Parent $agentRuntimeHclPath
    if (-not (Test-Path -LiteralPath $runtimeDir)) {
        New-Item -ItemType Directory -Path $runtimeDir -Force | Out-Null
    }
    [System.IO.File]::WriteAllText($agentRuntimeHclPath, $hclContent, [System.Text.UTF8Encoding]::new($false))
    Write-Host "Rendered continuous runtime config: '$agentRuntimeHclPath'"

    $existingTask = Get-ScheduledTask -TaskName $serviceOrTaskName -ErrorAction SilentlyContinue
    if ($null -ne $existingTask -and $existingTask.State -eq "Running") {
        Stop-ScheduledTask -TaskName $serviceOrTaskName -ErrorAction SilentlyContinue
        Start-Sleep -Seconds 1
    }

    $taskAction = New-ScheduledTaskAction `
        -Execute $vaultExePath `
        -Argument "agent `"-config=$agentRuntimeHclPath`"" `
        -WorkingDirectory $repoRoot
    $taskTrigger = New-ScheduledTaskTrigger -AtStartup
    $taskPrincipal = New-ScheduledTaskPrincipal `
        -UserId "NT AUTHORITY\SYSTEM" `
        -LogonType ServiceAccount `
        -RunLevel Highest
    $taskSettings = New-ScheduledTaskSettingsSet `
        -AllowStartIfOnBatteries `
        -DontStopIfGoingOnBatteries `
        -ExecutionTimeLimit ([TimeSpan]::Zero) `
        -RestartCount 3 `
        -RestartInterval (New-TimeSpan -Minutes 1) `
        -StartWhenAvailable

    $agentWaitMarkerUtc = [DateTime]::UtcNow.AddSeconds(-2)
    [void](Register-ScheduledTask `
        -TaskName $serviceOrTaskName `
        -Action $taskAction `
        -Trigger $taskTrigger `
        -Principal $taskPrincipal `
        -Settings $taskSettings `
        -Description "Continuous HashiCorp Vault Agent (1.21.4) for Webfront.Net10 IIS" `
        -Force)
    Start-ScheduledTask -TaskName $serviceOrTaskName
    $agentStartedOrRestarted = $true
    Write-Host "Registered and started SYSTEM Scheduled Task '$serviceOrTaskName'."
}

# Verify appsettings.vault.json is freshly rendered within 20s
$renderedOk = $false
$deadline = (Get-Date).AddSeconds(20)
while ((Get-Date) -lt $deadline) {
    if (Test-Path -LiteralPath $agentOutputPath) {
        $item = Get-Item -LiteralPath $agentOutputPath
        $isFresh = (-not $agentStartedOrRestarted) -or ($item.LastWriteTimeUtc -ge $agentWaitMarkerUtc)
        if ($isFresh) {
            try {
                $parsedSecret = (Get-Content -LiteralPath $agentOutputPath -Raw | ConvertFrom-Json)
                if ($null -ne $parsedSecret.AppSettings -and -not [string]::IsNullOrWhiteSpace($parsedSecret.AppSettings.VaultSecretMessage)) {
                    $renderedOk = $true
                    break
                }
            }
            catch {
            }
        }
    }
    Start-Sleep -Seconds 1
}

if (-not $renderedOk) {
    throw "Vault Agent did not render a valid '$agentOutputPath' with AppSettings.VaultSecretMessage within 20 seconds."
}
Write-Host "Verified freshly rendered Vault Agent secret file: '$agentOutputPath'."

# ==============================================================================
# Step 5: Deploy IIS Site 1 (VaultAgent on :8085)
# ==============================================================================
Write-Host ""
Write-Host "=== Step 5: Deploying IIS Site 1 ($agentSiteName on :$AgentPort) ==="
& $deployIisScript `
    -SiteName $agentSiteName `
    -AppPoolName $agentAppPoolName `
    -Port $AgentPort `
    -PublishPath $agentPublishPath `
    -VaultMode "VaultAgent" `
    -VaultAddress $VaultAddress

# ==============================================================================
# Step 6: Import Certs, Deploy IIS Site 2 (DirectMtls on :8086), & Grant Key ACL
# ==============================================================================
Write-Host ""
Write-Host "=== Step 6: Importing Certificates & Deploying IIS Site 2 ($directSiteName on :$DirectPort) ==="

$securePfxPass = ConvertTo-SecureString -String $pfxPasswordPlain -AsPlainText -Force
$existingMyCert = Get-ChildItem -Path "Cert:\LocalMachine\My" -ErrorAction SilentlyContinue |
    Where-Object { $_.Thumbprint -eq $pfxThumbprint -and $_.HasPrivateKey } |
    Select-Object -First 1

if ($null -eq $existingMyCert) {
    Write-Host "Importing '$clientPfxPath' into Cert:\LocalMachine\My..."
    $importedCert = Import-PfxCertificate `
        -FilePath $clientPfxPath `
        -CertStoreLocation "Cert:\LocalMachine\My" `
        -Password $securePfxPass `
        -Exportable:$false
    $pfxThumbprint = $importedCert.Thumbprint
    Write-Host "Imported client certificate into Cert:\LocalMachine\My (Thumbprint: $pfxThumbprint)."
}
else {
    Write-Host "Client certificate already present in Cert:\LocalMachine\My (Thumbprint: $pfxThumbprint)."
}

$existingRootCa = Get-ChildItem -Path "Cert:\LocalMachine\Root" -ErrorAction SilentlyContinue |
    Where-Object { $_.Thumbprint -eq $caThumbprint } |
    Select-Object -First 1

if ($null -eq $existingRootCa) {
    Write-Host "Importing '$caCertPath' into Cert:\LocalMachine\Root..."
    [void](Import-Certificate -FilePath $caCertPath -CertStoreLocation "Cert:\LocalMachine\Root")
    Write-Host "Imported Root CA into Cert:\LocalMachine\Root (Thumbprint: $caThumbprint)."
}
else {
    Write-Host "Root CA already present in Cert:\LocalMachine\Root (Thumbprint: $caThumbprint)."
}

& $deployIisScript `
    -SiteName $directSiteName `
    -AppPoolName $directAppPoolName `
    -Port $DirectPort `
    -PublishPath $directPublishPath `
    -VaultMode "DirectMtls" `
    -CertSource "File" `
    -CertThumbprint $pfxThumbprint `
    -VaultAddress $VaultAddress

# Grant Read-only private key ACL to IIS AppPool\WebfrontNet10DirectPool
$storeCert = Get-ChildItem -Path "Cert:\LocalMachine\My" |
    Where-Object { $_.Thumbprint -eq $pfxThumbprint -and $_.HasPrivateKey } |
    Select-Object -First 1
if ($null -eq $storeCert) {
    throw "Unable to locate imported certificate '$pfxThumbprint' with private key in Cert:\LocalMachine\My."
}

$machineKeyFilePath = Get-MachineKeyFilePath -Certificate $storeCert
if ([string]::IsNullOrWhiteSpace($machineKeyFilePath)) {
    throw "Unable to resolve CNG/RSA machine key file path for certificate '$pfxThumbprint'."
}

$directAppPoolIdentity = "IIS AppPool\$directAppPoolName"
[void](Invoke-NativeCommand -FilePath "icacls.exe" -Arguments @($machineKeyFilePath, "/grant", "${directAppPoolIdentity}:R"))
Write-Host "Granted Read-only private key ACL on '$machineKeyFilePath' to '$directAppPoolIdentity'."

# Recycle DirectPool to ensure worker process picks up private key ACL
[void](Invoke-NativeCommand -FilePath $appCmdPath -Arguments @("recycle", "apppool", "/apppool.name:$directAppPoolName") -IgnoreExitCode)

# ==============================================================================
# Step 7: Live HTTP & Antiforgery POST Verification
# ==============================================================================
Write-Host ""
Write-Host "=== Step 7: Live HTTP & Antiforgery POST Verification ==="

$agentBaseUrl = "http://localhost:$AgentPort"
$directBaseUrl = "http://localhost:$DirectPort"

$resp8085Status = Invoke-HttpGetWithRetry -Url "$agentBaseUrl/api/status"
$resp8085Home = Invoke-HttpGetWithRetry -Url "$agentBaseUrl/"
$resp8086Status = Invoke-HttpGetWithRetry -Url "$directBaseUrl/api/status"
$resp8086Home = Invoke-HttpGetWithRetry -Url "$directBaseUrl/"

foreach ($item in @(
    @{ Url = "$agentBaseUrl/api/status"; Resp = $resp8085Status },
    @{ Url = "$agentBaseUrl/"; Resp = $resp8085Home },
    @{ Url = "$directBaseUrl/api/status"; Resp = $resp8086Status },
    @{ Url = "$directBaseUrl/"; Resp = $resp8086Home }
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

$json8085 = $resp8085Status.Content | ConvertFrom-Json
if ($json8085.mode -ne "VaultAgent") { throw "Expected :$AgentPort mode='VaultAgent', got '$($json8085.mode)'." }
if ($json8085.authStatus -ne "Pass") { throw "Expected :$AgentPort authStatus='Pass', got '$($json8085.authStatus)'." }
if ($json8085.directVaultApiCalled -ne $false) { throw "Expected :$AgentPort directVaultApiCalled=false, got '$($json8085.directVaultApiCalled)'." }
if ([string]::IsNullOrWhiteSpace($json8085.effectiveSecretMessage)) { throw "Expected :$AgentPort non-empty effectiveSecretMessage." }
Write-Host ("[PASS] :$AgentPort /api/status -> mode={0}, authStatus={1}, directVaultApiCalled={2}, secretLen={3}" -f $json8085.mode, $json8085.authStatus, $json8085.directVaultApiCalled, $json8085.effectiveSecretMessage.Length)

$json8086 = $resp8086Status.Content | ConvertFrom-Json
if ($json8086.mode -ne "DirectMtls") { throw "Expected :$DirectPort mode='DirectMtls', got '$($json8086.mode)'." }
if ($json8086.authStatus -ne "Pass") { throw "Expected :$DirectPort authStatus='Pass', got '$($json8086.authStatus)'." }
if ($json8086.directVaultApiCalled -ne $true) { throw "Expected :$DirectPort directVaultApiCalled=true, got '$($json8086.directVaultApiCalled)'." }
if ([string]::IsNullOrWhiteSpace($json8086.effectiveSecretMessage)) { throw "Expected :$DirectPort non-empty effectiveSecretMessage." }
Write-Host ("[PASS] :$DirectPort /api/status -> mode={0}, authStatus={1}, directVaultApiCalled={2}, secretLen={3}" -f $json8086.mode, $json8086.authStatus, $json8086.directVaultApiCalled, $json8086.effectiveSecretMessage.Length)

Invoke-AntiforgeryPostTest -BaseUrl $agentBaseUrl -Handler "InspectAgentFile" -ExpectedResult "Pass" -RequiredSubstring "Direct Vault API Called: <strong>No</strong>"
Invoke-AntiforgeryPostTest -BaseUrl $directBaseUrl -Handler "TestDirectAuthorized" -ExpectedResult "Pass"
Invoke-AntiforgeryPostTest -BaseUrl $directBaseUrl -Handler "TestDirectUnauthorized" -ExpectedResult "Fail"
Invoke-AntiforgeryPostTest -BaseUrl $directBaseUrl -Handler "TestDirectNoCert" -ExpectedResult "Fail"
Invoke-AntiforgeryPostTest -BaseUrl $directBaseUrl -Handler "TestDirectWindowsStore" -ExpectedResult "Pass"

Write-Host ""
Write-Host "=== Dual-Site IIS Setup, Deployment, and Live Verification Complete ==="
Write-Host "Site 1 (VaultAgent) : $agentBaseUrl/ (Site=$agentSiteName, Pool=$agentAppPoolName)"
Write-Host "Site 2 (DirectMtls) : $directBaseUrl/ (Site=$directSiteName, Pool=$directAppPoolName, Thumbprint=$pfxThumbprint)"
