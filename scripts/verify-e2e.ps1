<#
.SYNOPSIS
    End-to-end verification suite for Webfront.Net10 Mode 2 (Direct mTLS + Windows Certificate Store).

.DESCRIPTION
    Executes 4 focused verification checks:
      1. Build & Test: `dotnet build Webfront.Net10.slnx -warnaserror` & `dotnet test Webfront.Net10.slnx --no-build`
         with `-ClearAppEnv` stripping ASPNETCORE_*, DOTNET_ENVIRONMENT, and Vault__* env vars.
      2. Vault Server Health & Windows Cert Store readiness (CA-pinned / docker exec + Cert:\LocalMachine\My).
      3. Live Mode 2 Windows Store app verification against -LiveUrl (or an isolated temporary Kestrel process):
         GET /api/status, GET /, antiforgery POST TestDirectAuthorized & TestDirectNoCert (secrets redacted).
      4. Local dev mode & fail-safe verification (missing certificate + unrecognized Vault:Mode).
#>
[CmdletBinding()]
param(
    [string]$LiveUrl = "",

    [string]$CaCertPath = "",

    [ValidateSet("LocalMachine", "CurrentUser")]
    [string]$CertStoreLocation = "LocalMachine",

    [string]$CertStoreName = "My",

    [string]$CertSubjectName = "webfront-net10.iis.local",

    [string]$CertThumbprint = "",

    [string]$VaultAddress = "https://localhost:8200",

    [string]$VaultContainer = "webfront-vault"
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$repoRoot = Split-Path -Parent $PSScriptRoot
$solutionPath = Join-Path $repoRoot "Webfront.Net10.slnx"
$contentRootPath = Join-Path $repoRoot "src\Webfront.Net10"
$appDllPath = Join-Path $contentRootPath "bin\Debug\net10.0\Webfront.Net10.dll"

$resolvedCaCertPath = if ([string]::IsNullOrWhiteSpace($CaCertPath)) {
    [System.IO.Path]::GetFullPath((Join-Path $repoRoot "certs\root-ca.crt"))
}
else {
    [System.IO.Path]::GetFullPath($CaCertPath)
}

function Redact-Secrets {
    param([string]$Text)

    if ([string]::IsNullOrEmpty($Text)) {
        return $Text
    }

    $redacted = [regex]::Replace($Text, 'hvs\.[A-Za-z0-9_-]+', '[REDACTED_VAULT_TOKEN]')
    $redacted = [regex]::Replace($redacted, 'hvb\.[A-Za-z0-9_-]+', '[REDACTED_VAULT_BATCH_TOKEN]')
    return $redacted
}

function Assert-Condition {
    param(
        [Parameter(Mandatory = $true)]
        [bool]$Condition,

        [Parameter(Mandatory = $true)]
        [string]$Message
    )

    if (-not $Condition) {
        throw "Assertion failed: $Message"
    }
}

function Normalize-Thumbprint {
    param([string]$Value)

    if ([string]::IsNullOrWhiteSpace($Value)) {
        return ""
    }

    return (($Value -replace '[\s:\-\u200E\u200F]', '').ToUpperInvariant())
}

function Get-FreeTcpPort {
    $listener = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback, 0)
    try {
        $listener.Start()
        return ([System.Net.IPEndPoint]$listener.LocalEndpoint).Port
    }
    finally {
        $listener.Stop()
    }
}

function Clear-AppEnvironmentVariables {
    param(
        [Parameter(Mandatory = $true)]
        [System.Collections.Specialized.StringDictionary]$EnvDict
    )

    $keys = @($EnvDict.Keys)
    foreach ($key in $keys) {
        if ($key -match '^(ASPNETCORE_|DOTNET_ENVIRONMENT$|Vault__)') {
            $EnvDict.Remove($key)
        }
    }
}

