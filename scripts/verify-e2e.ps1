# Mode 3 (Direct mTLS + PKCS#12 .pfx File): E2E verification suite (Windows PowerShell 5.1 compatible).
# Check 1: Solution build (-warnaserror) & unit/integration tests (isolated from host Vault__/AppSettings__ env vars)
# Check 2: CA-pinned Vault health check via curl.exe + required certificate files on disk
# Check 3: Live Mode 3 app on temporary port (GET /, GET /api/status, antiforgery POST Authorized/Unauthorized/NoCert)
# Check 4: Fail-safe modes (4A LocalDev, 4B UnrecognizedMode)
[CmdletBinding()]
param(
    [string]$CaCertPath = "",

    [string]$ClientPfxPath = "",

    [string]$ClientPfxPassword = "changeit",

    [string]$UnauthorizedPfxPath = "",

    [string]$UnauthorizedPfxPassword = "changeit",

    [string]$VaultAddress = "https://localhost:8200",

    [ValidateRange(1, 65535)]
    [int]$LivePort = 5087,

    [switch]$ClearAppEnv = $true
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$repoRoot = Split-Path -Parent $PSScriptRoot
$solutionPath = Join-Path $repoRoot "Webfront.Net10.slnx"
$projectPath = Join-Path $repoRoot "src\Webfront.Net10\Webfront.Net10.csproj"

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

function Protect-LogText {
    param([string]$Text)

    if ([string]::IsNullOrEmpty($Text)) {
        return $Text
    }

    $sanitized = [regex]::Replace($Text, 'hvs\.[A-Za-z0-9_-]+', '[REDACTED_VAULT_TOKEN]')
    $sanitized = [regex]::Replace($sanitized, 'hvb\.[A-Za-z0-9_-]+', '[REDACTED_VAULT_BATCH_TOKEN]')
    return $sanitized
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

function Stop-ProcessTree {
    param([System.Diagnostics.Process]$Process)

    if ($null -eq $Process) {
        return
    }

    try {
        if (-not $Process.HasExited) {
            $procId = $Process.Id
            $prevEap = $ErrorActionPreference
            $ErrorActionPreference = "Continue"
            try {
                & taskkill.exe /PID $procId /T /F 2>&1 | Out-Null
            }
            finally {
                $ErrorActionPreference = $prevEap
            }
            [void]$Process.WaitForExit(5000)
        }
    }
    catch {
        # Best-effort cleanup
    }
    finally {
        $Process.Dispose()
    }
}

function Get-ListeningCount {
    param([Parameter(Mandatory = $true)][int]$Port)

    $listeners = @(Get-NetTCPConnection -LocalPort $Port -State Listen -ErrorAction SilentlyContinue)
    return $listeners.Count
}

function Wait-PortClosed {
    param(
        [Parameter(Mandatory = $true)][int]$Port,
        [int]$TimeoutSeconds = 10
    )

    $deadline = [DateTime]::UtcNow.AddSeconds($TimeoutSeconds)
    while ([DateTime]::UtcNow -lt $deadline) {
        if ((Get-ListeningCount -Port $Port) -eq 0) {
            return 0
        }
        Start-Sleep -Milliseconds 250
    }
    return (Get-ListeningCount -Port $Port)
}

function Invoke-DotnetWithEnvIsolation {
    param(
        [Parameter(Mandatory = $true)]
        [string[]]$Arguments,

        [switch]$IsolateAppEnv
    )

    $savedVars = @{}
    if ($IsolateAppEnv) {
        $hostEnvKeys = @([Environment]::GetEnvironmentVariables("Process").Keys | Where-Object { $_ -match '^(Vault__|AppSettings__)' })
        foreach ($key in $hostEnvKeys) {
            $savedVars[$key] = [Environment]::GetEnvironmentVariable($key, "Process")
            [Environment]::SetEnvironmentVariable($key, $null, "Process")
        }
    }

    $prevEap = $ErrorActionPreference
    $ErrorActionPreference = "Continue"
    try {
        $output = & dotnet @Arguments 2>&1
        $exitCode = $LASTEXITCODE
    }
    finally {
        $ErrorActionPreference = $prevEap
        if ($IsolateAppEnv) {
            foreach ($entry in $savedVars.GetEnumerator()) {
                [Environment]::SetEnvironmentVariable($entry.Key, $entry.Value, "Process")
            }
        }
    }

    $text = (@($output) | ForEach-Object { $_.ToString() }) -join [Environment]::NewLine
    return [pscustomobject]@{
        ExitCode = $exitCode
        Output   = (Protect-LogText -Text $text).Trim()
    }
}

function Invoke-WithTempWebfrontApp {
    param(
        [Parameter(Mandatory = $true)]
        [hashtable]$EnvironmentVariables,

        [Parameter(Mandatory = $true)]
        [int]$Port,

        [Parameter(Mandatory = $true)]
        [scriptblock]$TestBlock,

        [int]$StartupTimeoutSeconds = 30
    )

    $existingListeners = Get-ListeningCount -Port $Port
    Assert-Condition ($existingListeners -eq 0) "Port $Port already has $existingListeners active listener(s) before test start."

    $baseUrl = "http://127.0.0.1:$Port"
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = "dotnet"
    $psi.Arguments = "run --project `"$projectPath`" --no-build --no-launch-profile --urls `"$baseUrl`""
    $psi.WorkingDirectory = $repoRoot
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.CreateNoWindow = $true

    $existingKeys = @($psi.EnvironmentVariables.Keys)
    foreach ($key in $existingKeys) {
        if ($key -match '^(ASPNETCORE_|Vault__|AppSettings__)') {
            $psi.EnvironmentVariables.Remove($key)
        }
    }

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
                $stdout = if ($stdoutTask.Wait(2000)) { Protect-LogText -Text $stdoutTask.Result } else { "" }
                $stderr = if ($stderrTask.Wait(2000)) { Protect-LogText -Text $stderrTask.Result } else { "" }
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
                Start-Sleep -Milliseconds 300
            }
        }

        if (-not $isReady) {
            throw "Timed out after ${StartupTimeoutSeconds}s waiting for Webfront at '$baseUrl/api/status'."
        }

        & $TestBlock $baseUrl
    }
    finally {
        Stop-ProcessTree -Process $process
        $remaining = Wait-PortClosed -Port $Port -TimeoutSeconds 10
        Assert-Condition ($remaining -eq 0) "Port $Port still has $remaining leftover listener(s) after stopping temporary app."
    }
}

