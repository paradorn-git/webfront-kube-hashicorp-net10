[CmdletBinding()]
param(
    [switch]$Force,
    [switch]$ForceServerCert
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

function Invoke-OpenSsl {
    param(
        [Parameter(Mandatory = $true)]
        [string[]]$Arguments
    )

    $prevEap = $ErrorActionPreference
    $ErrorActionPreference = "Continue"
    try {
        & openssl @Arguments 2>$null
        $exitCode = $LASTEXITCODE
    }
    finally {
        $ErrorActionPreference = $prevEap
    }

    if ($exitCode -ne 0) {
        throw "openssl failed with exit code $exitCode for arguments: $($Arguments -join ' ')"
    }
}

function Write-AsciiConfigFile {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Path,
        [Parameter(Mandatory = $true)]
        [AllowEmptyString()]
        [string[]]$Lines
    )

    $content = ($Lines -join "`n") + "`n"
    [System.IO.File]::WriteAllText($Path, $content, [System.Text.UTF8Encoding]::new($false))
}

function Test-PemKeyPair {
    param(
        [Parameter(Mandatory = $true)]
        [string]$CertPath,
        [Parameter(Mandatory = $true)]
        [string]$KeyPath,
        [Parameter(Mandatory = $true)]
        [string]$ExpectedCommonName
    )

    if (-not (Test-Path -LiteralPath $CertPath)) {
        throw "Certificate file not found: $CertPath"
    }
    if (-not (Test-Path -LiteralPath $KeyPath)) {
        throw "Private key file not found: $KeyPath"
    }

    $certInfo = & openssl x509 -in $CertPath -noout -subject 2>$null
    if ($LASTEXITCODE -ne 0) {
        throw "Failed to parse PEM certificate: $CertPath"
    }
    if (($certInfo -join " ") -notmatch [regex]::Escape($ExpectedCommonName)) {
        throw "Certificate '$CertPath' subject '$certInfo' does not contain '$ExpectedCommonName'."
    }

    $certModulus = (& openssl x509 -in $CertPath -noout -modulus 2>$null) -join ""
    if ($LASTEXITCODE -ne 0) {
        throw "Failed to extract modulus from certificate: $CertPath"
    }
    $keyModulus = (& openssl rsa -in $KeyPath -noout -modulus 2>$null) -join ""
    if ($LASTEXITCODE -ne 0) {
        throw "Failed to extract modulus from private key: $KeyPath"
    }
    if ($certModulus -ne $keyModulus) {
        throw "Certificate '$CertPath' does not match private key '$KeyPath'."
    }
}

function New-SignedLeafCertificate {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Name,
        [Parameter(Mandatory = $true)]
        [string]$CommonName,
        [Parameter(Mandatory = $true)]
        [string]$KeyPath,
        [Parameter(Mandatory = $true)]
        [string]$CertPath,
        [Parameter(Mandatory = $true)]
        [string[]]$ExtensionLines,
        [Parameter(Mandatory = $true)]
        [string]$RootCaCertPath,
        [Parameter(Mandatory = $true)]
        [string]$RootCaKeyPath,
        [Parameter(Mandatory = $true)]
        [string]$SerialPath
    )

    $csrPath = Join-Path ([System.IO.Path]::GetDirectoryName($CertPath)) "$Name.csr"
    $reqCfgPath = Join-Path ([System.IO.Path]::GetDirectoryName($CertPath)) "$Name.req.tmp"
    $extPath = Join-Path ([System.IO.Path]::GetDirectoryName($CertPath)) "$Name.ext.tmp"

    try {
        Write-Host "Generating $Name certificate (CN=$CommonName)..."
        Write-AsciiConfigFile -Path $reqCfgPath -Lines @(
            "[req]",
            "distinguished_name = dn",
            "prompt = no",
            "",
            "[dn]",
            "CN = $CommonName"
        )

        Invoke-OpenSsl -Arguments @("genrsa", "-out", $KeyPath, "2048")
        Invoke-OpenSsl -Arguments @("req", "-new", "-key", $KeyPath, "-out", $csrPath, "-config", $reqCfgPath)

        Write-AsciiConfigFile -Path $extPath -Lines $ExtensionLines
        Invoke-OpenSsl -Arguments @(
            "x509", "-req",
            "-in", $csrPath,
            "-CA", $RootCaCertPath,
            "-CAkey", $RootCaKeyPath,
            "-CAcreateserial",
            "-CAserial", $SerialPath,
            "-out", $CertPath,
            "-days", "825",
            "-sha256",
            "-extfile", $extPath
        )
    }
    finally {
        Remove-Item -LiteralPath $csrPath -Force -ErrorAction SilentlyContinue
        Remove-Item -LiteralPath $reqCfgPath -Force -ErrorAction SilentlyContinue
        Remove-Item -LiteralPath $extPath -Force -ErrorAction SilentlyContinue
    }
}