function Invoke-ChildProcess {
    param(
        [Parameter(Mandatory = $true)]
        [string]$FileName,

        [Parameter(Mandatory = $true)]
        [string]$Arguments,

        [string]$WorkingDirectory = $repoRoot,

        [int]$TimeoutSeconds = 180,

        [switch]$ClearAppEnv
    )

    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $FileName
    $psi.Arguments = $Arguments
    $psi.WorkingDirectory = $WorkingDirectory
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.CreateNoWindow = $true

    if ($ClearAppEnv) {
        Clear-AppEnvironmentVariables -EnvDict $psi.EnvironmentVariables
    }

    $process = New-Object System.Diagnostics.Process
    $process.StartInfo = $psi

    try {
        [void]$process.Start()
        $stdoutTask = $process.StandardOutput.ReadToEndAsync()
        $stderrTask = $process.StandardError.ReadToEndAsync()

        $exited = $process.WaitForExit($TimeoutSeconds * 1000)
        if (-not $exited) {
            try {
                $process.Kill()
                [void]$process.WaitForExit(5000)
            }
            catch {
            }
            throw "Command timed out after ${TimeoutSeconds}s: $FileName $Arguments"
        }

        $process.WaitForExit()
        $stdout = if ($stdoutTask.Wait(5000)) { $stdoutTask.Result } else { "" }
        $stderr = if ($stderrTask.Wait(5000)) { $stderrTask.Result } else { "" }

        $combined = (@($stdout, $stderr) | Where-Object { -not [string]::IsNullOrWhiteSpace($_) }) -join "`n"
        return [pscustomobject]@{
            ExitCode = $process.ExitCode
            Output   = (Redact-Secrets -Text $combined).Trim()
        }
    }
    finally {
        if (-not $process.HasExited) {
            try {
                $process.Kill()
                [void]$process.WaitForExit(5000)
            }
            catch {
            }
        }
        $process.Dispose()
    }
}

function Invoke-WithWebfrontApp {
    param(
        [Parameter(Mandatory = $true)]
        [hashtable]$EnvironmentVariables,

        [Parameter(Mandatory = $true)]
        [scriptblock]$TestBlock,

        [int]$StartupTimeoutSeconds = 25
    )

    Assert-Condition (Test-Path -LiteralPath $appDllPath) "Built app DLL not found: '$appDllPath'."

    $port = Get-FreeTcpPort
    $baseUrl = "http://127.0.0.1:$port"

    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = "dotnet"
    $psi.Arguments = "exec `"$appDllPath`" --contentRoot `"$contentRootPath`" --urls `"$baseUrl`""
    $psi.WorkingDirectory = $contentRootPath
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.CreateNoWindow = $true

    Clear-AppEnvironmentVariables -EnvDict $psi.EnvironmentVariables
    foreach ($entry in $EnvironmentVariables.GetEnumerator()) {
        $psi.EnvironmentVariables[[string]$entry.Key] = [string]$entry.Value
    }

    $process = New-Object System.Diagnostics.Process
    $process.StartInfo = $psi

    try {
        [void]$process.Start()
        $stdoutTask = $process.StandardOutput.ReadToEndAsync()
        $stderrTask = $process.StandardError.ReadToEndAsync()

        $deadline = [DateTime]::UtcNow.AddSeconds($StartupTimeoutSeconds)
        $isReady = $false

        while ([DateTime]::UtcNow -lt $deadline) {
            if ($process.HasExited) {
                $stdout = if ($stdoutTask.Wait(2000)) { $stdoutTask.Result } else { "" }
                $stderr = if ($stderrTask.Wait(2000)) { $stderrTask.Result } else { "" }
                throw "Webfront exited prematurely (ExitCode=$($process.ExitCode)) before becoming ready.`nSTDOUT:`n$stdout`nSTDERR:`n$stderr"
            }

            try {
                $probe = Invoke-WebRequest -Uri "$baseUrl/api/status" -UseBasicParsing -TimeoutSec 2
                if ($probe.StatusCode -eq 200) {
                    $isReady = $true
                    break
                }
            }
            catch {
                Start-Sleep -Milliseconds 250
            }
        }

        if (-not $isReady) {
            throw "Timed out after ${StartupTimeoutSeconds}s waiting for Webfront at '$baseUrl/api/status'."
        }

        & $TestBlock $baseUrl
    }
    finally {
        if ($null -ne $process) {
            try {
                if (-not $process.HasExited) {
                    $process.Kill()
                    [void]$process.WaitForExit(5000)
                }
            }
            catch {
            }
            $process.Dispose()
        }
    }
}

function Get-StatusSnapshot {
    param([Parameter(Mandatory = $true)][string]$BaseUrl)

    $resp = Invoke-WebRequest -Uri "$BaseUrl/api/status" -UseBasicParsing -TimeoutSec 10
    Assert-Condition ($resp.StatusCode -eq 200) "GET /api/status expected HTTP 200, got $($resp.StatusCode)"
    $json = $resp.Content | ConvertFrom-Json
    return [pscustomobject]@{
        StatusCode = $resp.StatusCode
        Snapshot   = $json
    }
}

