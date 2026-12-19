# Webfront (.NET 10 on IIS) + HashiCorp Vault 1.21.4 — Mode 2 (Direct mTLS + Windows Cert Store)

Proof-of-Concept demonstrating **Mode 2** secret integration and mTLS workload authentication between an **ASP.NET Core Razor Pages (`.NET 10`)** application hosted on **Windows IIS** and **HashiCorp Vault `1.21.4`** running on **Docker Compose** using **Direct mTLS + Windows Certificate Store (`Cert:\LocalMachine\My`)**.

This repository uses the **Subject CN auto-rotation** lookup strategy by default (with optional **Thumbprint** pinning), so **zero `.pfx` files and zero PFX passwords** are ever used by the `.NET 10` runtime.

---

## Architecture & Security Principles

- **Zero `.pfx` Files / Passwords at Runtime:** `.NET 10` loads client certificates exclusively from the Windows Certificate Store (`Cert:\LocalMachine\My` or `CurrentUser\My`) using `Vault:CertSubjectName` (auto-rotation, picks newest valid certificate with `HasPrivateKey=True`) or optional `Vault:CertThumbprint`.
- **1 Root CA / 1 Service = 1 Client Cert:**
  - A dedicated local Root CA signs the Vault Server certificate (`localhost`), an authorized service client certificate (`CN=webfront-net10.iis.local`), and an unauthorized test client certificate (`CN=unauthorized-service.iis.local`).
  - Vault `auth/cert` validates client certificates against the trusted Root CA + `allowed_common_names` and attaches the least-privilege `webfront-net10-read` policy (`secret/data/webfront-net10` read-only).
- **Native `.NET 10` HTTP & X.509 Stack:** Uses native `HttpClient` (`SocketsHttpHandler`), `X509ChainTrustMode.CustomRootTrust` Root CA pinning (`Vault:CaCertPath`), and `.NET 10` `X509CertificateLoader` APIs without third-party Vault SDKs.
- **Fail-Safe Fallback:** If Vault, the Root CA file, or a valid accessible client certificate is unavailable or unauthorized, the application never crashes—it falls back to the empty baseline (`""`) in `appsettings.json` and surfaces step-by-step diagnostic traces.
- **Least-Privilege ACLs:** IIS AppPool identity (`IIS AppPool\WebfrontNet10DirectPool`) receives `RX` on the publish directory, `R` on `root-ca.crt` only (public cert), and `R` on the certificate private key in the Windows machine key store.

---

## Operating Modes

| Mode | Configuration | How Secrets Are Resolved | Auth Fail / Unavailable Behavior |
| :--- | :--- | :--- | :--- |
| **Local Dev** | `ASPNETCORE_ENVIRONMENT=Development` or `Vault:Mode=Local` | Reads `appsettings.Development.json` or `dotnet user-secrets`. No Docker or Vault required. | Uses local dev values or falls back to `""` in `appsettings.json`. |
| **Mode 2: Direct mTLS** | `Vault:Mode=DirectMtls` (default) | `.NET 10` loads client cert from `Cert:\LocalMachine\My` (by `CertSubjectName` or optional `CertThumbprint`), verifies Vault TLS using `CustomRootTrust` (`Vault:CaCertPath`), calls `POST /v1/auth/cert/login`, then reads `GET /v1/secret/data/webfront-net10`. | Falls back to `""` from `appsettings.json` and displays full HTTP/TLS/Store error traces in the dashboard. |

---

## Repository Layout

```text
Webfront-Net10/
├── AGENTS.md                        # Workspace task governance rules
├── README.md                        # Project overview & Mode 2 quickstart
├── Webfront.Net10.slnx              # .NET 10 solution
├── docker-compose.yml               # HashiCorp Vault 1.21.4 Server (HTTPS + mTLS)
├── certs/                           # (Git-ignored) Local Root CA, server cert & transient .pfx import bundles
│   └── README.md
├── vault/
│   ├── config/vault.hcl             # Vault server HCL configuration
│   ├── policies/webfront-net10-read.hcl
│   ├── data/                        # (Git-ignored) Persisted Vault storage
│   └── init/                        # (Git-ignored) Bootstrap unseal keys & root token
├── scripts/
│   ├── generate-certs.ps1           # Generate Root CA, server cert, client certs & transient .pfx for store import
│   ├── bootstrap-vault.ps1          # Start/init/unseal Vault, seed KV v2, configure auth/cert & verify via docker exec
│   ├── unseal-vault.ps1             # Unseal Vault after container restart
│   ├── deploy-iis.ps1               # Publish & deploy Mode 2 IIS site (:8086) with Windows Store config
│   ├── setup-and-deploy-iis-all.ps1 # End-to-end IIS setup, cert import, private key ACL & live verification
│   └── verify-e2e.ps1               # 4-check Mode 2 E2E verification suite
├── docs/
│   ├── iis-deployment-guide.md      # IIS deployment & Windows Cert Store operations guide
│   └── verification/
│       └── e2e-evidence-report.md   # Mode 2 E2E verification evidence
├── src/
│   └── Webfront.Net10/              # .NET 10 Razor Pages app + Direct mTLS diagnostic dashboard
└── tests/
    └── Webfront.Net10.Tests/        # xUnit unit & integration tests
```

---

## Quickstart

1. **Local Development (No Vault / No Docker):**
   ```powershell
   dotnet run --project src/Webfront.Net10/Webfront.Net10.csproj
   ```
   Uses `appsettings.Development.json` / `dotnet user-secrets` immediately (`certSource=None`, `authStatus=LocalDev`, `directVaultApiCalled=false`).

2. **Bootstrap HashiCorp Vault `1.21.4` & PKI (`auth/cert`):**
   ```powershell
   .\scripts\bootstrap-vault.ps1
   ```
   Generates local PKI artifacts (including transient `.pfx` bundles used only for Windows Cert Store import), starts `webfront-vault`, initializes/unseals Vault, seeds `secret/webfront-net10`, configures `webfront-net10-read` and `auth/cert/certs/webfront-net10`, and verifies authorized/unauthorized mTLS via `docker exec webfront-vault`.

3. **Deploy to Windows IIS (Mode 2: Direct mTLS + Windows Cert Store on `:8086`):**
   ```powershell
   # Preview prerequisite checks and deployment plan (no Admin required)
   .\scripts\setup-and-deploy-iis-all.ps1 -DryRun

   # Full automated setup, store import, deploy, private key Read ACL & live verification (elevated PowerShell)
   .\scripts\setup-and-deploy-iis-all.ps1
   ```
   For details on Subject CN auto-rotation vs. Thumbprint pinning and private key ACL management, see [docs/iis-deployment-guide.md](./docs/iis-deployment-guide.md).

4. **Run Mode 2 E2E Verification Suite:**
   ```powershell
   powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\verify-e2e.ps1
   ```
   Or target a running IIS site directly:
   ```powershell
   powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\verify-e2e.ps1 -LiveUrl http://localhost:8086
   ```

---

## Documentation

- **IIS Deployment & Cert Store Guide:** [docs/iis-deployment-guide.md](./docs/iis-deployment-guide.md)
- **PKI & Certificate Notes:** [certs/README.md](./certs/README.md)
- **Mode 2 E2E Evidence Report:** [docs/verification/e2e-evidence-report.md](./docs/verification/e2e-evidence-report.md)
- **Historical Design Records:** [PRD.md](./PRD.md), [docs/adr/README.md](./docs/adr/README.md)