function Get-StatusSnapshot {
    param([Parameter(Mandatory = $true)][string]$BaseUrl)

    $resp = Invoke-WebRequest -Uri "$BaseUrl/api/status" -UseBasicParsing -TimeoutSec 10
    Assert-Condition ($resp.StatusCode -eq 200) "GET /api/status expected HTTP 200, got $($resp.StatusCode)"
    return ($resp.Content | ConvertFrom-Json)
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
        $notes = Protect-LogText -Text $_.Exception.Message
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

# ==============================================================================
# Check 1: Build & Unit/Integration Tests
# ==============================================================================
Invoke-Check -Name "Check 1: Build (-warnaserror) & Unit/Integration Tests" -Action {
    $buildRes = Invoke-DotnetWithEnvIsolation -Arguments @("build", $solutionPath, "-warnaserror")
    Write-Host $buildRes.Output
    Assert-Condition ($buildRes.ExitCode -eq 0) "dotnet build failed with exit code $($buildRes.ExitCode)."
    Assert-Condition ($buildRes.Output -match '0 Warning\(s\)' -and $buildRes.Output -match '0 Error\(s\)') "Expected 0 Warning(s) and 0 Error(s) from build."

    $testRes = Invoke-DotnetWithEnvIsolation -Arguments @("test", $solutionPath, "--no-build", "--verbosity", "minimal") -IsolateAppEnv:$ClearAppEnv.IsPresent
    Write-Host $testRes.Output
    Assert-Condition ($testRes.ExitCode -eq 0) "dotnet test failed with exit code $($testRes.ExitCode)."

    $summaryMatch = [regex]::Match($testRes.Output, 'Passed!\s+-\s+Failed:\s*(\d+),\s*Passed:\s*(\d+),\s*Skipped:\s*(\d+),\s*Total:\s*(\d+)')
    if ($summaryMatch.Success) {
        $failed = [int]$summaryMatch.Groups[1].Value
        $passed = [int]$summaryMatch.Groups[2].Value
        $total = [int]$summaryMatch.Groups[4].Value
        Assert-Condition ($failed -eq 0) "Expected 0 failed tests, got $failed."
        return "Build 0W/0E; Tests Passed=$passed, Failed=$failed, Total=$total (ClearAppEnv=$($ClearAppEnv.IsPresent))"
    }

    return "Build 0W/0E; dotnet test exit code 0 (ClearAppEnv=$($ClearAppEnv.IsPresent))"
}

# ==============================================================================
# Check 2: Vault Health & Certificate Files
# ==============================================================================
Invoke-Check -Name "Check 2: Vault Health (CA-pinned curl.exe) & Cert Files" -Action {
    foreach ($file in @($resolvedCaCertPath, $resolvedClientPfxPath, $resolvedUnauthorizedPfxPath)) {
        Assert-Condition (Test-Path -LiteralPath $file -PathType Leaf) "Required certificate file missing: '$file'"
    }
    Write-Host "Verified cert files exist: root-ca.crt, webfront-net10.pfx, unauthorized-service.pfx"

    $curlCmd = Get-Command -Name "curl.exe" -ErrorAction Stop
    $healthUrl = ($VaultAddress.TrimEnd('/')) + "/v1/sys/health"

    $prevEap = $ErrorActionPreference
    $ErrorActionPreference = "Continue"
    try {
        $httpCodeOut = & $curlCmd.Source --silent --show-error --ssl-no-revoke --cacert $resolvedCaCertPath -o NUL -w "%{http_code}" $healthUrl 2>&1
        $curlExit = $LASTEXITCODE
    }
    finally {
        $ErrorActionPreference = $prevEap
    }

    $httpCode = (@($httpCodeOut) | ForEach-Object { $_.ToString() }) -join ""
    $httpCode = $httpCode.Trim()
    Assert-Condition ($curlExit -eq 0) "curl.exe failed with exit code $curlExit checking '$healthUrl': $httpCode"
    Assert-Condition ($httpCode -eq "200") "Expected Vault /v1/sys/health HTTP 200, got HTTP '$httpCode'."

    return "All 3 PKI files present; $healthUrl -> HTTP 200 (CA-pinned curl.exe)"
}

# ==============================================================================
# Check 3: Live Mode 3 App on Temporary Port
# ==============================================================================
Invoke-Check -Name "Check 3: Live Mode 3 App (:$LivePort) GET + Antiforgery POST" -Action {
    $state = @{ Note = "" }
    Invoke-WithTempWebfrontApp -Port $LivePort -EnvironmentVariables @{
        "ASPNETCORE_ENVIRONMENT"         = "Production"
        "Vault__Mode"                    = "DirectMtls"
        "Vault__Address"                 = $VaultAddress
        "Vault__CaCertPath"              = $resolvedCaCertPath
        "Vault__ClientPfxPath"           = $resolvedClientPfxPath
        "Vault__ClientPfxPassword"       = $ClientPfxPassword
        "Vault__UnauthorizedPfxPath"     = $resolvedUnauthorizedPfxPath
        "Vault__UnauthorizedPfxPassword" = $UnauthorizedPfxPassword
    } -TestBlock {
        param($baseUrl)

        $s = Get-StatusSnapshot -BaseUrl $baseUrl
        Assert-Condition ($s.mode -eq "DirectMtls") "Expected mode='DirectMtls', got '$($s.mode)'"
        Assert-Condition ($s.certSource -eq "Pkcs12File") "Expected certSource='Pkcs12File', got '$($s.certSource)'"
        Assert-Condition ($s.authStatus -eq "Pass") "Expected authStatus='Pass', got '$($s.authStatus)'"
        Assert-Condition (-not [string]::IsNullOrWhiteSpace($s.effectiveSecretMessage)) "Expected non-empty effectiveSecretMessage."
        Assert-Condition ($s.directVaultApiCalled -eq $true) "Expected directVaultApiCalled=true, got '$($s.directVaultApiCalled)'"

        Write-Host ("GET /api/status -> mode={0}, certSource={1}, authStatus={2}, directVaultApiCalled={3}, secretPresent=True (redacted), traceSteps={4}" -f `
            $s.mode, $s.certSource, $s.authStatus, $s.directVaultApiCalled, @($s.startupTraceSteps).Count)

        $webSession = $null
        $homeResp = Invoke-WebRequest -Uri "$baseUrl/" -UseBasicParsing -SessionVariable webSession -TimeoutSec 10
        Assert-Condition ($homeResp.StatusCode -eq 200) "GET / expected HTTP 200, got $($homeResp.StatusCode)"
        Assert-Condition ($homeResp.Content -match 'Direct mTLS \(PKCS#12 \.pfx\)') "GET / HTML missing Mode 3 copy 'Direct mTLS (PKCS#12 .pfx)'."

        $forbiddenLegacyPatterns = @(
            'Vault Agent',
            'InspectAgentFile',
            'TestDirectWindowsStore',
            'Windows Store',
            'Kubernetes'
        )
        foreach ($legacy in $forbiddenLegacyPatterns) {
            Assert-Condition ($homeResp.Content -notmatch [regex]::Escape($legacy)) "GET / HTML unexpectedly contains legacy UI string '$legacy'."
        }
        Write-Host "GET / -> HTTP 200, Mode 3 copy verified, 0 legacy UI strings found"

        $token = Get-AntiForgeryToken -Html $homeResp.Content

        # 3.1 Authorized .pfx
        $postAuth = Invoke-WebRequest `
            -Uri "$baseUrl/?handler=TestDirectAuthorized" `
            -Method Post `
            -WebSession $webSession `
            -UseBasicParsing `
            -Body @{ "__RequestVerificationToken" = $token } `
            -TimeoutSec 20
        Assert-Condition ($postAuth.StatusCode -eq 200) "POST TestDirectAuthorized expected HTTP 200, got $($postAuth.StatusCode)"
        Assert-Condition ($postAuth.Content -match 'live-result-panel--pass' -and $postAuth.Content -match '\bPASS\b') "POST TestDirectAuthorized did not report PASS."
        Assert-Condition ($postAuth.Content -match 'secret-box--populated') "POST TestDirectAuthorized did not populate secret value."
        Assert-Condition ($postAuth.Content.Contains($s.effectiveSecretMessage)) "POST TestDirectAuthorized effective value did not match retrieved secret."
        Write-Host "POST /?handler=TestDirectAuthorized -> HTTP 200, PASS, secret retrieved (value redacted)"

        # 3.2 Unauthorized .pfx
        $postUnauth = Invoke-WebRequest `
            -Uri "$baseUrl/?handler=TestDirectUnauthorized" `
            -Method Post `
            -WebSession $webSession `
            -UseBasicParsing `
            -Body @{ "__RequestVerificationToken" = $token } `
            -TimeoutSec 20
        Assert-Condition ($postUnauth.StatusCode -eq 200) "POST TestDirectUnauthorized expected HTTP 200, got $($postUnauth.StatusCode)"
        Assert-Condition ($postUnauth.Content -match 'live-result-panel--fail' -and $postUnauth.Content -match '\bFAIL\b') "POST TestDirectUnauthorized did not report FAIL."
        Assert-Condition ($postUnauth.Content.Contains("Fallback to appsettings.json")) "POST TestDirectUnauthorized missing empty-string fallback indicator."
        Write-Host "POST /?handler=TestDirectUnauthorized -> HTTP 200, FAIL, fallback to empty string ''"

        # 3.3 No Client Cert
        $postNoCert = Invoke-WebRequest `
            -Uri "$baseUrl/?handler=TestDirectNoCert" `
            -Method Post `
            -WebSession $webSession `
            -UseBasicParsing `
            -Body @{ "__RequestVerificationToken" = $token } `
            -TimeoutSec 20
        Assert-Condition ($postNoCert.StatusCode -eq 200) "POST TestDirectNoCert expected HTTP 200, got $($postNoCert.StatusCode)"
        Assert-Condition ($postNoCert.Content -match 'live-result-panel--fail' -and $postNoCert.Content -match '\bFAIL\b') "POST TestDirectNoCert did not report FAIL."
        Assert-Condition ($postNoCert.Content.Contains("Fallback to appsettings.json")) "POST TestDirectNoCert missing empty-string fallback indicator."
        Write-Host "POST /?handler=TestDirectNoCert -> HTTP 200, FAIL, fallback to empty string ''"

        $state.Note = "mode=DirectMtls, certSource=Pkcs12File, authStatus=Pass, POST Auth=PASS/Unauth=FAIL/NoCert=FAIL, 0 listeners after stop"
    }
    return $state.Note
}

# ==============================================================================
# Check 4: LocalDev & UnrecognizedMode Fail-Safe
# ==============================================================================
Invoke-Check -Name "Check 4: LocalDev (4A) & UnrecognizedMode (4B) Fail-Safe" -Action {
    # 4A LocalDev
    Invoke-WithTempWebfrontApp -Port $LivePort -EnvironmentVariables @{
        "ASPNETCORE_ENVIRONMENT" = "Development"
        "Vault__Mode"            = "Local"
    } -TestBlock {
        param($baseUrl)

        $s4a = Get-StatusSnapshot -BaseUrl $baseUrl
        Assert-Condition ($s4a.authStatus -eq "LocalDev") "4A expected authStatus='LocalDev', got '$($s4a.authStatus)'"
        Assert-Condition ($s4a.mode -eq "Local") "4A expected mode='Local', got '$($s4a.mode)'"
        Assert-Condition ($s4a.certSource -eq "None") "4A expected certSource='None', got '$($s4a.certSource)'"
        Assert-Condition ($s4a.directVaultApiCalled -eq $false) "4A expected directVaultApiCalled=false, got '$($s4a.directVaultApiCalled)'"
        Write-Host ("4A LocalDev -> mode={0}, certSource={1}, authStatus={2}, directVaultApiCalled={3}" -f `
            $s4a.mode, $s4a.certSource, $s4a.authStatus, $s4a.directVaultApiCalled)
    }

    # 4B UnrecognizedMode
    Invoke-WithTempWebfrontApp -Port $LivePort -EnvironmentVariables @{
        "ASPNETCORE_ENVIRONMENT" = "Production"
        "Vault__Mode"            = "InvalidMode99"
    } -TestBlock {
        param($baseUrl)

        $s4b = Get-StatusSnapshot -BaseUrl $baseUrl
        Assert-Condition ($s4b.authStatus -eq "Fail") "4B expected authStatus='Fail', got '$($s4b.authStatus)'"
        Assert-Condition ($s4b.effectiveSecretMessage -eq "") "4B expected effectiveSecretMessage='', got non-empty string."
        Assert-Condition ($s4b.certSource -eq "Unknown") "4B expected certSource='Unknown', got '$($s4b.certSource)'"
        Assert-Condition ($s4b.directVaultApiCalled -eq $false) "4B expected directVaultApiCalled=false, got '$($s4b.directVaultApiCalled)'"
        Write-Host ("4B UnrecognizedMode -> mode={0}, certSource={1}, authStatus={2}, effectiveSecretMessage='', directVaultApiCalled={3}" -f `
            $s4b.mode, $s4b.certSource, $s4b.authStatus, $s4b.directVaultApiCalled)
    }

    return "4A LocalDev & 4B UnrecognizedMode passed; 0 listeners remaining on :$LivePort"
}

Write-Host ""
Write-Host "========================================================================"
Write-Host "MODE 3 E2E VERIFICATION SUMMARY"
Write-Host "========================================================================"
$checkResults | Format-Table -Property Check, Status, DurationMs, Notes -AutoSize | Out-String | Write-Host

$finalListeners = Get-ListeningCount -Port $LivePort
Write-Host "Final listener check on :$LivePort -> $finalListeners active listener(s)"

$failedCount = @($checkResults | Where-Object { $_.Status -ne "PASS" }).Count
if ($failedCount -gt 0 -or $checkResults.Count -ne 4 -or $finalListeners -ne 0) {
    Write-Host "E2E verification FAILED ($failedCount failed, $($checkResults.Count)/4 executed, leftoverListeners=$finalListeners)."
    exit 1
}

Write-Host "E2E verification PASSED (4/4 checks, 0 leftover listeners on :$LivePort)."
exit 0
