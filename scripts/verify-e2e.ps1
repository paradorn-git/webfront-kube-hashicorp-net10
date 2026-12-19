[CmdletBinding()]
param(
    [string]$LiveUrl = "http://localhost:8085",

    [string]$AgentRenderedFilePath = "",

    [string]$VaultAddress = "https://localhost:8200",

    [string]$CaCertPath = ""
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$repoRoot = Split-Path -Parent $PSScriptRoot
$solutionPath = Join-Path $repoRoot "Webfront.Net10.slnx"
$contentRootPath = Join-Path $repoRoot "src\Webfront.Net10"
$appDllPath = Join-Path $contentRootPath "bin\Debug\net10.0\Webfront.Net10.dll"

$resolvedAgentFile = if ([string]::IsNullOrWhiteSpace($AgentRenderedFilePath)) {
    [System.IO.Path]::GetFullPath((Join-Path $repoRoot "vault\agent\appsettings.vault.json"))
}
else {
    [System.IO.Path]::GetFullPath($AgentRenderedFilePath)
}

$resolvedCaCertPath = if ([string]::IsNullOrWhiteSpace($CaCertPath)) {
    [System.IO.Path]::GetFullPath((Join-Path $repoRoot "certs\root-ca.crt"))
}
else {
    [System.IO.Path]::GetFullPath($CaCertPath)
}

$normalizedLiveUrl = $LiveUrl.TrimEnd('/')
$normalizedVaultAddress = $VaultAddress.TrimEnd('/')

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
        $existingKeys = @($psi.EnvironmentVariables.Keys)
        foreach ($key in $existingKeys) {
            if ($key -match '^(ASPNETCORE_|Vault__)') {
                $psi.EnvironmentVariables.Remove($key)
            }
        }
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

function Get-VaultHealthProbe {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Address,

        [Parameter(Mandatory = $true)]
        [string]$RootCaFile
    )

    if (Test-Path -LiteralPath $RootCaFile) {
        if (-not ("Webfront.E2EVaultProbe" -as [type])) {
            Add-Type -TypeDefinition @"
using System;
using System.IO;
using System.Net;
using System.Net.Security;
using System.Security.Cryptography.X509Certificates;
using System.Text;

namespace Webfront
{
    public sealed class E2EVaultProbeResponse
    {
        public int StatusCode { get; set; }
        public string Body { get; set; }
    }

    public static class E2EVaultProbe
    {
        public static E2EVaultProbeResponse Get(string url, string rootCaPath, int timeoutMs)
        {
            ServicePointManager.SecurityProtocol |= SecurityProtocolType.Tls12;
            X509Certificate2 rootCa = new X509Certificate2(rootCaPath);
            try
            {
                HttpWebRequest request = (HttpWebRequest)WebRequest.Create(url);
                request.Method = "GET";
                request.Timeout = timeoutMs;
                request.ReadWriteTimeout = timeoutMs;
                request.KeepAlive = false;
                request.Accept = "application/json";
                request.ServerCertificateValidationCallback = (sender, certificate, chain, sslPolicyErrors) =>
                {
                    if (certificate == null) return false;
                    if ((sslPolicyErrors & SslPolicyErrors.RemoteCertificateNameMismatch) != 0 ||
                        (sslPolicyErrors & SslPolicyErrors.RemoteCertificateNotAvailable) != 0) return false;

                    X509Certificate2 serverCert = new X509Certificate2(certificate);
                    using (X509Chain customChain = new X509Chain())
                    {
                        customChain.ChainPolicy.RevocationMode = X509RevocationMode.NoCheck;
                        customChain.ChainPolicy.VerificationFlags = X509VerificationFlags.AllowUnknownCertificateAuthority;
                        customChain.ChainPolicy.ExtraStore.Add(rootCa);
                        if (!customChain.Build(serverCert) || customChain.ChainElements.Count == 0) return false;
                        X509Certificate2 chainRoot = customChain.ChainElements[customChain.ChainElements.Count - 1].Certificate;
                        return string.Equals(chainRoot.Thumbprint, rootCa.Thumbprint, StringComparison.OrdinalIgnoreCase);
                    }
                };

                try
                {
                    using (HttpWebResponse resp = (HttpWebResponse)request.GetResponse())
                    {
                        return Read(resp);
                    }
                }
                catch (WebException ex)
                {
                    HttpWebResponse err = ex.Response as HttpWebResponse;
                    if (err != null) { using (err) { return Read(err); } }
                    throw;
                }
            }
            finally
            {
                rootCa.Dispose();
            }
        }

        private static E2EVaultProbeResponse Read(HttpWebResponse response)
        {
            string body = string.Empty;
            using (Stream s = response.GetResponseStream())
            {
                if (s != null)
                {
                    using (StreamReader r = new StreamReader(s, Encoding.UTF8))
                    {
                        body = r.ReadToEnd();
                    }
                }
            }
            return new E2EVaultProbeResponse { StatusCode = (int)response.StatusCode, Body = body };
        }
    }
}
"@
        }

        $resp = [Webfront.E2EVaultProbe]::Get("$Address/v1/sys/health", $RootCaFile, 8000)
        Assert-Condition ($resp.StatusCode -eq 200) "Vault /v1/sys/health expected HTTP 200 (initialized & unsealed), got $($resp.StatusCode)"
        $json = $resp.Body | ConvertFrom-Json
        return [pscustomobject]@{
            Method      = "HTTPS CA-pinned ($RootCaFile)"
            Initialized = [bool]$json.initialized
            Sealed      = [bool]$json.sealed
            Version     = [string]$json.version
        }
    }

    # Fallback when running in an isolated worktree without git-ignored certs/root-ca.crt:
    # verify TLS via the container's mounted Root CA (/vault/certs/root-ca.crt).
    $dockerRes = Invoke-ChildProcess -FileName "docker" -Arguments "exec -e VAULT_ADDR=https://127.0.0.1:8200 -e VAULT_CACERT=/vault/certs/root-ca.crt webfront-vault vault status -format=json" -TimeoutSeconds 20
    Assert-Condition ($dockerRes.ExitCode -eq 0) "Vault status check via docker exec failed (ExitCode=$($dockerRes.ExitCode)): $($dockerRes.Output)"
    $statusJson = $dockerRes.Output | ConvertFrom-Json
    return [pscustomobject]@{
        Method      = "docker exec webfront-vault (CA-pinned /vault/certs/root-ca.crt)"
        Initialized = [bool]$statusJson.initialized
        Sealed      = [bool]$statusJson.sealed
        Version     = [string]$statusJson.version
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
        $notes = if ($actionResult -is [array]) {
            ($actionResult | ForEach-Object { "$_" }) -join "; "
        }
        else {
            "$actionResult"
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

Write-Host "Mode 1 E2E Verification Configuration:"
Write-Host "  LiveUrl               : $normalizedLiveUrl"
Write-Host "  AgentRenderedFilePath : $resolvedAgentFile"
Write-Host "  VaultAddress          : $normalizedVaultAddress"
Write-Host "  CaCertPath            : $resolvedCaCertPath (Exists=$(Test-Path -LiteralPath $resolvedCaCertPath))"

# Check 1 — Build (-warnaserror) & Unit/Integration Tests
Invoke-Check -Name "Check 1: Build (-warnaserror) & Unit/Integration Tests" -Action {
    $buildRes = Invoke-ChildProcess -FileName "dotnet" -Arguments "build `"$solutionPath`" -warnaserror" -TimeoutSeconds 180
    Write-Host $buildRes.Output
    Assert-Condition ($buildRes.ExitCode -eq 0) "dotnet build failed with exit code $($buildRes.ExitCode)"
    Assert-Condition ($buildRes.Output -match '0 Warning\(s\)') "Expected '0 Warning(s)' in dotnet build output."
    Assert-Condition ($buildRes.Output -match '0 Error\(s\)') "Expected '0 Error(s)' in dotnet build output."
    Assert-Condition (Test-Path -LiteralPath $appDllPath) "Expected built DLL not found: '$appDllPath'"

    $testRes = Invoke-ChildProcess -FileName "dotnet" -Arguments "test `"$solutionPath`" --no-build --verbosity minimal" -TimeoutSeconds 180 -ClearAppEnv
    Write-Host $testRes.Output
    Assert-Condition ($testRes.ExitCode -eq 0) "dotnet test failed with exit code $($testRes.ExitCode)"

    $passSummary = if ($testRes.Output -match 'Passed:\s+(\d+)') { "Passed=$($Matches[1])" } else { "Tests passed" }
    return "Build 0 warn/0 err; $passSummary"
}

# Check 2 — Vault Health & Rendered appsettings.vault.json Validation (Read-Only)
Invoke-Check -Name "Check 2: Vault Health & Rendered File Validation" -Action {
    $health = Get-VaultHealthProbe -Address $normalizedVaultAddress -RootCaFile $resolvedCaCertPath
    Assert-Condition $health.Initialized "Vault reported initialized=false"
    Assert-Condition (-not $health.Sealed) "Vault reported sealed=true"
    Write-Host "Vault health OK via $($health.Method): version=$($health.Version), initialized=$($health.Initialized), sealed=$($health.Sealed)"

    Assert-Condition (Test-Path -LiteralPath $resolvedAgentFile) "Rendered file not found: '$resolvedAgentFile'"
    $rawContent = Get-Content -LiteralPath $resolvedAgentFile -Raw
    $renderedJson = $rawContent | ConvertFrom-Json
    Assert-Condition ($null -ne $renderedJson.AppSettings) "Rendered JSON missing 'AppSettings' section."

    $secretMsg = [string]$renderedJson.AppSettings.VaultSecretMessage
    $renderedBy = [string]$renderedJson.AppSettings.VaultRenderedBy
    $secretSource = [string]$renderedJson.AppSettings.VaultSecretSource
    $serviceIdentity = [string]$renderedJson.AppSettings.VaultServiceIdentity

    Assert-Condition (-not [string]::IsNullOrWhiteSpace($secretMsg)) "AppSettings.VaultSecretMessage is empty or missing."
    Assert-Condition ($renderedBy -match 'Vault Agent') "Expected AppSettings.VaultRenderedBy to reference 'Vault Agent', got '$renderedBy'."

    Write-Host "Rendered file valid: path='$resolvedAgentFile', secretLen=$($secretMsg.Length), source='$secretSource', identity='$serviceIdentity', renderedBy='$renderedBy'"
    return "Vault $($health.Version) unsealed; rendered JSON valid (secretLen=$($secretMsg.Length), renderedBy='$renderedBy')"
}

# Check 3 — Live Mode 1 App Verification (GET /api/status, GET /, POST InspectAgentFile)
Invoke-Check -Name "Check 3: Live Mode 1 App Verification ($normalizedLiveUrl)" -Action {
    $api = Get-StatusSnapshot -BaseUrl $normalizedLiveUrl
    $s = $api.Snapshot

    Assert-Condition ($s.mode -eq "VaultAgent") "Expected mode='VaultAgent', got '$($s.mode)'"
    Assert-Condition ($s.authStatus -eq "Pass") "Expected authStatus='Pass', got '$($s.authStatus)'"
    Assert-Condition ($s.directVaultApiCalled -eq $false) "Expected directVaultApiCalled=false, got '$($s.directVaultApiCalled)'"
    Assert-Condition (-not [string]::IsNullOrWhiteSpace($s.effectiveSecretMessage)) "Expected non-empty effectiveSecretMessage."
    Assert-Condition ($null -eq $s.PSObject.Properties["certSource"]) "Expected /api/status NOT to expose 'certSource' property."

    $renderedJson = (Get-Content -LiteralPath $resolvedAgentFile -Raw) | ConvertFrom-Json
    $expectedSecret = [string]$renderedJson.AppSettings.VaultSecretMessage
    Assert-Condition ($s.effectiveSecretMessage -eq $expectedSecret) "Live effectiveSecretMessage does not match rendered appsettings.vault.json value."

    $webSession = $null
    $homeResp = Invoke-WebRequest -Uri "$normalizedLiveUrl/" -UseBasicParsing -SessionVariable webSession -TimeoutSec 10
    Assert-Condition ($homeResp.StatusCode -eq 200) "GET / expected HTTP 200, got $($homeResp.StatusCode)"
    Assert-Condition ($homeResp.Content -match 'Vault Agent Status Dashboard \(Mode 1\)') "GET / HTML missing Mode 1 dashboard heading."

    $token = Get-AntiForgeryToken -Html $homeResp.Content
    $postResp = Invoke-WebRequest `
        -Uri "$normalizedLiveUrl/?handler=InspectAgentFile" `
        -Method Post `
        -WebSession $webSession `
        -UseBasicParsing `
        -Body @{ "__RequestVerificationToken" = $token } `
        -TimeoutSec 15
    Assert-Condition ($postResp.StatusCode -eq 200) "POST InspectAgentFile expected HTTP 200, got $($postResp.StatusCode)"
    Assert-Condition ($postResp.Content -match 'live-result-panel--pass') "POST InspectAgentFile missing PASS panel CSS."
    Assert-Condition ($postResp.Content -match 'Direct Vault API Called: <strong>No</strong>') "POST InspectAgentFile missing Direct Vault API Called=No confirmation."

    Write-Host ("GET /api/status OK: env={0}, mode={1}, authStatus={2}, directVaultApiCalled={3}, secretLen={4}, certSourceAbsent=True, traceSteps={5}" -f $s.environmentName, $s.mode, $s.authStatus, $s.directVaultApiCalled, $s.effectiveSecretMessage.Length, @($s.startupTraceSteps).Count)
    Write-Host "GET / HTTP 200 & POST /?handler=InspectAgentFile PASS (Direct Vault API Called: No)"
    return "mode=VaultAgent, authStatus=Pass, directVaultApiCalled=False, certSourceAbsent=True, POST InspectAgentFile=PASS"
}

# Check 4 — Local Dev & Missing-File Fail-Safe ("") Verification
Invoke-Check -Name "Check 4: Local Dev & Missing-File Fail-Safe Verification" -Action {
    # Case 4A: Local Dev mode
    Invoke-WithWebfrontApp -EnvironmentVariables @{
        "ASPNETCORE_ENVIRONMENT" = "Development"
        "Vault__Mode"            = "Local"
    } -TestBlock {
        param($baseUrl)

        $api = Get-StatusSnapshot -BaseUrl $baseUrl
        $s = $api.Snapshot

        Assert-Condition ($s.mode -eq "Local") "Case 4A expected mode='Local', got '$($s.mode)'"
        Assert-Condition ($s.authStatus -eq "LocalDev") "Case 4A expected authStatus='LocalDev', got '$($s.authStatus)'"
        Assert-Condition ($s.baselineSecretMessage -eq "") "Case 4A expected baselineSecretMessage='', got '$($s.baselineSecretMessage)'"
        Assert-Condition ($s.effectiveSecretMessage -like "*[Local Dev]*") "Case 4A expected effectiveSecretMessage to contain '[Local Dev]', got '$($s.effectiveSecretMessage)'"
        Assert-Condition ($s.directVaultApiCalled -eq $false) "Case 4A expected directVaultApiCalled=false, got '$($s.directVaultApiCalled)'"
        Assert-Condition ($null -eq $s.PSObject.Properties["certSource"]) "Case 4A expected NO 'certSource' property."

        $homeResp = Invoke-WebRequest -Uri "$baseUrl/" -UseBasicParsing -TimeoutSec 10
        Assert-Condition ($homeResp.StatusCode -eq 200) "Case 4A GET / expected HTTP 200, got $($homeResp.StatusCode)"
        Assert-Condition ($homeResp.Content -match '\[Local Dev\]') "Case 4A GET / HTML missing '[Local Dev]'."

        Write-Host ("Case 4A (Local Dev) OK: mode={0}, authStatus={1}, directVaultApiCalled={2}, certSourceAbsent=True" -f $s.mode, $s.authStatus, $s.directVaultApiCalled)
    }

    # Case 4B: Missing rendered file fail-safe (does NOT touch the live rendered file)
    $nonexistentPath = Join-Path ([System.IO.Path]::GetTempPath()) ("webfront-missing-" + [Guid]::NewGuid().ToString("N") + ".json")
    Invoke-WithWebfrontApp -EnvironmentVariables @{
        "ASPNETCORE_ENVIRONMENT"       = "Production"
        "Vault__Mode"                  = "VaultAgent"
        "Vault__AgentRenderedFilePath" = $nonexistentPath
    } -TestBlock {
        param($baseUrl)

        $api = Get-StatusSnapshot -BaseUrl $baseUrl
        $s = $api.Snapshot

        Assert-Condition ($s.mode -eq "VaultAgent") "Case 4B expected mode='VaultAgent', got '$($s.mode)'"
        Assert-Condition ($s.authStatus -eq "Fail") "Case 4B expected authStatus='Fail', got '$($s.authStatus)'"
        Assert-Condition ($s.baselineSecretMessage -eq "") "Case 4B expected baselineSecretMessage='', got '$($s.baselineSecretMessage)'"
        Assert-Condition ($s.effectiveSecretMessage -eq "") "Case 4B expected effectiveSecretMessage='', got '$($s.effectiveSecretMessage)'"
        Assert-Condition ($s.directVaultApiCalled -eq $false) "Case 4B expected directVaultApiCalled=false, got '$($s.directVaultApiCalled)'"
        Assert-Condition ($null -eq $s.PSObject.Properties["certSource"]) "Case 4B expected NO 'certSource' property."

        $homeResp = Invoke-WebRequest -Uri "$baseUrl/" -UseBasicParsing -TimeoutSec 10
        Assert-Condition ($homeResp.StatusCode -eq 200) "Case 4B GET / expected HTTP 200, got $($homeResp.StatusCode)"
        Assert-Condition ($homeResp.Content.Contains("Fallback to appsettings.json")) "Case 4B GET / HTML missing 'Fallback to appsettings.json'."

        Write-Host ("Case 4B (Missing File Fail-Safe) OK: mode={0}, authStatus={1}, effectiveSecret=empty, directVaultApiCalled={2}, certSourceAbsent=True" -f $s.mode, $s.authStatus, $s.directVaultApiCalled)
    }

    return "Local Dev (LocalDev) & Missing File (Fail -> '') both passed with zero certSource"
}

Write-Host ""
Write-Host "========================================================================"
Write-Host "MODE 1 E2E VERIFICATION SUMMARY"
Write-Host "========================================================================"
$checkResults | Format-Table -Property Check, Status, DurationMs, Notes -AutoSize | Out-String | Write-Host

$failedCount = @($checkResults | Where-Object { $_.Status -ne "PASS" }).Count
if ($failedCount -gt 0 -or $checkResults.Count -ne 4) {
    Write-Host "Mode 1 E2E verification FAILED ($failedCount failed, $($checkResults.Count)/4 executed)."
    exit 1
}

Write-Host "Mode 1 E2E verification PASSED (4/4 checks)."
exit 0
