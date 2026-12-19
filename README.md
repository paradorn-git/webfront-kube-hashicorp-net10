# Webfront (.NET 10 on IIS) + HashiCorp Vault 1.21.4 — Mode 3 (Direct mTLS + PKCS#12 `.pfx` File)

> **Branch Scope:** This branch (`mode2-direct-mtls-pfx`) focuses strictly on **Mode 3: Direct mTLS using PKCS#12 (`.pfx`) files on disk**. The `main` branch holds the full dual-auth reference architecture.

Proof-of-Concept demonstrating direct mutual TLS (`auth/cert`) authentication and KV v2 secret retrieval between an **ASP.NET Core Razor Pages (`.NET 10`)** application hosted on **Windows IIS** and **HashiCorp Vault `1.21.4`** running on **Docker Compose**.

---

## Architecture & Security Principles

- **Direct mTLS with PKCS#12 (`.pfx`) Files:** `Webfront.Net10` loads `root-ca.crt`, `webfront-net10.pfx`, and `unauthorized-service.pfx` directly from disk via `.NET 10` `X509CertificateLoader.LoadPkcs12FromFile`.
- **Least-Privilege NTFS Read ACLs:** On IIS, `IIS AppPool\<PoolName>` is granted **Read-only (`:R`)** access exclusively on `root-ca.crt` and the required `.pfx` files—never Write, Modify, Full Control, or access to CA/server private keys.
- **No Extra Runtime Dependencies:** Zero Windows Certificate Store import, zero Vault Agent sidecar process, and zero Kubernetes runtime dependencies.
- **Native `.NET 10` HTTP & X.509 Stack:** Uses native `HttpClient` (`SocketsHttpHandler`) with `X509ChainTrustMode.CustomRootTrust` Root CA pinning—no third-party Vault SDKs.
- **1 Root CA / 1 Service = 1 Client Cert:**
  - Dedicated local Root CA signs the Vault server cert (`localhost`), the authorized client cert (`CN=webfront-net10.iis.local`), and the unauthorized test client cert (`CN=unauthorized-service.iis.local`).
  - Vault validates client certificates against the trusted Root CA + `allowed_common_names` and binds the least-privilege `webfront-net10-read` policy (`read` on `secret/data/webfront-net10`).
- **Fail-Safe Fallback:** If Vault is unreachable, a certificate is missing/unauthorized, or `Vault:Mode` is unrecognized, the app never crashes—it safely falls back to the empty baseline (`""`) in `appsettings.json` and displays step-by-step diagnostic traces.

### Design References

- **IIS Deployment Guide:** [docs/iis-deployment-guide.md](./docs/iis-deployment-guide.md)
- **E2E Evidence Report:** [docs/verification/e2e-evidence-report.md](./docs/verification/e2e-evidence-report.md)
- **Certificates Guide:** [certs/README.md](./certs/README.md)
- **Product Requirements:** [PRD.md](./PRD.md)
- **Architecture Decision Records (ADRs):** [docs/adr/README.md](./docs/adr/README.md)
  - [ADR-001: Vault `auth/cert` vs Kubernetes API](./docs/adr/ADR-001-vault-auth-cert-over-k8s-api.md)
  - [ADR-002: Operating Modes & Fail-Safe Fallback](./docs/adr/ADR-002-operating-modes-local-agent-direct.md)
  - [ADR-003: Native `.NET 10` HttpClient & `CustomRootTrust` CA Pinning](./docs/adr/ADR-003-native-httpclient-and-ca-pinning.md)
  - [ADR-004: IIS Framework-Dependent Deployment & Least-Privilege NTFS ACLs](./docs/adr/ADR-004-iis-framework-dependent-deployment.md)

---

## Operating Modes in This Branch

| Mode | Configuration | Cert Source | Behavior |
| :--- | :--- | :--- | :--- |
| **Local Dev** | `ASPNETCORE_ENVIRONMENT=Development`, `Vault:Mode=Local` | `None` | Reads `appsettings.Development.json` / user-secrets. No Docker or Vault required. `directVaultApiCalled=false`. |
| **Mode 3 — Direct mTLS (`.pfx`)** | `ASPNETCORE_ENVIRONMENT=Production`, `Vault:Mode=DirectMtls` | `Pkcs12File` | Loads `root-ca.crt` and `.pfx` client certs from disk, calls `POST /v1/auth/cert/login` and `GET /v1/secret/data/webfront-net10`. `directVaultApiCalled=true`. Falls back to `""` on any failure. |
| **Unrecognized Mode** | Any invalid `Vault:Mode` | `Unknown` | Fail-safe: `authStatus=Fail`, `effectiveSecretMessage=""`, `directVaultApiCalled=false`. |