function Format-RedactedSnapshotSummary {
    param([Parameter(Mandatory = $true)][object]$Snapshot)

    $secretLen = if ($null -eq $Snapshot.effectiveSecretMessage) { 0 } else { ([string]$Snapshot.effectiveSecretMessage).Length }
    $hasAgentFileInfo = ($null -ne $Snapshot.PSObject.Properties["agentFileInfo"])
    return "env=$($Snapshot.environmentName), mode=$($Snapshot.mode), certSource=$($Snapshot.certSource), authStatus=$($Snapshot.authStatus), directVaultApiCalled=$($Snapshot.directVaultApiCalled), secretLen=$secretLen, hasAgentFileInfo=$hasAgentFileInfo, traceSteps=$(@($Snapshot.startupTraceSteps).Count)"
}

function Get-AntiForgeryToken {
    param([Parameter(Mandatory = $true)][string]$Html)

    $match = [regex]::Match(
        $Html,
        '<input\b(?=[^>]*\bname=["'']__RequestVerificationToken["''])(?=[^>]*\bvalue=["'']([^"'']+)["''])[^>]*>',
        [System.Text.RegularExpressions.RegexOptions]::IgnoreCase
    )

    Assert-Condition $match.Success "Could not locate __RequestVerificationToken hidden input in HTML."
    return $match.Groups[1].Value
}

