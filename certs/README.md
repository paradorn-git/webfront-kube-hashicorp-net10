# Local PKI Certificates (Git-Ignored)

All private keys and X.509 PEM certificates generated in this folder are **git-ignored** and must never be committed to source control.

## Generated Artifacts (Mode 1 — Vault Agent + PEM)

| File(s) | Subject / SAN | Purpose |
| :--- | :--- | :--- |
| `root-ca.key`, `root-ca.crt` | `CN=Webfront-Net10 Local Root CA` (`CA:TRUE`) | Dedicated local Root CA trusted by Vault Server (`tls_client_ca_file` + `auth/cert`) and Vault Agent (`ca_cert`). |
| `vault-server.key`, `vault-server.crt` | `CN=localhost`, SAN `DNS:localhost,DNS:webfront-vault,DNS:host.docker.internal,IP:127.0.0.1` (`serverAuth`) | HTTPS/TLS server certificate presented by the Vault `1.21.4` container on port `8200`. |
| `webfront-net10.key`, `webfront-net10.crt` | `CN=webfront-net10.iis.local` (`clientAuth`) | Authorized PEM client certificate/key pair used by HashiCorp Vault Agent (`auth/cert`). |

## Regenerating Certificates

Run from the repository root in PowerShell:

```powershell
# Generate missing Mode 1 PEM certificates (idempotent)
.\scripts\generate-certs.ps1

# Force-regenerate all certificates and overwrite existing files
.\scripts\generate-certs.ps1 -Force
```

> Note: If you regenerate certificates with `-Force` after Vault has already started, re-run `.\scripts\bootstrap-vault.ps1 -ForceCerts` so the Vault container reloads the new server certificate and updates `auth/cert` with the new Root CA.
