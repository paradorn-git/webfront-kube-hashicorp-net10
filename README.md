# Webfront (.NET 10 on IIS) + HashiCorp Vault 1.21.4 — Mode 1 (Vault Agent + PEM)

Focused reference implementation of **Mode 1: HashiCorp Vault Agent + PEM (`.crt`/`.key`) → `appsettings.vault.json` → IIS `:8085`** for **ASP.NET Core Razor Pages (`.NET 10`)** hosted on **Windows IIS**, with a safe `Local` development fallback (`""`).

> **Scope:** This branch (`mode1-vault-agent-pem`) streamlines the application, scripts, and documentation exclusively to **Mode 1 (Vault Agent + PEM file)** plus **Local Dev fallback**. Historical ADRs and PRD remain in `docs/adr/` and `PRD.md` for reference.

---

## Architecture & Security Principles

- **Zero Direct Vault Calls from `.NET 10`:** The IIS web app never holds client certificates, private keys, or Vault tokens and makes zero HTTP calls to Vault (`directVaultApiCalled: false`).
- **Vault Agent (`1.21.4`) Sidecar Process:** `tools\vault.exe agent` runs continuously as a Windows Service (via NSSM) or `SYSTEM` Scheduled Task, authenticates to Vault `auth/cert` using PEM `.crt`/`.key` (`CN=webfront-net10.iis.local`), and renders `vault\agent\appsettings.vault.json`.
- **Hot-Reload Configuration:** `Webfront.Net10` reads `appsettings.vault.json` through `IConfiguration` (`reloadOnChange: true`).
- **Least-Privilege NTFS ACLs:** The IIS AppPool (`IIS AppPool\<PoolName>`) is granted **Read-Only** `(OI)(CI)R` access to the Vault Agent rendered directory only — never Write/Modify/FullControl and never access to `certs\*.key`.
- **Fail-Safe Fallback:** If `appsettings.vault.json` is missing, unreadable, or invalid JSON, the app does not crash — it safely retains the empty baseline (`""`) from `appsettings.json`, reports `authStatus: "Fail"`, and surfaces step-by-step diagnostics on `/`.

---

## Operating Modes

| Mode | Configuration | How Secrets Are Resolved | Fail / Unavailable Behavior |
| :--- | :--- | :--- | :--- |
| **Local Dev** | `ASPNETCORE_ENVIRONMENT=Development` or `Vault:Mode=Local` | Reads `appsettings.Development.json` or `dotnet user-secrets`. No Docker or Vault required. | Uses local dev values or falls back to `""` in `appsettings.json`. |
| **Mode 1: Vault Agent** *(Default)* | `Vault:Mode=VaultAgent` | `vault.exe` (`1.21.4`) authenticates via `auth/cert` using PEM `.crt`/`.key` and renders `appsettings.vault.json`. `.NET 10` loads it via `IConfiguration` (`reloadOnChange: true`). | Retains `""` from `appsettings.json` (`authStatus: "Fail"`) with zero Vault API calls. |

---

## Repository Layout

```text
Webfront-Net10/
├── AGENTS.md                        # Workspace task governance rules
├── PRD.md                           # Historical Product Requirements Document
├── README.md                        # Mode 1 overview & quickstart
├── Webfront.Net10.slnx              # .NET 10 solution file
├── docker-compose.yml               # HashiCorp Vault 1.21.4 Server (HTTPS/TLS)
├── certs/                           # (Git-ignored) Root CA, Vault server & client PEM certs
├── vault/
│   ├── config/vault.hcl             # Vault server HCL configuration
│   ├── policies/                    # Least-privilege read policy (webfront-net10-read.hcl)
│   ├── agent/                       # Vault Agent HCL & .ctmpl templates (outputs git-ignored)
│   ├── data/                        # (Git-ignored) Persisted Vault storage
│   └── init/                        # (Git-ignored) Bootstrap unseal keys & root token
├── scripts/
│   ├── generate-certs.ps1           # Generate Root CA, server & Vault Agent PEM .crt/.key
│   ├── bootstrap-vault.ps1          # Start/init/unseal Vault, seed KV v2 & auth/cert role
│   ├── unseal-vault.ps1             # Unseal running Vault container
│   ├── install-vault-agent.ps1      # Download HashiCorp Vault 1.21.4 CLI/Agent binary
│   ├── start-vault-agent.ps1        # Run Vault Agent (-RunOnce or continuous)
│   ├── register-vault-agent-service.ps1 # Register WebfrontVaultAgent Windows Service
│   ├── deploy-iis.ps1               # Publish & deploy Mode 1 IIS site (:8085) + NTFS ACLs
│   ├── setup-and-deploy-iis-all.ps1 # End-to-end automated Mode 1 IIS setup & verification
│   └── verify-e2e.ps1               # Mode 1 build, test, Vault, live app & fail-safe E2E
├── tools/                           # (Git-ignored) Downloaded vault.exe (1.21.4)
├── src/Webfront.Net10/              # .NET 10 Razor Pages Mode 1 status dashboard
├── tests/Webfront.Net10.Tests/      # Unit & integration tests (xUnit)
└── docs/
    ├── adr/                         # Historical Architecture Decision Records
    ├── iis-deployment-guide.md      # Mode 1 IIS deployment & operations guide
    └── verification/
        └── e2e-evidence-report.md   # Captured Mode 1 verification evidence
```

---

## Quickstart

### 1. Local Development (No Vault / No Docker)
```powershell
dotnet run --project src/Webfront.Net10/Webfront.Net10.csproj
```
Uses `appsettings.Development.json` / `dotnet user-secrets` with `Vault:Mode=Local`.

### 2. Build & Test Solution
```powershell
dotnet build Webfront.Net10.slnx -warnaserror
dotnet test Webfront.Net10.slnx --no-build --verbosity minimal
```

### 3. Bootstrap Vault `1.21.4` & Mode 1 PEM Certificates
```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File scripts/bootstrap-vault.ps1
```
Generates the local Root CA, Vault server cert, and Vault Agent PEM client cert/key (`webfront-net10.crt` + `webfront-net10.key`), starts `webfront-vault` via Docker Compose, initializes/unseals Vault, seeds `secret/webfront-net10`, configures `auth/cert/certs/webfront-net10`, and verifies PEM login + KV v2 read.

### 4. Run Vault Agent & Render `appsettings.vault.json`
```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File scripts/install-vault-agent.ps1
powershell -NoProfile -ExecutionPolicy Bypass -File scripts/start-vault-agent.ps1 -RunOnce
```
For continuous background operation on IIS hosts, use `scripts/register-vault-agent-service.ps1 -StartService` (elevated PowerShell).

### 5. Deploy to Windows IIS (`:8085`)
See [docs/iis-deployment-guide.md](./docs/iis-deployment-guide.md) for prerequisites and full deployment instructions:
```powershell
# Non-destructive publish & dry-run (no Admin required)
.\scripts\deploy-iis.ps1 -PublishOnly -PublishPath .\out\iis-publish
.\scripts\deploy-iis.ps1 -DryRun -PublishPath .\out\iis-publish

# Full automated Mode 1 setup, Vault Agent service & IIS :8085 deploy (elevated PowerShell)
.\scripts\setup-and-deploy-iis-all.ps1
```

### 6. Run Mode 1 E2E Verification
```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File scripts/verify-e2e.ps1 `
    -LiveUrl http://localhost:8085 `
    -AgentRenderedFilePath .\vault\agent\appsettings.vault.json
```
See the latest captured output in [docs/verification/e2e-evidence-report.md](./docs/verification/e2e-evidence-report.md).
