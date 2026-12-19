[CmdletBinding()]
param(
    [string]$DirectSaBaseUrl = "http://localhost:30085",
    [string]$VaultAgentBaseUrl = "http://localhost:30086",
    [string]$UnauthorizedSaBaseUrl = "http://localhost:30087"
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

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

function Get-StatusSnapshot {
    param([Parameter(Mandatory = $true)][string]$BaseUrl)

    $resp = Invoke-WebRequest -Uri "$BaseUrl/api/status" -UseBasicParsing -TimeoutSec 15
    Assert-Condition ($resp.StatusCode -eq 200) "GET $BaseUrl/api/status expected HTTP 200, got $($resp.StatusCode)"
    $json = $resp.Content | ConvertFrom-Json
    return [pscustomobject]@{
        StatusCode = $resp.StatusCode
        RawJson    = (Redact-Secrets -Text $resp.Content)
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

# K8s-1: Direct ServiceAccount / App PASS + Live POST Handlers
Invoke-Scenario -Name "K8s-1: Direct ServiceAccount Auth (NodePort 30085)" -Action {
    $api = Get-StatusSnapshot -BaseUrl $DirectSaBaseUrl
    $s = $api.Snapshot

    Assert-Condition ($s.mode -eq "KubernetesAuth") "Expected mode='KubernetesAuth', got '$($s.mode)'"
    Assert-Condition ($s.authStatus -eq "Pass") "Expected authStatus='Pass', got '$($s.authStatus)'"
    Assert-Condition ($s.certSource -eq "KubernetesServiceAccount") "Expected certSource='KubernetesServiceAccount', got '$($s.certSource)'"
    Assert-Condition ($s.directVaultApiCalled -eq $true) "Expected directVaultApiCalled=true, got '$($s.directVaultApiCalled)'"
    Assert-Condition ($s.effectiveSecretMessage -eq $expectedVaultSecret) "Expected effectiveSecretMessage='$expectedVaultSecret', got '$($s.effectiveSecretMessage)'"
    Assert-Condition ($s.baselineSecretMessage -eq "") "Expected baselineSecretMessage='', got '$($s.baselineSecretMessage)'"

    $webSession = $null
    $homeResp = Invoke-WebRequest -Uri "$DirectSaBaseUrl/" -UseBasicParsing -SessionVariable webSession -TimeoutSec 15
    Assert-Condition ($homeResp.StatusCode -eq 200) "GET $DirectSaBaseUrl/ expected HTTP 200, got $($homeResp.StatusCode)"

    $token = Get-AntiForgeryToken -Html $homeResp.Content

    # TestKubernetesAuthorized
    $postAuth = Invoke-WebRequest `
        -Uri "$DirectSaBaseUrl/?handler=TestKubernetesAuthorized" `
        -Method Post `
        -WebSession $webSession `
        -UseBasicParsing `
        -Body @{ "__RequestVerificationToken" = $token } `
        -TimeoutSec 15
    Assert-Condition ($postAuth.StatusCode -eq 200) "POST TestKubernetesAuthorized expected HTTP 200, got $($postAuth.StatusCode)"
    Assert-Condition ($postAuth.Content -match 'live-result-panel--pass') "POST TestKubernetesAuthorized missing live-result-panel--pass"
    Assert-Condition ($postAuth.Content -match '\bPASS\b') "POST TestKubernetesAuthorized HTML missing 'PASS'"
    Assert-Condition ($postAuth.Content.Contains($expectedVaultSecret)) "POST TestKubernetesAuthorized HTML missing Vault secret message."

    # TestKubernetesUnauthorized
    $postUnauth = Invoke-WebRequest `
        -Uri "$DirectSaBaseUrl/?handler=TestKubernetesUnauthorized" `
        -Method Post `
        -WebSession $webSession `
        -UseBasicParsing `
        -Body @{ "__RequestVerificationToken" = $token } `
        -TimeoutSec 15
    Assert-Condition ($postUnauth.StatusCode -eq 200) "POST TestKubernetesUnauthorized expected HTTP 200, got $($postUnauth.StatusCode)"
    Assert-Condition ($postUnauth.Content -match 'live-result-panel--fail') "POST TestKubernetesUnauthorized missing live-result-panel--fail"
    Assert-Condition ($postUnauth.Content -match '\bFAIL\b') "POST TestKubernetesUnauthorized HTML missing 'FAIL'"
    Assert-Condition ($postUnauth.Content.Contains("Fallback to appsettings.json")) "POST TestKubernetesUnauthorized HTML missing 'Fallback to appsettings.json'"
    Assert-Condition ($postUnauth.Content -match 'HTTP 40[03]') "POST TestKubernetesUnauthorized HTML missing HTTP 400/403 Vault rejection detail."

    # TestKubernetesMissingToken
    $postMissing = Invoke-WebRequest `
        -Uri "$DirectSaBaseUrl/?handler=TestKubernetesMissingToken" `
        -Method Post `
        -WebSession $webSession `
        -UseBasicParsing `
        -Body @{ "__RequestVerificationToken" = $token } `
        -TimeoutSec 15
    Assert-Condition ($postMissing.StatusCode -eq 200) "POST TestKubernetesMissingToken expected HTTP 200, got $($postMissing.StatusCode)"
    Assert-Condition ($postMissing.Content -match 'live-result-panel--fail') "POST TestKubernetesMissingToken missing live-result-panel--fail"
    Assert-Condition ($postMissing.Content -match '\bFAIL\b') "POST TestKubernetesMissingToken HTML missing 'FAIL'"
    Assert-Condition ($postMissing.Content.Contains("Fallback to appsettings.json")) "POST TestKubernetesMissingToken HTML missing 'Fallback to appsettings.json'"

    Write-Host "Captured /api/status (K8s-1): $($api.RawJson)"
    return "mode=$($s.mode), authStatus=$($s.authStatus), certSource=$($s.certSource), POST Auth=PASS, Unauth=FAIL(403), MissingToken=FAIL"
}

# K8s-2: Vault Agent Sidecar auth/kubernetes PASS
Invoke-Scenario -Name "K8s-2: Vault Agent Sidecar auth/kubernetes (NodePort 30086)" -Action {
    $api = Get-StatusSnapshot -BaseUrl $VaultAgentBaseUrl
    $s = $api.Snapshot

    Assert-Condition ($s.mode -eq "VaultAgent") "Expected mode='VaultAgent', got '$($s.mode)'"
    Assert-Condition ($s.authStatus -eq "Pass") "Expected authStatus='Pass', got '$($s.authStatus)'"
    Assert-Condition ($s.directVaultApiCalled -eq $false) "Expected directVaultApiCalled=false, got '$($s.directVaultApiCalled)'"
    Assert-Condition ($s.effectiveSecretMessage -eq $expectedVaultSecret) "Expected effectiveSecretMessage='$expectedVaultSecret', got '$($s.effectiveSecretMessage)'"
    Assert-Condition ($null -ne $s.agentFileInfo) "Expected agentFileInfo to be present."
    Assert-Condition ($s.agentFileInfo.exists -eq $true) "Expected agentFileInfo.exists=true, got '$($s.agentFileInfo.exists)'"
    Assert-Condition ($s.agentFileInfo.hasSecretMessage -eq $true) "Expected agentFileInfo.hasSecretMessage=true, got '$($s.agentFileInfo.hasSecretMessage)'"

    $webSession = $null
    $homeResp = Invoke-WebRequest -Uri "$VaultAgentBaseUrl/" -UseBasicParsing -SessionVariable webSession -TimeoutSec 15
    Assert-Condition ($homeResp.StatusCode -eq 200) "GET $VaultAgentBaseUrl/ expected HTTP 200, got $($homeResp.StatusCode)"

    $token = Get-AntiForgeryToken -Html $homeResp.Content

    $postInspect = Invoke-WebRequest `
        -Uri "$VaultAgentBaseUrl/?handler=InspectAgentFile" `
        -Method Post `
        -WebSession $webSession `
        -UseBasicParsing `
        -Body @{ "__RequestVerificationToken" = $token } `
        -TimeoutSec 15
    Assert-Condition ($postInspect.StatusCode -eq 200) "POST InspectAgentFile expected HTTP 200, got $($postInspect.StatusCode)"
    Assert-Condition ($postInspect.Content -match 'live-result-panel--pass') "POST InspectAgentFile missing live-result-panel--pass"
    Assert-Condition ($postInspect.Content -match '\bPASS\b') "POST InspectAgentFile HTML missing 'PASS'"
    $plainText = [regex]::Replace($postInspect.Content, '<[^>]+>', ' ')
    $plainText = [regex]::Replace($plainText, '\s+', ' ')
    Assert-Condition ($plainText -match 'Direct Vault API Called:\s*No\b') "POST InspectAgentFile HTML missing 'Direct Vault API Called: No'"

    Write-Host "Captured /api/status (K8s-2): $($api.RawJson)"
    return "mode=$($s.mode), authStatus=$($s.authStatus), directVaultApiCalled=$($s.directVaultApiCalled), agentFileExists=$($s.agentFileInfo.exists)"
}

# K8s-3: Unauthorized ServiceAccount Pod FAIL / FALLBACK
Invoke-Scenario -Name "K8s-3: Unauthorized ServiceAccount Pod Fallback (NodePort 30087)" -Action {
    $api = Get-StatusSnapshot -BaseUrl $UnauthorizedSaBaseUrl
    $s = $api.Snapshot

    Assert-Condition ($s.mode -eq "KubernetesAuth") "Expected mode='KubernetesAuth', got '$($s.mode)'"
    Assert-Condition ($s.authStatus -eq "Fail") "Expected authStatus='Fail', got '$($s.authStatus)'"
    Assert-Condition ($s.effectiveSecretMessage -eq "") "Expected effectiveSecretMessage='', got '$($s.effectiveSecretMessage)'"
    Assert-Condition ($s.directVaultApiCalled -eq $true) "Expected directVaultApiCalled=true, got '$($s.directVaultApiCalled)'"

    $traceText = (@($s.startupTraceSteps | ForEach-Object { $_.detail }) -join " | ")
    Assert-Condition ($traceText -match 'HTTP 40[03]') "Expected startup trace to include HTTP 400/403 rejection from Vault. Trace: $traceText"

    Write-Host "Captured /api/status (K8s-3): $($api.RawJson)"
    return "mode=$($s.mode), authStatus=$($s.authStatus), directVaultApiCalled=$($s.directVaultApiCalled), fallback=empty (HTTP 403 rejected)"
}

Write-Host ""
Write-Host "========================================================================"
Write-Host "KUBERNETES E2E VERIFICATION SUMMARY"
Write-Host "========================================================================"
$scenarioResults | Format-Table -Property Scenario, Status, DurationMs, Notes -AutoSize | Out-String | Write-Host

$failedCount = @($scenarioResults | Where-Object { $_.Status -ne "PASS" }).Count
if ($failedCount -gt 0 -or $scenarioResults.Count -ne 3) {
    Write-Host "Kubernetes E2E verification FAILED ($failedCount failed, $($scenarioResults.Count)/3 executed)."
    exit 1
}

Write-Host "Kubernetes E2E verification PASSED (3/3 scenarios)."
exit 0
