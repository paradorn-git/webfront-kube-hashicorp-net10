# Local PKI Certificates (Git-Ignored)

All private keys, X.509 certificates, and PKCS#12 (`.pfx`) bundles generated in this folder are **git-ignored** and must never be committed to source control.

## Generated Artifacts

Following the **1 Root CA / 1 Service = 1 Client Cert** architecture (`ADR-001`):

| File(s) | Subject / SAN | Purpose |
| :--- | :--- | :--- |
| `root-ca.key`, `root-ca.crt` | `CN=Webfront-Net10 Local Root CA` (`CA:TRUE`) | Dedicated local Root CA trusted by Vault (`tls_client_ca_file` + `auth/cert`) and `.NET 10` (`CustomRootTrust`). |
| `vault-server.key`, `vault-server.crt` | `CN=localhost`, SAN `DNS:localhost,IP:127.0.0.1` (`serverAuth`) | HTTPS/TLS server certificate presented by the Vault `1.21.4` container on port `8200`. |
| `webfront-net10.key`, `webfront-net10.crt`, `webfront-net10.pfx` | `CN=webfront-net10.iis.local` (`clientAuth`) | Authorized client certificate for `Webfront.Net10` (matches `allowed_common_names` in Vault `auth/cert`). |
| `unauthorized-service.key`, `unauthorized-service.crt`, `unauthorized-service.pfx` | `CN=unauthorized-service.iis.local` (`clientAuth`) | Negative-test client certificate signed by the same Root CA but denied by `allowed_common_names`. |

## Regenerating Certificates

Run from the repository root in PowerShell:

```powershell
# Generate missing certificates (idempotent)
.\scripts\generate-certs.ps1

# Force-regenerate all certificates and overwrite existing files
.\scripts\generate-certs.ps1 -Force

# Optional: specify a custom PKCS#12 (.pfx) password (default: "changeit")
.\scripts\generate-certs.ps1 -Force -PfxPassword "your-password"
```

> Note: If you regenerate certificates with `-Force` after Vault has already started, re-run `.\scripts\bootstrap-vault.ps1 -ForceCerts` so the Vault container reloads the new server certificate and updates `auth/cert` with the new Root CA.