$null = Get-Command openssl -ErrorAction Stop

$repoRoot = Split-Path -Parent $PSScriptRoot
$certsDir = Join-Path $repoRoot "certs"
if (-not (Test-Path -LiteralPath $certsDir)) {
    New-Item -ItemType Directory -Path $certsDir | Out-Null
}

$rootCaKey = Join-Path $certsDir "root-ca.key"
$rootCaCrt = Join-Path $certsDir "root-ca.crt"
$rootCaSrl = Join-Path $certsDir "root-ca.srl"

$vaultKey = Join-Path $certsDir "vault-server.key"
$vaultCrt = Join-Path $certsDir "vault-server.crt"

$agentKey = Join-Path $certsDir "webfront-net10.key"
$agentCrt = Join-Path $certsDir "webfront-net10.crt"

$caRegenerated = $false
if ($Force -or -not (Test-Path -LiteralPath $rootCaKey) -or -not (Test-Path -LiteralPath $rootCaCrt)) {
    Write-Host "Generating Root CA (CN=Webfront-Net10 Local Root CA)..."
    $caCfgPath = Join-Path $certsDir "root-ca.cfg.tmp"
    try {
        Write-AsciiConfigFile -Path $caCfgPath -Lines @(
            "[req]",
            "distinguished_name = dn",
            "x509_extensions = v3_ca",
            "prompt = no",
            "",
            "[dn]",
            "CN = Webfront-Net10 Local Root CA",
            "",
            "[v3_ca]",
            "basicConstraints = critical, CA:TRUE",
            "keyUsage = critical, keyCertSign, cRLSign",
            "subjectKeyIdentifier = hash",
            "authorityKeyIdentifier = keyid:always,issuer"
        )

        Invoke-OpenSsl -Arguments @("genrsa", "-out", $rootCaKey, "4096")
        Invoke-OpenSsl -Arguments @(
            "req", "-x509", "-new", "-nodes",
            "-key", $rootCaKey,
            "-sha256",
            "-days", "3650",
            "-out", $rootCaCrt,
            "-config", $caCfgPath
        )
        $caRegenerated = $true
    }
    finally {
        Remove-Item -LiteralPath $caCfgPath -Force -ErrorAction SilentlyContinue
    }
}
else {
    Write-Host "Root CA already exists; reusing existing root-ca.crt / root-ca.key."
}

if ($Force -or $ForceServerCert -or $caRegenerated -or -not (Test-Path -LiteralPath $vaultKey) -or -not (Test-Path -LiteralPath $vaultCrt)) {
    New-SignedLeafCertificate `
        -Name "vault-server" `
        -CommonName "localhost" `
        -KeyPath $vaultKey `
        -CertPath $vaultCrt `
        -ExtensionLines @(
            "basicConstraints = CA:FALSE",
            "keyUsage = critical, digitalSignature, keyEncipherment",
            "extendedKeyUsage = serverAuth",
            "subjectAltName = DNS:localhost,DNS:webfront-vault,DNS:host.docker.internal,IP:127.0.0.1",
            "subjectKeyIdentifier = hash",
            "authorityKeyIdentifier = keyid,issuer"
        ) `
        -RootCaCertPath $rootCaCrt `
        -RootCaKeyPath $rootCaKey `
        -SerialPath $rootCaSrl
}
else {
    Write-Host "Vault server cert already exists; skipping."
}

if ($Force -or $caRegenerated -or -not (Test-Path -LiteralPath $agentKey) -or -not (Test-Path -LiteralPath $agentCrt)) {
    New-SignedLeafCertificate `
        -Name "webfront-net10" `
        -CommonName "webfront-net10.iis.local" `
        -KeyPath $agentKey `
        -CertPath $agentCrt `
        -ExtensionLines @(
            "basicConstraints = CA:FALSE",
            "keyUsage = critical, digitalSignature",
            "extendedKeyUsage = clientAuth",
            "subjectKeyIdentifier = hash",
            "authorityKeyIdentifier = keyid,issuer"
        ) `
        -RootCaCertPath $rootCaCrt `
        -RootCaKeyPath $rootCaKey `
        -SerialPath $rootCaSrl
}
else {
    Write-Host "Vault Agent client cert (webfront-net10) already exists; skipping."
}

Remove-Item -LiteralPath $rootCaSrl -Force -ErrorAction SilentlyContinue

Write-Host "Verifying Mode 1 PEM certificate/key pairs..."
Test-PemKeyPair -CertPath $rootCaCrt -KeyPath $rootCaKey -ExpectedCommonName "Webfront-Net10 Local Root CA"
Test-PemKeyPair -CertPath $vaultCrt -KeyPath $vaultKey -ExpectedCommonName "localhost"
Test-PemKeyPair -CertPath $agentCrt -KeyPath $agentKey -ExpectedCommonName "webfront-net10.iis.local"

Write-Host "Mode 1 PKI generation and verification completed successfully under: $certsDir"