function Invoke-CaPinnedVaultHealthCheck {
    param(
        [Parameter(Mandatory = $true)]
        [string]$BaseAddress,

        [Parameter(Mandatory = $true)]
        [string]$CaPath
    )

    Assert-Condition (Test-Path -LiteralPath $CaPath) "Root CA certificate not found at '$CaPath'."
    $curlCmd = Get-Command -Name "curl.exe" -ErrorAction SilentlyContinue
    Assert-Condition ($null -ne $curlCmd) "curl.exe is not available for host-side CA-pinned health check."

    $healthUrl = "$($BaseAddress.TrimEnd('/'))/v1/sys/health"
    $res = Invoke-ChildProcess `
        -FileName $curlCmd.Source `
        -Arguments "--silent --show-error --ssl-no-revoke --max-time 10 --cacert `"$CaPath`" --output NUL --write-out `"%{http_code}`" `"$healthUrl`"" `
        -TimeoutSeconds 15

    if ($res.ExitCode -ne 0) {
        throw "curl.exe CA-pinned health check failed (ExitCode=$($res.ExitCode)): $($res.Output)"
    }

    $statusCode = 0
    Assert-Condition ([int]::TryParse($res.Output.Trim(), [ref]$statusCode)) "Unexpected HTTP code output from curl.exe: '$($res.Output)'"
    return [pscustomobject]@{
        StatusCode = $statusCode
    }
}

$checkResults = New-Object System.Collections.Generic.List[object]

function Invoke-Check {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Name,

        [Parameter(Mandatory = $true)]
        [scriptblock]$Action
    )

    Write-Host ""
    Write-Host "========================================================================"
    Write-Host "Running $Name"
    Write-Host "========================================================================"

    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $status = "FAIL"
    $notes = ""

    try {
        $actionResult = & $Action
        if ($actionResult -is [array]) {
            $notes = ($actionResult | ForEach-Object { "$_" }) -join "; "
        }
        else {
            $notes = "$actionResult"
        }
        if ([string]::IsNullOrWhiteSpace($notes)) {
            $notes = "Passed"
        }
        $status = "PASS"
        Write-Host "[PASS] $Name ($($sw.ElapsedMilliseconds) ms) - $notes"
    }
    catch {
        $notes = Redact-Secrets -Text $_.Exception.Message
        Write-Host "[FAIL] $Name ($($sw.ElapsedMilliseconds) ms) - $notes"
    }
    finally {
        $sw.Stop()
    }

    $checkResults.Add([pscustomobject]@{
        Check      = $Name
        Status     = $status
        DurationMs = $sw.ElapsedMilliseconds
        Notes      = $notes
    })
}

function Invoke-LiveMode2Verification {
    param(
        [Parameter(Mandatory = $true)]
        [string]$BaseUrl
    )

    $api = Get-StatusSnapshot -BaseUrl $BaseUrl
    $s = $api.Snapshot
    Write-Host "Captured /api/status (redacted): $(Format-RedactedSnapshotSummary -Snapshot $s)"

    Assert-Condition ($s.mode -eq "DirectMtls") "Expected mode='DirectMtls', got '$($s.mode)'"
    Assert-Condition ($s.certSource -eq "WindowsStore") "Expected certSource='WindowsStore', got '$($s.certSource)'"
    Assert-Condition ($s.baselineSecretMessage -eq "") "Expected baselineSecretMessage='', got non-empty"
    Assert-Condition ($null -eq $s.PSObject.Properties["agentFileInfo"]) "Unexpected 'agentFileInfo' property in Mode 2 /api/status"

    $webSession = $null
    $homeResp = Invoke-WebRequest -Uri "$BaseUrl/" -UseBasicParsing -SessionVariable webSession -TimeoutSec 10
    Assert-Condition ($homeResp.StatusCode -eq 200) "GET / expected HTTP 200, got $($homeResp.StatusCode)"
    $token = Get-AntiForgeryToken -Html $homeResp.Content

    # Always verify NoCert fails cleanly to fallback ""
    $postNoCert = Invoke-WebRequest `
        -Uri "$BaseUrl/?handler=TestDirectNoCert" `
        -Method Post `
        -WebSession $webSession `
        -UseBasicParsing `
        -Body @{ "__RequestVerificationToken" = $token } `
        -TimeoutSec 15
    Assert-Condition ($postNoCert.StatusCode -eq 200) "POST TestDirectNoCert expected HTTP 200, got $($postNoCert.StatusCode)"
    Assert-Condition ($postNoCert.Content -match 'live-result-panel--fail') "POST TestDirectNoCert missing failure panel CSS"
    Assert-Condition ($postNoCert.Content.Contains("Fallback to appsettings.json")) "POST TestDirectNoCert missing 'Fallback to appsettings.json'"
    Write-Host "[OK] POST TestDirectNoCert -> HTTP 200, FAIL (fallback to empty baseline verified)"

    $postAuth = Invoke-WebRequest `
        -Uri "$BaseUrl/?handler=TestDirectAuthorized" `
        -Method Post `
        -WebSession $webSession `
        -UseBasicParsing `
        -Body @{ "__RequestVerificationToken" = $token } `
        -TimeoutSec 15
    Assert-Condition ($postAuth.StatusCode -eq 200) "POST TestDirectAuthorized expected HTTP 200, got $($postAuth.StatusCode)"

    $secretLen = if ($null -eq $s.effectiveSecretMessage) { 0 } else { ([string]$s.effectiveSecretMessage).Length }
    if ($s.authStatus -eq "Pass") {
        Assert-Condition ($s.directVaultApiCalled -eq $true) "Expected directVaultApiCalled=true, got '$($s.directVaultApiCalled)'"
        Assert-Condition ($secretLen -gt 0) "Expected non-empty effectiveSecretMessage (secretLen>0)"
        Assert-Condition ($postAuth.Content -match 'live-result-panel--pass') "POST TestDirectAuthorized missing pass panel CSS"
        Write-Host "[OK] POST TestDirectAuthorized -> HTTP 200, PASS"
        return "mode=DirectMtls, certSource=WindowsStore, authStatus=Pass, directVaultApiCalled=True, secretLen=$secretLen, POST Authorized=PASS, POST NoCert=FAIL"
    }

    # Fail-safe verification when auth did not succeed (e.g., non-elevated user lacks LocalMachine\My private key Read ACL)
    $traceDetails = (@($s.startupTraceSteps | ForEach-Object { "$($_.stepName): $($_.status) - $($_.detail)" }) -join " | ")
    Write-Host "Startup trace details: $traceDetails"
    Assert-Condition ($secretLen -eq 0) "Fail-safe violated: expected empty effectiveSecretMessage when authStatus=$($s.authStatus), got secretLen=$secretLen"

    $isPrivateKeyAclIssue = ($traceDetails -match '(?i)(private key|keyset does not exist|access is denied|unauthorized|invalid provider type|cryptographicexception|credentials supplied to the package were not recognized|no valid certificate)')
    if ($isPrivateKeyAclIssue) {
        throw "Private Key ACL required: app safely fell back to empty secret ('') and POST TestDirectNoCert=FAIL passed, but Windows Store authStatus=$($s.authStatus). Grant Read ACL on Cert:\$CertStoreLocation\$CertStoreName private key (or run elevated / target live IIS :8086). Trace: $traceDetails"
    }

    throw "Live Mode 2 authStatus=$($s.authStatus) (fail-safe empty verified, POST TestDirectNoCert=FAIL verified). Trace: $traceDetails"
}

# ==============================================================================
# Check 1: Build & Test (-warnaserror, isolated env vars via -ClearAppEnv)
# ==============================================================================
Invoke-Check -Name "Check 1: Build & Test (-warnaserror, ClearAppEnv)" -Action {
    $buildRes = Invoke-ChildProcess `
        -FileName "dotnet" `
        -Arguments "build `"$solutionPath`" -warnaserror" `
        -TimeoutSeconds 180 `
        -ClearAppEnv
    Write-Host $buildRes.Output
    Assert-Condition ($buildRes.ExitCode -eq 0) "dotnet build failed with exit code $($buildRes.ExitCode)"
    Assert-Condition ($buildRes.Output -match '0 Warning\(s\)') "Expected '0 Warning(s)' in dotnet build output."
    Assert-Condition ($buildRes.Output -match '0 Error\(s\)') "Expected '0 Error(s)' in dotnet build output."

    $testRes = Invoke-ChildProcess `
        -FileName "dotnet" `
        -Arguments "test `"$solutionPath`" --no-build --verbosity minimal" `
        -TimeoutSeconds 180 `
        -ClearAppEnv
    Write-Host $testRes.Output
    Assert-Condition ($testRes.ExitCode -eq 0) "dotnet test failed with exit code $($testRes.ExitCode)"

    $passedMatch = [regex]::Match($testRes.Output, 'Passed:\s+(\d+)')
    $failedMatch = [regex]::Match($testRes.Output, 'Failed:\s+(\d+)')
    $totalMatch = [regex]::Match($testRes.Output, 'Total:\s+(\d+)')
    Assert-Condition ($passedMatch.Success -and $failedMatch.Success -and $totalMatch.Success) "Could not parse dotnet test summary counts."

    $passed = [int]$passedMatch.Groups[1].Value
    $failed = [int]$failedMatch.Groups[1].Value
    $total = [int]$totalMatch.Groups[1].Value
    Assert-Condition ($failed -eq 0) "Expected 0 failed tests, got $failed."
    Assert-Condition ($passed -eq $total -and $total -ge 41) "Expected all >=41 tests passing, got $passed/$total."

    return "Build 0W/0E; Tests $passed/$total Passed (ClearAppEnv)"
}

# ==============================================================================
# Check 2: Vault Server Health & Windows Cert Store Readiness
# ==============================================================================
Invoke-Check -Name "Check 2: Vault Health & Windows Cert Store" -Action {
    $vaultOkDetail = ""
    try {
        $health = Invoke-CaPinnedVaultHealthCheck -BaseAddress $VaultAddress -CaPath $resolvedCaCertPath
        Write-Host "CA-pinned GET $VaultAddress/v1/sys/health -> HTTP $($health.StatusCode)"
        Assert-Condition ($health.StatusCode -eq 200) "Vault health returned HTTP $($health.StatusCode) (expected 200 unsealed)."
        $vaultOkDetail = "Vault HTTP 200 (CA-pinned)"
    }
    catch {
        Write-Host "CA-pinned host check failed ($($_.Exception.Message)); checking via docker exec $VaultContainer..."
        $dockerStatus = Invoke-ChildProcess `
            -FileName "docker" `
            -Arguments "exec -e VAULT_ADDR=https://127.0.0.1:8200 -e VAULT_CACERT=/vault/certs/root-ca.crt $VaultContainer vault status -format=json" `
            -TimeoutSeconds 30
        Assert-Condition ($dockerStatus.ExitCode -eq 0) "Vault container check failed (ExitCode=$($dockerStatus.ExitCode)): $($dockerStatus.Output)"
        $vs = $dockerStatus.Output | ConvertFrom-Json
        Assert-Condition ($vs.initialized -eq $true -and $vs.sealed -eq $false) "Vault is not initialized and unsealed."
        $vaultOkDetail = "Vault v$($vs.version) unsealed (docker exec)"
    }

    $storePath = "Cert:\$CertStoreLocation\$CertStoreName"
    Assert-Condition (Test-Path -LiteralPath $storePath) "Windows Cert Store path '$storePath' is not accessible."
    $normalizedThumb = Normalize-Thumbprint -Value $CertThumbprint
    $targetCn = if ($CertSubjectName -match '^CN=(.+)$') { $Matches[1].Trim() } else { $CertSubjectName.Trim() }
    $nowUtc = [DateTime]::UtcNow
    $certs = @(Get-ChildItem -Path $storePath -ErrorAction SilentlyContinue)

    $matchedCert = if (-not [string]::IsNullOrEmpty($normalizedThumb)) {
        $certs | Where-Object { $_.Thumbprint -eq $normalizedThumb -and $_.HasPrivateKey } | Select-Object -First 1
    }
    else {
        $certs |
            Where-Object {
                $_.HasPrivateKey -and
                $_.GetNameInfo([System.Security.Cryptography.X509Certificates.X509NameType]::SimpleName, $false) -eq $targetCn -and
                $_.NotBefore.ToUniversalTime() -le $nowUtc -and
                $_.NotAfter.ToUniversalTime() -ge $nowUtc
            } |
            Sort-Object -Property NotAfter -Descending |
            Select-Object -First 1
    }

    Assert-Condition ($null -ne $matchedCert) "No valid cert with HasPrivateKey=True found in $storePath (CN=$targetCn, Thumbprint=$normalizedThumb)."
    Write-Host "Store cert found: Subject='$($matchedCert.Subject)', Thumbprint=$($matchedCert.Thumbprint), HasPrivateKey=$($matchedCert.HasPrivateKey), NotAfterUtc=$($matchedCert.NotAfter.ToUniversalTime().ToString('yyyy-MM-dd HH:mm:ssZ'))"

    # Non-destructive check for private key readability by current user
    $isElevated = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    $keyAccessNote = if ($isElevated) { "Elevated=True" } else { "Elevated=False" }
    try {
        $rsa = [System.Security.Cryptography.X509Certificates.RSACertificateExtensions]::GetRSAPrivateKey($matchedCert)
        if ($null -ne $rsa) {
            $keyAccessNote += ", PrivateKeyRead=OK"
            $rsa.Dispose()
        }
        else {
            $keyAccessNote += ", PrivateKeyRead=Null"
        }
    }
    catch {
        $keyAccessNote += ", PrivateKeyRead=Denied($($_.Exception.Message.Trim()))"
        Write-Host "[INFO] Current user cannot read private key directly in PowerShell ($($_.Exception.Message.Trim()))."
    }

    return "$vaultOkDetail; Store=$CertStoreLocation\$CertStoreName Thumbprint=$($matchedCert.Thumbprint) ($keyAccessNote)"
}

