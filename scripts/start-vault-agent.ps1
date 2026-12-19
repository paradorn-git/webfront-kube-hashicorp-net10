[CmdletBinding()]
param(
    [ValidateSet("Authorized", "Unauthorized")]
    [string]$CertType = "Authorized",

    [string]$OutputPath = "vault/agent/appsettings.vault.json",

    [switch]$RunOnce,

    [int]$TimeoutSeconds = 20
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

if ($TimeoutSeconds -lt 1) {
    throw "TimeoutSeconds must be >= 1."
}

$repoRoot = Split-Path -Parent $PSScriptRoot
$toolsDir = Join-Path $repoRoot "tools"
$vaultExePath = Join-Path $toolsDir "vault.exe"
$installScriptPath = Join-Path $PSScriptRoot "install-vault-agent.ps1"

if (-not (Test-Path -LiteralPath $vaultExePath)) {
    Write-Host "tools/vault.exe not found; invoking '$installScriptPath'..."
    & $installScriptPath
}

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
$runtimeConfigPath = Join-Path $agentDir "vault-agent.runtime.hcl"
$tokenSinkPath = Join-Path $agentDir "token"

$resolvedOutputPath = if ([System.IO.Path]::IsPathRooted($OutputPath)) {
    $OutputPath
}
else {
    Join-Path $repoRoot $OutputPath
}

foreach ($requiredFile in @($caCertPath, $clientCertPath, $clientKeyPath, $templateSourcePath, $hclTemplatePath)) {
    if (-not (Test-Path -LiteralPath $requiredFile)) {
        throw "Required file not found: '$requiredFile'. Run '.\scripts\bootstrap-vault.ps1' first if PKI certificates are missing."
    }
}

$outputDir = Split-Path -Parent $resolvedOutputPath
if (-not [string]::IsNullOrWhiteSpace($outputDir) -and -not (Test-Path -LiteralPath $outputDir)) {
    New-Item -ItemType Directory -Path $outputDir -Force | Out-Null
}

function ConvertTo-HclPath {
    param([Parameter(Mandatory = $true)][string]$Path)
    return ([System.IO.Path]::GetFullPath($Path)).Replace('\', '/')
}

$exitAfterAuthValue = if ($RunOnce) { "true" } else { "false" }
$exitOnRetryFailureValue = if ($RunOnce) { "true" } else { "false" }

$hclContent = Get-Content -LiteralPath $hclTemplatePath -Raw
$replacements = @{
    "__EXIT_AFTER_AUTH__"       = $exitAfterAuthValue
    "__EXIT_ON_RETRY_FAILURE__" = $exitOnRetryFailureValue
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

[System.IO.File]::WriteAllText($runtimeConfigPath, $hclContent, [System.Text.UTF8Encoding]::new($false))
Write-Host "Rendered runtime Vault Agent config: '$runtimeConfigPath' (CertType=$CertType, RunOnce=$RunOnce)."

if (-not $RunOnce) {
    Write-Host "Starting Vault Agent in continuous mode (Ctrl+C to stop)..."
    & $vaultExePath agent "-config=$runtimeConfigPath"
    exit $LASTEXITCODE
}

$process = $null

try {
    Write-Host "Running Vault Agent in -RunOnce mode (timeout: ${TimeoutSeconds}s, CertType: $CertType)..."
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $vaultExePath
    $psi.Arguments = "agent `"-config=$runtimeConfigPath`""
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.CreateNoWindow = $true

    $process = New-Object System.Diagnostics.Process
    $process.StartInfo = $psi
    [void]$process.Start()

    $stdoutTask = $process.StandardOutput.ReadToEndAsync()
    $stderrTask = $process.StandardError.ReadToEndAsync()

    $exited = $process.WaitForExit($TimeoutSeconds * 1000)
    $timedOut = -not $exited

    if ($timedOut) {
        Write-Host "Vault Agent did not exit within ${TimeoutSeconds}s; terminating process PID $($process.Id)..."
        try {
            $process.Kill()
            $process.WaitForExit()
        }
        catch {
            Write-Warning "Failed to kill process PID $($process.Id): $_"
        }
    }
    else {
        # Ensure async output streams finish flushing after WaitForExit(int)
        $process.WaitForExit()
    }

    $rawLogs = @()
    foreach ($task in @($stdoutTask, $stderrTask)) {
        try {
            if ($task.Wait(5000)) {
                $text = $task.Result
                if (-not [string]::IsNullOrWhiteSpace($text)) {
                    $redacted = [regex]::Replace($text, 'hvs\.[A-Za-z0-9_-]+', '[REDACTED_VAULT_TOKEN]')
                    $rawLogs += $redacted.Trim()
                }
            }
        }
        catch {
        }
    }
    $combinedLogs = ($rawLogs -join "`n").Trim()

    if ($CertType -eq "Authorized") {
        if ($timedOut) {
            throw "Vault Agent timed out after ${TimeoutSeconds}s in Authorized -RunOnce mode.`n$combinedLogs"
        }
        if ($process.ExitCode -ne 0) {
            throw "Vault Agent exited with code $($process.ExitCode) in Authorized -RunOnce mode.`n$combinedLogs"
        }
        if (-not (Test-Path -LiteralPath $resolvedOutputPath)) {
            throw "Vault Agent exited with code 0, but expected output file '$resolvedOutputPath' was not created.`n$combinedLogs"
        }

        $renderedRaw = Get-Content -LiteralPath $resolvedOutputPath -Raw
        $renderedJson = $renderedRaw | ConvertFrom-Json
        if ($null -eq $renderedJson.AppSettings -or [string]::IsNullOrWhiteSpace($renderedJson.AppSettings.VaultSecretMessage)) {
            throw "Rendered JSON at '$resolvedOutputPath' is missing 'AppSettings.VaultSecretMessage'."
        }

        Write-Host "Vault Agent -RunOnce succeeded (CertType=Authorized, ExitCode=$($process.ExitCode))."
        Write-Host "Rendered output: '$resolvedOutputPath'"
        Write-Host "AppSettings.VaultSecretMessage: '$($renderedJson.AppSettings.VaultSecretMessage)'"
        exit 0
    }
    else {
        $outputCreated = Test-Path -LiteralPath $resolvedOutputPath
        if (-not [string]::IsNullOrWhiteSpace($combinedLogs)) {
            Write-Host "--- Vault Agent Logs (Unauthorized) ---"
            Write-Host $combinedLogs
            Write-Host "---------------------------------------"
        }

        if ($outputCreated) {
            throw "Unexpected: '$resolvedOutputPath' exists after Unauthorized Vault Agent run!"
        }

        Write-Host "Confirmed: Vault rejected Unauthorized certificate and '$resolvedOutputPath' was NOT created."
        exit 1
    }
}
finally {
    if ($null -ne $process) {
        try {
            if (-not $process.HasExited) {
                $process.Kill()
                $null = $process.WaitForExit(5000)
            }
        }
        catch {
        }
        $process.Dispose()
    }
}
