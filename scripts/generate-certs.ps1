<#
.SYNOPSIS
    Generates local PKI artifacts for Webfront-Net10 Mode 2 (Direct mTLS + Windows Certificate Store).

.DESCRIPTION
    Generates a dedicated Root CA, Vault server TLS certificate, and authorized/unauthorized
    client certificates (plus transient PKCS#12 .pfx bundles used ONLY for one-time import into
    the Windows Certificate Store, Cert:\LocalMachine\My).

    The .NET 10 runtime reads client certificates exclusively from the Windows Certificate Store
    by Subject CN (supporting seamless auto-rotation) or optional Thumbprint — with zero .pfx files
    and zero PFX passwords at runtime.
#>
[CmdletBinding()]
param(
    [switch]$Force,
    [switch]$ForceServerCert,
    [string]$PfxPassword = "changeit"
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

function Test-PfxFile {
    param(
        [Parameter(Mandatory = $true)]
        [string]$PfxPath,
        [Parameter(Mandatory = $true)]
        [string]$Password,
        [Parameter(Mandatory = $true)]
        [string]$ExpectedCommonName
    )

    if (-not (Test-Path -LiteralPath $PfxPath)) {
        throw "PFX file not found: $PfxPath"
    }

    $prevPass = $env:PFX_VERIFY_PASS
    $env:PFX_VERIFY_PASS = $Password
    try {
        Invoke-OpenSsl -Arguments @("pkcs12", "-info", "-in", $PfxPath, "-noout", "-passin", "env:PFX_VERIFY_PASS")
    }
    finally {
        if ($null -eq $prevPass) {
            Remove-Item Env:PFX_VERIFY_PASS -ErrorAction SilentlyContinue
        }
        else {
            $env:PFX_VERIFY_PASS = $prevPass
        }
    }

    $loaderType = [System.Type]::GetType("System.Security.Cryptography.X509Certificates.X509CertificateLoader, System.Security.Cryptography", $false)
    $cert = $null
    try {
        if ($null -ne $loaderType) {
            $cert = [System.Security.Cryptography.X509Certificates.X509CertificateLoader]::LoadPkcs12FromFile($PfxPath, $Password)
        }
        else {
            $cert = New-Object System.Security.Cryptography.X509Certificates.X509Certificate2($PfxPath, $Password)
        }

        if (-not $cert.HasPrivateKey) {
            throw "PFX '$PfxPath' loaded without an associated private key."
        }
        if ($cert.Subject -notmatch [regex]::Escape("CN=$ExpectedCommonName")) {
            throw "PFX '$PfxPath' subject '$($cert.Subject)' does not contain 'CN=$ExpectedCommonName'."
        }
    }
    finally {
        if ($null -ne $cert) {
            $cert.Dispose()
        }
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
        [string]$PfxPath,
        [Parameter(Mandatory = $true)]
        [string[]]$ExtensionLines,
        [Parameter(Mandatory = $true)]
        [string]$RootCaCertPath,
        [Parameter(Mandatory = $true)]
        [string]$RootCaKeyPath,
        [Parameter(Mandatory = $true)]
        [string]$SerialPath,
        [string]$Password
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

        if (-not [string]::IsNullOrEmpty($PfxPath)) {
            $prevPass = $env:PFX_EXPORT_PASS
            $env:PFX_EXPORT_PASS = $Password
            try {
                Invoke-OpenSsl -Arguments @(
                    "pkcs12", "-export",
                    "-out", $PfxPath,
                    "-inkey", $KeyPath,
                    "-in", $CertPath,
                    "-certfile", $RootCaCertPath,
                    "-passout", "env:PFX_EXPORT_PASS"
                )
            }
            finally {
                if ($null -eq $prevPass) {
                    Remove-Item Env:PFX_EXPORT_PASS -ErrorAction SilentlyContinue
                }
                else {
                    $env:PFX_EXPORT_PASS = $prevPass
                }
            }
        }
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

$authKey = Join-Path $certsDir "webfront-net10.key"
$authCrt = Join-Path $certsDir "webfront-net10.crt"
$authPfx = Join-Path $certsDir "webfront-net10.pfx"

$unauthKey = Join-Path $certsDir "unauthorized-service.key"
$unauthCrt = Join-Path $certsDir "unauthorized-service.crt"
$unauthPfx = Join-Path $certsDir "unauthorized-service.pfx"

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

if ($Force -or $caRegenerated -or -not (Test-Path -LiteralPath $authKey) -or -not (Test-Path -LiteralPath $authCrt) -or -not (Test-Path -LiteralPath $authPfx)) {
    New-SignedLeafCertificate `
        -Name "webfront-net10" `
        -CommonName "webfront-net10.iis.local" `
        -KeyPath $authKey `
        -CertPath $authCrt `
        -PfxPath $authPfx `
        -ExtensionLines @(
            "basicConstraints = CA:FALSE",
            "keyUsage = critical, digitalSignature",
            "extendedKeyUsage = clientAuth",
            "subjectKeyIdentifier = hash",
            "authorityKeyIdentifier = keyid,issuer"
        ) `
        -RootCaCertPath $rootCaCrt `
        -RootCaKeyPath $rootCaKey `
        -SerialPath $rootCaSrl `
        -Password $PfxPassword
}
else {
    Write-Host "Authorized client cert (webfront-net10) already exists; skipping."
}

if ($Force -or $caRegenerated -or -not (Test-Path -LiteralPath $unauthKey) -or -not (Test-Path -LiteralPath $unauthCrt) -or -not (Test-Path -LiteralPath $unauthPfx)) {
    New-SignedLeafCertificate `
        -Name "unauthorized-service" `
        -CommonName "unauthorized-service.iis.local" `
        -KeyPath $unauthKey `
        -CertPath $unauthCrt `
        -PfxPath $unauthPfx `
        -ExtensionLines @(
            "basicConstraints = CA:FALSE",
            "keyUsage = critical, digitalSignature",
            "extendedKeyUsage = clientAuth",
            "subjectKeyIdentifier = hash",
            "authorityKeyIdentifier = keyid,issuer"
        ) `
        -RootCaCertPath $rootCaCrt `
        -RootCaKeyPath $rootCaKey `
        -SerialPath $rootCaSrl `
        -Password $PfxPassword
}
else {
    Write-Host "Unauthorized client cert (unauthorized-service) already exists; skipping."
}

Remove-Item -LiteralPath $rootCaSrl -Force -ErrorAction SilentlyContinue

Write-Host "Verifying transient PKCS#12 (.pfx) import bundles..."
Test-PfxFile -PfxPath $authPfx -Password $PfxPassword -ExpectedCommonName "webfront-net10.iis.local"
Test-PfxFile -PfxPath $unauthPfx -Password $PfxPassword -ExpectedCommonName "unauthorized-service.iis.local"

Write-Host "PKI generation and verification completed successfully under: $certsDir"
Write-Host "Note: .pfx bundles are strictly transient artifacts for Windows Certificate Store import (Cert:\LocalMachine\My)."
Write-Host "      The .NET 10 runtime reads exclusively from Windows Certificate Store (Subject CN or Thumbprint) with zero .pfx files or PFX passwords."