# ==============================================================================
# Check 3: Live Mode 2 Windows Store App Verification
# ==============================================================================
Invoke-Check -Name "Check 3: Live Mode 2 Windows Store App" -Action {
    if (-not [string]::IsNullOrWhiteSpace($LiveUrl)) {
        Write-Host "Verifying live Mode 2 endpoint at '$LiveUrl'..."
        return (Invoke-LiveMode2Verification -BaseUrl $LiveUrl.TrimEnd('/'))
    }

    $envVars = @{
        "ASPNETCORE_ENVIRONMENT"    = "Production"
        "Vault__Mode"               = "DirectMtls"
        "Vault__Address"            = $VaultAddress
        "Vault__CaCertPath"         = $resolvedCaCertPath
        "Vault__CertStoreLocation"  = $CertStoreLocation
        "Vault__CertStoreName"      = $CertStoreName
        "Vault__CertSubjectName"    = $CertSubjectName
        "Vault__CertThumbprint"     = (Normalize-Thumbprint -Value $CertThumbprint)
    }

    $state = @{ Note = "" }
    Invoke-WithWebfrontApp -EnvironmentVariables $envVars -TestBlock {
        param($baseUrl)
        $state.Note = Invoke-LiveMode2Verification -BaseUrl $baseUrl
    }
    return $state.Note
}

