[CmdletBinding()]
param(
    [string]$KindVersion = "v0.27.0",
    [string]$ClusterName = "webfront-k8s",
    [switch]$ForceKindDownload
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$repoRoot = Split-Path -Parent $PSScriptRoot
$toolsDir = Join-Path $repoRoot "tools"
$kindExe = Join-Path $toolsDir "kind.exe"
$kindConfigPath = Join-Path $repoRoot "k8s\kind-config.yaml"
$namespaceRbacPath = Join-Path $repoRoot "k8s\00-namespace-rbac.yaml"
$certsDir = Join-Path $repoRoot "certs"
$rootCaCrt = Join-Path $certsDir "root-ca.crt"
$vaultServerCrt = Join-Path $certsDir "vault-server.crt"

$generateCertsScript = Join-Path $PSScriptRoot "generate-certs.ps1"
$unsealVaultScript = Join-Path $PSScriptRoot "unseal-vault.ps1"

function Invoke-NativeChecked {
    param(
        [Parameter(Mandatory = $true)]
        [scriptblock]$Command,
        [Parameter(Mandatory = $true)]
        [string]$FailureMessage
    )

    $prevEap = $ErrorActionPreference
    $ErrorActionPreference = "Continue"
    try {
        $output = & $Command 2>&1
        $exitCode = $LASTEXITCODE
    }
    finally {
        $ErrorActionPreference = $prevEap
    }

    if ($exitCode -ne 0) {
        $text = ($output | Out-String).Trim()
        throw "$FailureMessage (exit code $exitCode): $text"
    }

    return $output
}

$null = Get-Command docker -ErrorAction Stop
$null = Get-Command kubectl -ErrorAction Stop
$null = Get-Command openssl -ErrorAction Stop

if (-not (Test-Path -LiteralPath $kindConfigPath)) {
    throw "Kind config file not found: $kindConfigPath"
}
if (-not (Test-Path -LiteralPath $namespaceRbacPath)) {
    throw "Namespace/RBAC manifest not found: $namespaceRbacPath"
}

# 1. Ensure tools/kind.exe exists
if (-not (Test-Path -LiteralPath $toolsDir)) {
    New-Item -ItemType Directory -Path $toolsDir | Out-Null
}

if ($ForceKindDownload -or -not (Test-Path -LiteralPath $kindExe)) {
    $downloadUrl = "https://kind.sigs.k8s.io/dl/$KindVersion/kind-windows-amd64"
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    $prevProgress = $ProgressPreference
    try {
        $ProgressPreference = "SilentlyContinue"
        Write-Host "Downloading kind $KindVersion from '$downloadUrl'..."
        Invoke-WebRequest -Uri $downloadUrl -OutFile $kindExe -UseBasicParsing
    }
    finally {
        $ProgressPreference = $prevProgress
    }
}
else {
    Write-Host "kind binary already present at '$kindExe'."
}

$kindVersionOut = (Invoke-NativeChecked -Command { & $kindExe version } -FailureMessage "Failed to run '$kindExe version'") | Out-String
Write-Host "Verified kind binary: $($kindVersionOut.Trim())"

# 2. Ensure kind cluster 'webfront-k8s' exists and set kubectl context
$prevEap = $ErrorActionPreference
$ErrorActionPreference = "Continue"
try {
    $clustersRaw = & $kindExe get clusters 2>&1
    $getClustersExit = $LASTEXITCODE
}
finally {
    $ErrorActionPreference = $prevEap
}

if ($getClustersExit -ne 0) {
    throw "Failed to list kind clusters (exit code $getClustersExit): $($clustersRaw | Out-String)"
}

$existingClusters = @($clustersRaw | ForEach-Object { "$_".Trim() } | Where-Object { $_ -and $_ -ne "No kind clusters found." })
if ($existingClusters -contains $ClusterName) {
    Write-Host "kind cluster '$ClusterName' already exists."
}
else {
    Write-Host "Creating kind cluster '$ClusterName' using '$kindConfigPath'..."
    $null = Invoke-NativeChecked -Command { & $kindExe create cluster --name $ClusterName --config $kindConfigPath } -FailureMessage "Failed to create kind cluster '$ClusterName'"
}

$contextName = "kind-$ClusterName"
$null = Invoke-NativeChecked -Command { & kubectl config use-context $contextName } -FailureMessage "Failed to switch kubectl context to '$contextName'"
Write-Host "Active kubectl context set to '$contextName'."

# 3. Verify vault-server.crt SANs include DNS:webfront-vault (regenerate only server cert if needed)
$serverCertRegenerated = $false
if (-not (Test-Path -LiteralPath $rootCaCrt) -or -not (Test-Path -LiteralPath $vaultServerCrt)) {
    Write-Host "PKI certificates missing; running generate-certs.ps1..."
    & $generateCertsScript
    $serverCertRegenerated = $true
}
else {
    $sanText = (Invoke-NativeChecked -Command { & openssl x509 -in $vaultServerCrt -noout -ext subjectAltName } -FailureMessage "Failed to inspect SANs on '$vaultServerCrt'") | Out-String
    if ($sanText -notmatch "DNS:webfront-vault") {
        Write-Host "vault-server.crt is missing SAN 'DNS:webfront-vault'; regenerating server certificate with -ForceServerCert..."
        & $generateCertsScript -ForceServerCert
        $serverCertRegenerated = $true
    }
    else {
        Write-Host "vault-server.crt already contains SAN 'DNS:webfront-vault'."
    }
}

# 4. Ensure webfront-vault container is running with latest certs and unsealed
Push-Location $repoRoot
try {
    if ($serverCertRegenerated) {
        Write-Host "Recreating 'webfront-vault' container to load updated server TLS certificate..."
        $null = Invoke-NativeChecked -Command { & docker compose up -d --force-recreate } -FailureMessage "docker compose up -d --force-recreate failed"
    }
    else {
        Write-Host "Ensuring 'webfront-vault' container is running..."
        $null = Invoke-NativeChecked -Command { & docker compose up -d } -FailureMessage "docker compose up -d failed"
    }
}
finally {
    Pop-Location
}

& $unsealVaultScript

# 5. Connect webfront-vault to the 'kind' Docker network (idempotent)
$vaultNetworksRaw = (Invoke-NativeChecked -Command { & docker inspect -f "{{range `$k,`$v := .NetworkSettings.Networks}}{{`$k}} {{end}}" webfront-vault } -FailureMessage "Failed to inspect Docker networks for 'webfront-vault'") | Out-String
$vaultNetworks = @($vaultNetworksRaw.Trim().Split(" ", [System.StringSplitOptions]::RemoveEmptyEntries))
if ($vaultNetworks -contains "kind") {
    Write-Host "'webfront-vault' is already connected to Docker network 'kind'."
}
else {
    Write-Host "Connecting 'webfront-vault' to Docker network 'kind'..."
    $null = Invoke-NativeChecked -Command { & docker network connect kind webfront-vault } -FailureMessage "Failed to connect 'webfront-vault' to Docker network 'kind'"
}

# 6. Wait for kind node Ready, apply 00-namespace-rbac.yaml, and sync vault-root-ca ConfigMap
Write-Host "Waiting for kind node(s) to become Ready..."
$null = Invoke-NativeChecked -Command { & kubectl --context $contextName wait --for=condition=Ready nodes --all --timeout=120s } -FailureMessage "Timed out waiting for kind nodes to become Ready"

$nodesOutput = (Invoke-NativeChecked -Command { & kubectl --context $contextName get nodes } -FailureMessage "Failed to get kind nodes") | Out-String
Write-Host $nodesOutput.Trim()

Write-Host "Applying '$namespaceRbacPath'..."
$null = Invoke-NativeChecked -Command { & kubectl --context $contextName apply -f $namespaceRbacPath } -FailureMessage "Failed to apply '$namespaceRbacPath'"

Write-Host "Creating/updating ConfigMap 'vault-root-ca' in namespace 'webfront'..."
$cmYamlLines = Invoke-NativeChecked -Command {
    & kubectl --context $contextName -n webfront create configmap vault-root-ca `
        --from-file=root-ca.crt=$rootCaCrt `
        --dry-run=client -o yaml
} -FailureMessage "Failed to render ConfigMap 'vault-root-ca' YAML"

$cmYamlText = ($cmYamlLines -join "`n") + "`n"
$prevEap = $ErrorActionPreference
$ErrorActionPreference = "Continue"
try {
    $applyOut = $cmYamlText | & kubectl --context $contextName apply -f - 2>&1
    $applyExit = $LASTEXITCODE
}
finally {
    $ErrorActionPreference = $prevEap
}
if ($applyExit -ne 0) {
    throw "Failed to apply ConfigMap 'vault-root-ca' (exit code $applyExit): $($applyOut | Out-String)"
}
Write-Host ($applyOut | Out-String).Trim()

Write-Host "kind cluster and Vault network/PKI prerequisites setup completed successfully."
