# Webfront (.NET 10 on IIS) + HashiCorp Vault 1.21.4 POC

Proof-of-Concept demonstrating secure secret integration and mTLS workload authentication between an **ASP.NET Core Razor Pages (`.NET 10`)** web application hosted on **Windows IIS** and **HashiCorp Vault `1.21.4`** running on **Docker Compose**.

This repository implements the production best practice for **non-Kubernetes IIS workloads**: Vault TLS Certificate Authentication (`auth/cert`) using a **1 Root CA / 1 Service = 1 Client Cert** model—keeping the Kubernetes API (`:6443`) completely unexposed while sharing a future-ready KV v2 secret and policy layout.

---

## Architecture & Security Principles

- **Never Expose Kubernetes API (`:6443`) to IIS:** External Windows IIS machines authenticate directly to Vault over HTTPS/mTLS using `auth/cert` instead of `auth/kubernetes`.
- **1 Root CA / 1 Service = 1 Client Cert:**
  - A dedicated local Root CA signs the Vault Server certificate (`localhost`), an authorized service client certificate (`CN=webfront-net10.iis.local`), and an unauthorized test client certificate (`CN=unauthorized-service.iis.local`).
  - Vault validates client certificates against the trusted Root CA + `allowed_common_names` and binds a least-privilege read policy scoped to the service's KV v2 path.
- **Future-Ready for Kubernetes:** When services later move into Kubernetes Pods, `auth/kubernetes` can be enabled on the same Vault instance using the exact same KV v2 secrets and read policies.
- **Native `.NET 10` HTTP & X.509 Stack:** Uses native `HttpClient` (`SocketsHttpHandler`), `X509ChainTrustMode.CustomRootTrust` CA pinning, and `.NET 10` `X509CertificateLoader` APIs without third-party Vault SDKs.
- **Fail-Safe Fallback:** If Vault, Vault Agent, or a valid client certificate is unavailable or unauthorized, the application never crashes—it safely falls back to the empty baseline (`""`) in `appsettings.json` and displays step-by-step diagnostic traces.

### Design References

- **Product Requirements:** [PRD.md](./PRD.md)
- **Architecture Decision Records (ADRs):** [docs/adr/README.md](./docs/adr/README.md)
  - [ADR-001: Vault `auth/cert` vs Kubernetes API](./docs/adr/ADR-001-vault-auth-cert-over-k8s-api.md)
  - [ADR-002: Operating Modes (Local Dev, Vault Agent, Direct mTLS) & Fail-Safe Fallback](./docs/adr/ADR-002-operating-modes-local-agent-direct.md)
  - [ADR-003: Native `.NET 10` HttpClient & `CustomRootTrust` CA Pinning](./docs/adr/ADR-003-native-httpclient-and-ca-pinning.md)
  - [ADR-004: IIS Framework-Dependent Deployment & Least-Privilege NTFS ACLs](./docs/adr/ADR-004-iis-framework-dependent-deployment.md)
- **Architecture Diagram:** [docs/diagrams/webfront-vault-architecture.html](./docs/diagrams/webfront-vault-architecture.html)
- **Data Flow Diagram:** [docs/diagrams/webfront-vault-dataflow.html](./docs/diagrams/webfront-vault-dataflow.html)

---

## Operating Modes

| Mode | Configuration | How Secrets Are Resolved | Auth Fail / Unavailable Behavior |
| :--- | :--- | :--- | :--- |
| **0. Local Dev** | `ASPNETCORE_ENVIRONMENT=Development` or `Vault:Mode=Local` | Reads `appsettings.Development.json` or `dotnet user-secrets`. No Docker or Vault required. | Uses local dev values or falls back to `""` in `appsettings.json`. |
| **1. Vault Agent** *(Recommended Production Pattern)* | `Vault:Mode=VaultAgent` | `vault.exe` (`1.21.4`) authenticates via `auth/cert` over mTLS and renders `appsettings.vault.json`. `.NET 10` loads it via `IConfiguration` (`reloadOnChange: true`) with zero Vault API calls from the app. | Retains `""` from `appsettings.json` if `appsettings.vault.json` is absent or Vault Agent is stopped. |
| **2. Direct mTLS** | `Vault:Mode=DirectMtls` | `.NET 10` uses native `HttpClient` (`CustomRootTrust` CA pinning) to call `POST /v1/auth/cert/login` and `GET /v1/secret/data/...` using either a `.pfx` file or Windows Certificate Store (`LocalMachine\My` thumbprint). | Falls back to `""` from `appsettings.json` and surfaces full HTTP/TLS error traces in the dashboard. |

---

## Planned Repository Layout

```text
Webfront-Net10/
├── AGENTS.md                        # Workspace task governance rules
├── PRD.md                           # Product Requirements Document
├── README.md                        # Project overview & quickstart
├── docs/
│   ├── adr/                         # Architecture Decision Records (ADR-001..004)
│   ├── diagrams/                    # Architecture & dataflow HTML diagrams
│   └── work-logs/                   # Governance work logs
├── certs/                           # (Git-ignored) Generated Root CA, server & client certs
├── vault/
│   ├── docker-compose.yml           # (Planned) HashiCorp Vault 1.21.4 Server (HTTPS + mTLS)
│   ├── config/                      # (Planned) Vault server HCL configuration
│   ├── agent/                       # (Planned) Vault Agent HCL & templates (rendered outputs git-ignored)
│   ├── data/                        # (Git-ignored) Persisted Vault storage
│   └── init/                        # (Git-ignored) Bootstrap unseal keys & root token
├── scripts/                         # (Planned) Bootstrap PKI/Vault, Vault Agent runner & IIS deploy scripts
├── tools/                           # (Git-ignored) Downloaded vault.exe (1.21.4)
└── src/
    └── Webfront.Net10/              # (Planned) .NET 10 Razor Pages Hybrid app + live test dashboard
```

---

## Quickstart (Overview)

> **Note:** Infrastructure scripts and the `.NET 10` application under `vault/`, `scripts/`, and `src/` are tracked in subsequent implementation tasks.

1. **Local Development (No Vault / No Docker):**
   ```powershell
   dotnet run --project src/Webfront.Net10/Webfront.Net10.csproj
   ```
   Uses `appsettings.Development.json` / `dotnet user-secrets` immediately.

2. **Start & Bootstrap HashiCorp Vault `1.21.4` (Docker Compose + PKI + `auth/cert`):**
   - Run the Vault bootstrap script to generate the local Root CA, Vault server cert (`localhost`), authorized client cert (`CN=webfront-net10.iis.local`), and unauthorized client cert (`CN=unauthorized-service.iis.local`).
   - Start Vault `1.21.4` via Docker Compose, initialize/unseal, enable KV v2, and configure `auth/cert` + least-privilege read policy.

3. **Run Mode 1 (Vault Agent) or Mode 2 (Direct mTLS):**
   - **Mode 1:** Launch `vault.exe agent` (`1.21.4`) to render `appsettings.vault.json` and observe live `IConfiguration` reload without app-to-Vault API calls.
   - **Mode 2:** Switch `Vault:Mode` to `DirectMtls` (using File `.pfx` or `LocalMachine\My` thumbprint) and test Pass/Fail scenarios directly in the Razor Pages diagnostic dashboard.

4. **Deploy to Windows IIS (Framework-Dependent):**
   - Publish framework-dependent output to `out/` and run `scripts/deploy-iis.ps1` (elevated PowerShell) to configure `AspNetCoreModuleV2`, a `No Managed Code` AppPool, the IIS Site, and least-privilege NTFS ACLs on `certs` and `appsettings.vault.json`.