# ==============================================================================
# Check 4: Local Dev & Fail-Safe Verification
# ==============================================================================
Invoke-Check -Name "Check 4: Local Dev & Fail-Safe Verification" -Action {
    # 4A: Local Dev mode
    Invoke-WithWebfrontApp -EnvironmentVariables @{
        "ASPNETCORE_ENVIRONMENT" = "Development"
        "Vault__Mode"            = "Local"
    } -TestBlock {
        param($baseUrl)
        $api = Get-StatusSnapshot -BaseUrl $baseUrl
        $s = $api.Snapshot
        Write-Host "Case 4A (Local Dev): $(Format-RedactedSnapshotSummary -Snapshot $s)"
        Assert-Condition ($s.mode -eq "Local") "4A expected mode='Local', got '$($s.mode)'"
        Assert-Condition ($s.authStatus -eq "LocalDev") "4A expected authStatus='LocalDev', got '$($s.authStatus)'"
        Assert-Condition ($s.certSource -eq "None") "4A expected certSource='None', got '$($s.certSource)'"
        Assert-Condition ($s.directVaultApiCalled -eq $false) "4A expected directVaultApiCalled=false, got '$($s.directVaultApiCalled)'"
        Assert-Condition ($null -eq $s.PSObject.Properties["agentFileInfo"]) "4A unexpected 'agentFileInfo' property"
    }

    # 4B: Missing cert in Windows Store
    Invoke-WithWebfrontApp -EnvironmentVariables @{
        "ASPNETCORE_ENVIRONMENT"   = "Production"
        "Vault__Mode"              = "DirectMtls"
        "Vault__CaCertPath"        = $resolvedCaCertPath
        "Vault__CertStoreLocation" = $CertStoreLocation
        "Vault__CertStoreName"     = $CertStoreName
        "Vault__CertSubjectName"   = "nonexistent-mode2-check.iis.local"
        "Vault__CertThumbprint"    = ""
    } -TestBlock {
        param($baseUrl)
        $api = Get-StatusSnapshot -BaseUrl $baseUrl
        $s = $api.Snapshot
        Write-Host "Case 4B (Missing Cert): $(Format-RedactedSnapshotSummary -Snapshot $s)"
        Assert-Condition ($s.authStatus -eq "Fail") "4B expected authStatus='Fail', got '$($s.authStatus)'"
        Assert-Condition ($s.effectiveSecretMessage -eq "") "4B expected empty effectiveSecretMessage"
        Assert-Condition ($s.directVaultApiCalled -eq $false) "4B expected directVaultApiCalled=false"
        Assert-Condition ($null -eq $s.PSObject.Properties["agentFileInfo"]) "4B unexpected 'agentFileInfo' property"
    }

    # 4C: Unrecognized Vault:Mode
    Invoke-WithWebfrontApp -EnvironmentVariables @{
        "ASPNETCORE_ENVIRONMENT" = "Production"
        "Vault__Mode"            = "UnrecognizedMode"
    } -TestBlock {
        param($baseUrl)
        $api = Get-StatusSnapshot -BaseUrl $baseUrl
        $s = $api.Snapshot
        Write-Host "Case 4C (Unrecognized Mode): $(Format-RedactedSnapshotSummary -Snapshot $s)"
        Assert-Condition ($s.authStatus -eq "Fail") "4C expected authStatus='Fail', got '$($s.authStatus)'"
        Assert-Condition ($s.effectiveSecretMessage -eq "") "4C expected empty effectiveSecretMessage"
        Assert-Condition ($s.directVaultApiCalled -eq $false) "4C expected directVaultApiCalled=false"
        Assert-Condition ($null -eq $s.PSObject.Properties["agentFileInfo"]) "4C unexpected 'agentFileInfo' property"
    }

    return "4A LocalDev=OK, 4B MissingCert=Fail(''), 4C UnrecognizedMode=Fail('')"
}

Write-Host ""
Write-Host "========================================================================"
Write-Host "MODE 2 E2E VERIFICATION SUMMARY (Direct mTLS + Windows Cert Store)"
Write-Host "========================================================================"
$checkResults | Format-Table -Property Check, Status, DurationMs, Notes -AutoSize | Out-String | Write-Host

$failedCount = @($checkResults | Where-Object { $_.Status -ne "PASS" }).Count
if ($failedCount -gt 0 -or $checkResults.Count -ne 4) {
    Write-Host "Mode 2 E2E verification FAILED ($failedCount failed, $($checkResults.Count)/4 executed)."
    exit 1
}

Write-Host "Mode 2 E2E verification PASSED (4/4 checks)."
exit 0
