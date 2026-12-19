[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$repoRoot = Split-Path -Parent $PSScriptRoot
$solutionPath = Join-Path $repoRoot "Webfront.Net10.slnx"
$contentRootPath = Join-Path $repoRoot "src\Webfront.Net10"
$appDllPath = Join-Path $contentRootPath "bin\Release\net10.0\Webfront.Net10.dll"
$agentRenderedPath = Join-Path $repoRoot "vault\agent\appsettings.vault.json"
$iisPublishDir = Join-Path $repoRoot "out\e2e-iis-publish"

$expectedVaultSecret = "Secret from HashiCorp Vault 1.21.4 (mTLS Auth Passed!)"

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

function Invoke-ChildProcess {
    param(
        [Parameter(Mandatory = $true)]
        [string]$FileName,

        [Parameter(Mandatory = $true)]
        [string]$Arguments,

        [string]$WorkingDirectory = $repoRoot,

        [int]$TimeoutSeconds = 180
    )

    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $FileName
    $psi.Arguments = $Arguments
    $psi.WorkingDirectory = $WorkingDirectory
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.CreateNoWindow = $true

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

function Invoke-PowerShellScript {
    param(
        [Parameter(Mandatory = $true)]
        [string]$ScriptPath,

        [string]$ScriptArguments = "",

        [int]$TimeoutSeconds = 180
    )

    $argLine = "-NoProfile -ExecutionPolicy Bypass -File `"$ScriptPath`""
    if (-not [string]::IsNullOrWhiteSpace($ScriptArguments)) {
        $argLine = "$argLine $ScriptArguments"
    }

    return Invoke-ChildProcess -FileName "powershell.exe" -Arguments $argLine -WorkingDirectory $repoRoot -TimeoutSeconds $TimeoutSeconds
}

function Invoke-WithWebfrontApp {
    param(
        [Parameter(Mandatory = $true)]
        [hashtable]$EnvironmentVariables,

        [Parameter(Mandatory = $true)]
        [scriptblock]$TestBlock,

        [int]$StartupTimeoutSeconds = 25
    )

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

    $existingKeys = @($psi.EnvironmentVariables.Keys)
    foreach ($key in $existingKeys) {
        if ($key -match '^(ASPNETCORE_|Vault__)') {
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
        RawJson    = $resp.Content
        Snapshot   = $json
    }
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

$scenarioResults = New-Object System.Collections.Generic.List[object]

function Invoke-Scenario {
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

    $scenarioResults.Add([pscustomobject]@{
        Scenario   = $Name
        Status     = $status
        DurationMs = $sw.ElapsedMilliseconds
        Notes      = $notes
    })
}

# Build Release once before running Kestrel scenarios
Write-Host "Building solution in Release mode (-warnaserror)..."
$buildResult = Invoke-ChildProcess -FileName "dotnet" -Arguments "build `"$solutionPath`" -c Release -warnaserror" -TimeoutSeconds 180
if ($buildResult.ExitCode -ne 0) {
    throw "Release build failed (ExitCode=$($buildResult.ExitCode)):`n$($buildResult.Output)"
}
Assert-Condition (Test-Path -LiteralPath $appDllPath) "Expected built DLL not found: '$appDllPath'"
Write-Host "Release build succeeded: $appDllPath"

# Scenario 1 — Local Dev Mode
Invoke-Scenario -Name "Scenario 1: Local Dev Mode" -Action {
    $state = @{ Note = "" }
    Invoke-WithWebfrontApp -EnvironmentVariables @{
        "ASPNETCORE_ENVIRONMENT" = "Development"
        "Vault__Mode"            = "Local"
    } -TestBlock {
        param($baseUrl)

        $api = Get-StatusSnapshot -BaseUrl $baseUrl
        $s = $api.Snapshot

        Assert-Condition ($s.mode -eq "Local") "Expected mode='Local', got '$($s.mode)'"
        Assert-Condition ($s.authStatus -eq "LocalDev") "Expected authStatus='LocalDev', got '$($s.authStatus)'"
        Assert-Condition ($s.baselineSecretMessage -eq "") "Expected baselineSecretMessage='', got '$($s.baselineSecretMessage)'"
        Assert-Condition ($s.effectiveSecretMessage -like "*[Local Dev]*") "Expected effectiveSecretMessage to contain '[Local Dev]', got '$($s.effectiveSecretMessage)'"
        Assert-Condition ($s.directVaultApiCalled -eq $false) "Expected directVaultApiCalled=false, got '$($s.directVaultApiCalled)'"

        $homeResp = Invoke-WebRequest -Uri "$baseUrl/" -UseBasicParsing -TimeoutSec 10
        Assert-Condition ($homeResp.StatusCode -eq 200) "GET / expected HTTP 200, got $($homeResp.StatusCode)"
        Assert-Condition ($homeResp.Content -match '\[Local Dev\]') "GET / HTML missing '[Local Dev]'"

        Write-Host "Captured /api/status (Scenario 1): $($api.RawJson)"
        $state.Note = "mode=$($s.mode), authStatus=$($s.authStatus), directVaultApiCalled=$($s.directVaultApiCalled)"
    }
    return $state.Note
}

# Scenario 2 — Vault 1.21.4 Bootstrap & Auth/Cert
Invoke-Scenario -Name "Scenario 2: Vault 1.21.4 Bootstrap & Auth/Cert" -Action {
    $bootstrapScript = Join-Path $PSScriptRoot "bootstrap-vault.ps1"
    $res = Invoke-PowerShellScript -ScriptPath $bootstrapScript -TimeoutSeconds 180
    Write-Host $res.Output
    Assert-Condition ($res.ExitCode -eq 0) "bootstrap-vault.ps1 failed with exit code $($res.ExitCode)"
    Assert-Condition ($res.Output -match 'Authorized mTLS login PASSED \(HTTP 200') "Missing authorized mTLS HTTP 200 check in bootstrap output."
    Assert-Condition ($res.Output -match 'KV v2 read PASSED') "Missing KV v2 secret read check in bootstrap output."
    Assert-Condition ($res.Output -match 'REJECTED as expected \(HTTP 400\)') "Missing unauthorized mTLS HTTP 400 check in bootstrap output."
    return "Vault 1.21.4 healthy/unsealed; KV v2 seeded; auth/cert 200 vs 400 verified"
}

# Scenario 3 — Mode 1 (Vault Agent) PASS
Invoke-Scenario -Name "Scenario 3: Mode 1 (Vault Agent) PASS" -Action {
    $agentScript = Join-Path $PSScriptRoot "start-vault-agent.ps1"
    $res = Invoke-PowerShellScript -ScriptPath $agentScript -ScriptArguments "-CertType Authorized -RunOnce" -TimeoutSeconds 60
    Write-Host $res.Output
    Assert-Condition ($res.ExitCode -eq 0) "start-vault-agent.ps1 -CertType Authorized -RunOnce failed with exit code $($res.ExitCode)"
    Assert-Condition (Test-Path -LiteralPath $agentRenderedPath) "Expected Vault Agent rendered file not found: '$agentRenderedPath'"

    $state = @{ Note = "" }
    Invoke-WithWebfrontApp -EnvironmentVariables @{
        "ASPNETCORE_ENVIRONMENT" = "Production"
        "Vault__Mode"            = "VaultAgent"
    } -TestBlock {
        param($baseUrl)

        $api = Get-StatusSnapshot -BaseUrl $baseUrl
        $s = $api.Snapshot

        Assert-Condition ($s.mode -eq "VaultAgent") "Expected mode='VaultAgent', got '$($s.mode)'"
        Assert-Condition ($s.authStatus -eq "Pass") "Expected authStatus='Pass', got '$($s.authStatus)'"
        Assert-Condition ($s.baselineSecretMessage -eq "") "Expected baselineSecretMessage='', got '$($s.baselineSecretMessage)'"
        Assert-Condition ($s.effectiveSecretMessage -eq $expectedVaultSecret) "Expected effectiveSecretMessage='$expectedVaultSecret', got '$($s.effectiveSecretMessage)'"
        Assert-Condition ($s.directVaultApiCalled -eq $false) "Expected directVaultApiCalled=false, got '$($s.directVaultApiCalled)'"

        $homeResp = Invoke-WebRequest -Uri "$baseUrl/" -UseBasicParsing -TimeoutSec 10
        Assert-Condition ($homeResp.StatusCode -eq 200) "GET / expected HTTP 200, got $($homeResp.StatusCode)"
        Assert-Condition ($homeResp.Content.Contains($expectedVaultSecret)) "GET / HTML missing Vault secret message."

        Write-Host "Captured /api/status (Scenario 3): $($api.RawJson)"
        $state.Note = "mode=$($s.mode), authStatus=$($s.authStatus), directVaultApiCalled=$($s.directVaultApiCalled)"
    }
    return $state.Note
}

# Scenario 4 — Mode 1 (Vault Agent) FAIL / FALLBACK
Invoke-Scenario -Name "Scenario 4: Mode 1 (Vault Agent) FAIL / FALLBACK" -Action {
    if (Test-Path -LiteralPath $agentRenderedPath) {
        Remove-Item -LiteralPath $agentRenderedPath -Force
    }
    Assert-Condition (-not (Test-Path -LiteralPath $agentRenderedPath)) "Failed to remove '$agentRenderedPath' before Scenario 4."

    $state = @{ Note = "" }
    Invoke-WithWebfrontApp -EnvironmentVariables @{
        "ASPNETCORE_ENVIRONMENT" = "Production"
        "Vault__Mode"            = "VaultAgent"
    } -TestBlock {
        param($baseUrl)

        $api = Get-StatusSnapshot -BaseUrl $baseUrl
        $s = $api.Snapshot

        Assert-Condition ($s.mode -eq "VaultAgent") "Expected mode='VaultAgent', got '$($s.mode)'"
        Assert-Condition ($s.authStatus -eq "Fail") "Expected authStatus='Fail', got '$($s.authStatus)'"
        Assert-Condition ($s.baselineSecretMessage -eq "") "Expected baselineSecretMessage='', got '$($s.baselineSecretMessage)'"
        Assert-Condition ($s.effectiveSecretMessage -eq "") "Expected effectiveSecretMessage='', got '$($s.effectiveSecretMessage)'"
        Assert-Condition ($s.directVaultApiCalled -eq $false) "Expected directVaultApiCalled=false, got '$($s.directVaultApiCalled)'"

        $homeResp = Invoke-WebRequest -Uri "$baseUrl/" -UseBasicParsing -TimeoutSec 10
        Assert-Condition ($homeResp.StatusCode -eq 200) "GET / expected HTTP 200, got $($homeResp.StatusCode)"
        Assert-Condition ($homeResp.Content.Contains("Fallback to appsettings.json")) "GET / HTML missing fallback text."

        Write-Host "Captured /api/status (Scenario 4): $($api.RawJson)"
        $state.Note = "mode=$($s.mode), authStatus=$($s.authStatus), fallback=empty, directVaultApiCalled=$($s.directVaultApiCalled)"
    }
    return $state.Note
}

# Scenario 5 — Mode 2 (Direct mTLS) PASS + Live UI POST Handlers
Invoke-Scenario -Name "Scenario 5: Mode 2 (Direct mTLS) PASS + Live UI POST" -Action {
    $state = @{ Note = "" }
    Invoke-WithWebfrontApp -EnvironmentVariables @{
        "ASPNETCORE_ENVIRONMENT" = "Production"
        "Vault__Mode"            = "DirectMtls"
        "Vault__CertSource"      = "File"
    } -TestBlock {
        param($baseUrl)

        $api = Get-StatusSnapshot -BaseUrl $baseUrl
        $s = $api.Snapshot

        Assert-Condition ($s.mode -eq "DirectMtls") "Expected mode='DirectMtls', got '$($s.mode)'"
        Assert-Condition ($s.authStatus -eq "Pass") "Expected authStatus='Pass', got '$($s.authStatus)'"
        Assert-Condition ($s.baselineSecretMessage -eq "") "Expected baselineSecretMessage='', got '$($s.baselineSecretMessage)'"
        Assert-Condition ($s.effectiveSecretMessage -eq $expectedVaultSecret) "Expected effectiveSecretMessage='$expectedVaultSecret', got '$($s.effectiveSecretMessage)'"
        Assert-Condition ($s.directVaultApiCalled -eq $true) "Expected directVaultApiCalled=true, got '$($s.directVaultApiCalled)'"
        Assert-Condition (@($s.startupTraceSteps).Count -ge 4) "Expected >= 4 startupTraceSteps, got $(@($s.startupTraceSteps).Count)"

        $webSession = $null
        $homeResp = Invoke-WebRequest -Uri "$baseUrl/" -UseBasicParsing -SessionVariable webSession -TimeoutSec 10
        Assert-Condition ($homeResp.StatusCode -eq 200) "GET / expected HTTP 200, got $($homeResp.StatusCode)"

        $token = Get-AntiForgeryToken -Html $homeResp.Content

        $postAuth = Invoke-WebRequest `
            -Uri "$baseUrl/?handler=TestDirectAuthorized" `
            -Method Post `
            -WebSession $webSession `
            -UseBasicParsing `
            -Body @{ "__RequestVerificationToken" = $token } `
            -TimeoutSec 15
        Assert-Condition ($postAuth.StatusCode -eq 200) "POST TestDirectAuthorized expected HTTP 200, got $($postAuth.StatusCode)"
        Assert-Condition ($postAuth.Content -match '\bPASS\b') "POST TestDirectAuthorized HTML missing 'PASS'"
        Assert-Condition ($postAuth.Content.Contains($expectedVaultSecret)) "POST TestDirectAuthorized HTML missing Vault secret message."

        $postUnauth = Invoke-WebRequest `
            -Uri "$baseUrl/?handler=TestDirectUnauthorized" `
            -Method Post `
            -WebSession $webSession `
            -UseBasicParsing `
            -Body @{ "__RequestVerificationToken" = $token } `
            -TimeoutSec 15
        Assert-Condition ($postUnauth.StatusCode -eq 200) "POST TestDirectUnauthorized expected HTTP 200, got $($postUnauth.StatusCode)"
        Assert-Condition ($postUnauth.Content -match '\bFAIL\b') "POST TestDirectUnauthorized HTML missing 'FAIL'"
        Assert-Condition ($postUnauth.Content.Contains("Fallback to appsettings.json")) "POST TestDirectUnauthorized HTML missing 'Fallback to appsettings.json'"

        Write-Host "Captured /api/status (Scenario 5): $($api.RawJson)"
        $state.Note = "authStatus=$($s.authStatus), steps=$(@($s.startupTraceSteps).Count), POST Authorized=PASS, POST Unauthorized=FAIL"
    }
    return $state.Note
}

# Scenario 6 — Mode 2 (Direct mTLS) FAIL / FALLBACK
Invoke-Scenario -Name "Scenario 6: Mode 2 (Direct mTLS) FAIL / FALLBACK" -Action {
    # Case 6A: Unauthorized cert
    Invoke-WithWebfrontApp -EnvironmentVariables @{
        "ASPNETCORE_ENVIRONMENT" = "Production"
        "Vault__Mode"            = "DirectMtls"
        "Vault__CertSource"      = "File"
        "Vault__ClientPfxPath"   = "../../certs/unauthorized-service.pfx"
    } -TestBlock {
        param($baseUrl)

        $api6a = Get-StatusSnapshot -BaseUrl $baseUrl
        $s6a = $api6a.Snapshot

        Assert-Condition ($s6a.authStatus -eq "Fail") "Case 6A expected authStatus='Fail', got '$($s6a.authStatus)'"
        Assert-Condition ($s6a.effectiveSecretMessage -eq "") "Case 6A expected effectiveSecretMessage='', got '$($s6a.effectiveSecretMessage)'"
        $traceText6a = (@($s6a.startupTraceSteps | ForEach-Object { $_.detail }) -join " | ")
        Assert-Condition ($traceText6a -match 'HTTP 400') "Case 6A expected startup trace to contain 'HTTP 400'. Trace: $traceText6a"

        $home6a = Invoke-WebRequest -Uri "$baseUrl/" -UseBasicParsing -TimeoutSec 10
        Assert-Condition ($home6a.StatusCode -eq 200) "Case 6A GET / expected HTTP 200, got $($home6a.StatusCode)"

        Write-Host "Captured /api/status (Scenario 6A - Unauthorized Cert): $($api6a.RawJson)"
    }

    # Case 6B: Missing cert
    Invoke-WithWebfrontApp -EnvironmentVariables @{
        "ASPNETCORE_ENVIRONMENT" = "Production"
        "Vault__Mode"            = "DirectMtls"
        "Vault__CertSource"      = "File"
        "Vault__ClientPfxPath"   = "../../certs/nonexistent.pfx"
    } -TestBlock {
        param($baseUrl)

        $api6b = Get-StatusSnapshot -BaseUrl $baseUrl
        $s6b = $api6b.Snapshot

        Assert-Condition ($s6b.authStatus -eq "Fail") "Case 6B expected authStatus='Fail', got '$($s6b.authStatus)'"
        Assert-Condition ($s6b.effectiveSecretMessage -eq "") "Case 6B expected effectiveSecretMessage='', got '$($s6b.effectiveSecretMessage)'"
        $traceText6b = (@($s6b.startupTraceSteps | ForEach-Object { $_.detail }) -join " | ")
        Assert-Condition ($traceText6b -match 'not found') "Case 6B expected startup trace to contain 'not found'. Trace: $traceText6b"

        $home6b = Invoke-WebRequest -Uri "$baseUrl/" -UseBasicParsing -TimeoutSec 10
        Assert-Condition ($home6b.StatusCode -eq 200) "Case 6B GET / expected HTTP 200, got $($home6b.StatusCode)"

        Write-Host "Captured /api/status (Scenario 6B - Missing Cert): $($api6b.RawJson)"
    }

    return "Case 6A (HTTP 400) & Case 6B (missing cert 'not found') safely fell back to empty"
}

# Scenario 7 — IIS Framework-Dependent Publish & Deploy Dry-Run
Invoke-Scenario -Name "Scenario 7: IIS Framework-Dependent Publish & Dry-Run" -Action {
    $deployScript = Join-Path $PSScriptRoot "deploy-iis.ps1"

    try {
        if (Test-Path -LiteralPath $iisPublishDir) {
            Remove-Item -LiteralPath $iisPublishDir -Recurse -Force
        }

        $pubRes = Invoke-PowerShellScript -ScriptPath $deployScript -ScriptArguments "-PublishOnly -PublishPath `"$iisPublishDir`"" -TimeoutSeconds 180
        Write-Host $pubRes.Output
        Assert-Condition ($pubRes.ExitCode -eq 0) "deploy-iis.ps1 -PublishOnly failed with exit code $($pubRes.ExitCode)"
        Assert-Condition (Test-Path -LiteralPath (Join-Path $iisPublishDir "Webfront.Net10.dll")) "Published Webfront.Net10.dll missing."
        Assert-Condition (Test-Path -LiteralPath (Join-Path $iisPublishDir "web.config")) "Published web.config missing."
        Assert-Condition (-not (Test-Path -LiteralPath (Join-Path $iisPublishDir "coreclr.dll"))) "coreclr.dll should NOT exist in framework-dependent publish."

        $dryRes = Invoke-PowerShellScript -ScriptPath $deployScript -ScriptArguments "-DryRun -PublishPath `"$iisPublishDir`"" -TimeoutSeconds 60
        Write-Host $dryRes.Output
        Assert-Condition ($dryRes.ExitCode -eq 0) "deploy-iis.ps1 -DryRun failed with exit code $($dryRes.ExitCode)"
        Assert-Condition ($dryRes.Output -match '\[DRY-RUN\] Completed without modifying IIS or the filesystem\.') "Expected DryRun completion marker missing."

        return "Framework-dependent publish (no coreclr.dll) & deploy-iis.ps1 -DryRun passed"
    }
    finally {
        if (Test-Path -LiteralPath $iisPublishDir) {
            Remove-Item -LiteralPath $iisPublishDir -Recurse -Force
        }
    }
}

Write-Host ""
Write-Host "========================================================================"
Write-Host "E2E VERIFICATION SUMMARY"
Write-Host "========================================================================"
$scenarioResults | Format-Table -Property Scenario, Status, DurationMs, Notes -AutoSize | Out-String | Write-Host

$failedCount = @($scenarioResults | Where-Object { $_.Status -ne "PASS" }).Count
if ($failedCount -gt 0 -or $scenarioResults.Count -ne 7) {
    Write-Host "E2E verification FAILED ($failedCount failed, $($scenarioResults.Count)/7 executed)."
    exit 1
}

Write-Host "E2E verification PASSED (7/7 scenarios)."
exit 0