---

## Configuration Keys (`Vault` Section)

| Key | Default (`appsettings.json`) | Purpose |
| :--- | :--- | :--- |
| `Vault:Mode` | `"DirectMtls"` | `"DirectMtls"` or `"Local"` |
| `Vault:Address` | `"https://localhost:8200"` | Vault HTTPS base URL |
| `Vault:CaCertPath` | `"../../certs/root-ca.crt"` | Local Root CA for `CustomRootTrust` server pinning |
| `Vault:ClientPfxPath` | `"../../certs/webfront-net10.pfx"` | Authorized PKCS#12 client bundle (`CN=webfront-net10.iis.local`) |
| `Vault:ClientPfxPassword` | `"changeit"` | Password for authorized `.pfx` |
| `Vault:UnauthorizedPfxPath` | `"../../certs/unauthorized-service.pfx"` | Negative-test PKCS#12 bundle (`CN=unauthorized-service.iis.local`) |
| `Vault:UnauthorizedPfxPassword` | `"changeit"` | Password for unauthorized `.pfx` |

---

## Repository Layout

```text
Webfront-Net10/
├── Webfront.Net10.slnx              # .NET 10 solution file
├── README.md                        # Branch overview & quickstart
├── PRD.md                           # Product Requirements Document
├── certs/                           # (Git-ignored) Root CA, server cert, and .pfx client bundles
├── vault/
│   ├── docker-compose.yml           # HashiCorp Vault 1.21.4 Server (HTTPS + mTLS)
│   ├── config/vault.hcl             # Vault server configuration
│   ├── policies/webfront-net10-read.hcl # Least-privilege KV v2 read policy
│   ├── data/                        # (Git-ignored) Persisted Vault storage
│   └── init/                        # (Git-ignored) Bootstrap unseal keys & root token
├── scripts/
│   ├── generate-certs.ps1           # Generate Root CA, server cert, and client .pfx bundles
│   ├── bootstrap-vault.ps1          # Start/init/unseal Vault, seed KV v2, configure auth/cert
│   ├── unseal-vault.ps1             # Unseal running Vault container
│   ├── deploy-iis.ps1               # Framework-dependent IIS deploy + NTFS Read ACLs on .pfx/CA
│   ├── setup-and-deploy-iis-all.ps1 # End-to-end IIS host setup + Mode 3 deploy + live checks
│   └── verify-e2e.ps1               # Mode 3 E2E verification suite (build, tests, Vault, live HTTP/POST)
├── docs/
│   ├── iis-deployment-guide.md      # Mode 3 Windows IIS deployment & operations guide
│   ├── verification/e2e-evidence-report.md # Verbatim Mode 3 E2E evidence
│   ├── adr/                         # Architecture Decision Records
│   ├── diagrams/                    # Reference architecture diagrams
│   └── work-logs/                   # Governance work logs
├── src/Webfront.Net10/              # .NET 10 Razor Pages diagnostic dashboard
└── tests/Webfront.Net10.Tests/      # Unit & integration test suite
```

---

## Quickstart

### 1. Local Development (No Vault / No Docker)
```powershell
dotnet run --project src/Webfront.Net10/Webfront.Net10.csproj
```

### 2. PKI & Vault `1.21.4` Bootstrap
```powershell
# Generate local Root CA, Vault server cert, and client .pfx bundles
.\scripts\generate-certs.ps1

# Start Vault, initialize/unseal, seed KV v2 secret, configure auth/cert & policy, verify mTLS
.\scripts\bootstrap-vault.ps1
```
After container restarts, unseal with:
```powershell
.\scripts\unseal-vault.ps1
```

### 3. Build, Test & Live Mode 3 E2E Verification
```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File scripts/verify-e2e.ps1 -LivePort 5087
```

### 4. IIS Deployment (Dry-Run & Live)
```powershell
# Non-destructive prerequisite check and plan (no admin required)
powershell -NoProfile -ExecutionPolicy Bypass -File scripts/deploy-iis.ps1 -DryRun

# Full automated IIS setup + Mode 3 deploy + live verification (elevated PowerShell)
.\scripts\setup-and-deploy-iis-all.ps1
```
See [docs/iis-deployment-guide.md](./docs/iis-deployment-guide.md) for full IIS details.
