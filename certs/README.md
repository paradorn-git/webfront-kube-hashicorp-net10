# Local PKI Certificates (Git-Ignored)

All private keys, X.509 certificates, and transient PKCS#12 (`.pfx`) import bundles generated in this folder are **git-ignored** and must never be committed to source control.

## Runtime Model (Mode 2 — Direct mTLS + Windows Certificate Store)

- The **`.NET 10` runtime reads client certificates exclusively from the Windows Certificate Store** (`Cert:\LocalMachine\My` or `CurrentUser\My`) using:
  - **Subject CN auto-rotation lookup** (default): `Vault:CertSubjectName = "webfront-net10.iis.local"` with `Vault:CertThumbprint = ""` (selects the valid certificate with the latest `NotAfter` UTC and `HasPrivateKey=True`).
  - **Thumbprint lookup** (optional pinned mode): `Vault:CertThumbprint = "<SHA1_THUMBPRINT>"`.
- **Zero `.pfx` files and zero PFX passwords** are referenced or loaded by the `.NET 10` runtime.
- Generated `.pfx` files in this directory are **strictly transient artifacts** used only for one-time `Import-PfxCertificate` import into `Cert:\LocalMachine\My`.
- `root-ca.crt` (public certificate only) is pinned by `.NET 10` via `Vault:CaCertPath` using `X509ChainTrustMode.CustomRootTrust`.

## Generated Artifacts

Following the **1 Root CA / 1 Service = 1 Client Cert** architecture (`ADR-001`):

| File(s) | Subject / SAN | Purpose |
| :--- | :--- | :--- |
| `root-ca.key`, `root-ca.crt` | `CN=Webfront-Net10 Local Root CA` (`CA:TRUE`) | Dedicated local Root CA trusted by Vault (`tls_client_ca_file` + `auth/cert`) and `.NET 10` (`Vault:CaCertPath`, `CustomRootTrust`). |
| `vault-server.key`, `vault-server.crt` | `CN=localhost`, SAN `DNS:localhost,DNS:webfront-vault,DNS:host.docker.internal,IP:127.0.0.1` (`serverAuth`) | HTTPS/TLS server certificate presented by the Vault `1.21.4` container on port `8200`. |
| `webfront-net10.key`, `webfront-net10.crt`, `webfront-net10.pfx` | `CN=webfront-net10.iis.local` (`clientAuth`) | Authorized client identity for `Webfront.Net10` (matches `allowed_common_names` in Vault `auth/cert`). `.pfx` is import-only for `Cert:\LocalMachine\My`. |
| `unauthorized-service.key`, `unauthorized-service.crt`, `unauthorized-service.pfx` | `CN=unauthorized-service.iis.local` (`clientAuth`) | Negative-test client identity signed by the same Root CA but rejected by `allowed_common_names`. `.pfx` is import-only. |

## Regenerating Certificates

Run from the repository root in PowerShell:

```powershell
# Generate missing certificates (idempotent)
.\scripts\generate-certs.ps1

# Force-regenerate all certificates and overwrite existing files
.\scripts\generate-certs.ps1 -Force

# Optional: specify a custom transient PKCS#12 (.pfx) import password (default: "changeit")
.\scripts\generate-certs.ps1 -Force -PfxPassword "your-password"
```

> **Note:** If you regenerate certificates with `-Force` after Vault has already started, re-run `.\scripts\bootstrap-vault.ps1 -ForceCerts` so the Vault container reloads the new server certificate and updates `auth/cert` with the new Root CA, and re-import the new client certificate into `Cert:\LocalMachine\My` (updating Private Key Read ACL for `IIS AppPool\WebfrontNet10DirectPool`).
