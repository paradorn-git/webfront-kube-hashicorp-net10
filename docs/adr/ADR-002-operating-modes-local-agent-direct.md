# ADR-002: Hybrid Operating Modes (Local Dev, Vault Agent, Direct mTLS) and Fail-Safe Fallback

- **Status:** Accepted
- **Date:** 2026-12-19

## Context

The `Webfront.Net10` application must support three distinct operational scenarios without code branching or fragile environment hacks:

1. **Local Developer Workflow:** Developers need to run `dotnet run` immediately on a workstation without spinning up Docker Compose, initializing Vault, or generating PKI certificates.
2. **Recommended IIS Production Pattern (Zero Vault Coupling in App):** Operations teams want the application to stay completely decoupled from Vault APIs by delegating mTLS authentication, token renewal, and secret rendering to HashiCorp Vault Agent (`vault.exe` `1.21.4`) running on the Windows host.
3. **Direct Application-to-Vault mTLS Pattern:** Security and diagnostic testing requires verifying direct `.NET 10` mTLS connectivity against Vault—both from file-based `.pfx` + `.crt` credentials and from the Windows Certificate Store (`LocalMachine\My` via Thumbprint)—alongside interactive Pass/Fail testing on the Razor Pages dashboard.

Across all Vault-connected modes, an authentication failure, missing certificate, stopped Vault Agent, or unreachable Vault server must never crash application startup or page rendering.

## Decision

We will implement a unified **three-mode configuration and secret-resolution architecture** driven by `ASPNETCORE_ENVIRONMENT` / `Vault:Mode` with a mandatory **fail-safe fallback** to empty string (`""`) from `appsettings.json`:

1. **Mode 0 — Local Dev (`ASPNETCORE_ENVIRONMENT=Development` or `Vault:Mode=Local`):**
   - Loads baseline configuration from `appsettings.json` (where `AppSettings:VaultSecretMessage` defaults to `""`) overridden by `appsettings.Development.json` or `dotnet user-secrets`.
   - Makes zero network calls to Vault and requires neither Docker nor `vault.exe`.
2. **Mode 1 — Vault Agent (`Vault:Mode=VaultAgent`, Recommended Production Pattern for IIS):**
   - HashiCorp Vault Agent (`vault.exe` `1.21.4`) runs on the Windows host (or as a Windows Service), authenticates to Vault via `auth/cert` over HTTPS/mTLS using the service's client certificate, reads the KV v2 secret, and renders `appsettings.vault.json`.
   - The `.NET 10` application loads `appsettings.vault.json` into `IConfiguration` (`optional: true`, `reloadOnChange: true`) and **never calls Vault HTTP APIs itself**.
   - If the Vault Agent is stopped, lacks a valid certificate, or `appsettings.vault.json` does not exist, `IConfiguration` seamlessly retains the empty baseline value `""` from `appsettings.json`.
3. **Mode 2 — Direct mTLS (`Vault:Mode=DirectMtls`):**
   - The `.NET 10` application uses a native `HttpClient` to execute `POST /v1/auth/cert/login` and `GET /v1/secret/data/...` directly against Vault over HTTPS/mTLS.
   - Supports two configurable certificate sources via configuration:
     - **File-based (default):** `.pfx` client certificate + Root CA `.crt` paths configured in `appsettings.json`.
     - **Windows Certificate Store:** Lookup in `LocalMachine\My` by certificate Thumbprint.
   - Populates startup `IConfiguration` when authentication succeeds and exposes live Pass/Fail testing (authorized cert vs. unauthorized cert) in the Razor Pages UI.
4. **Fail-Safe Fallback Contract:**
   - Startup configuration loading and live diagnostics wrap Vault/file resolution in non-fatal error handling.
   - On any authentication failure, unauthorized certificate (`CN=unauthorized-service.iis.local`), CA mismatch, missing file/thumbprint, or Vault outage, the application remains healthy, keeps/falls back to `""` from `appsettings.json`, sets Auth Status to `Fail`, and records a step-by-step diagnostic trace.

## Consequences

### Positive
- Developers have zero-friction local execution (`dotnet run`) without infrastructure dependencies.
- Production IIS deployments can adopt the recommended Vault Agent sidecar/host pattern with zero Vault SDK or HTTP coupling inside `.NET 10` business logic.
- Mode 2 provides full observability and live verification of both file-based `.pfx` and Windows Store mTLS behaviors.
- Graceful degradation to `""` prevents cascading startup crashes when Vault or Vault Agent is temporarily unavailable or misconfigured.

### Negative / Trade-offs
- Supporting three modes plus two certificate sources increases configuration surface area and requires clear UI reporting of active mode, certificate source, and effective vs. baseline values.
- In Mode 1, secret rotation relies on Vault Agent re-rendering `appsettings.vault.json` and `FileSystemWatcher` (`reloadOnChange: true`) firing reliably under IIS NTFS permissions.

## Alternatives Considered

1. **Direct Vault Integration Only:** Rejected because it couples every `.NET` app to Vault HTTP endpoints and token lifecycle, violating the recommended IIS Vault Agent separation of concerns.
2. **Vault Agent Only:** Rejected because it would prevent demonstrating and diagnostics-tracing native `.NET 10` mTLS (`File` `.pfx` and `WindowsStore` Thumbprint) directly in the POC dashboard.
3. **Fail-Fast (Throw on Missing Secret at Startup):** Rejected because the POC explicitly requires demonstrating graceful fallback to the empty `appsettings.json` baseline (`""`) with diagnostic visibility when authentication fails.

## Alignment with PRD

Directly satisfies the **Operating Modes** and **Webfront (.NET 10 Razor Pages — Hybrid)** sections of [PRD.md](../../PRD.md):
- Supports `Local`, `VaultAgent` (`appsettings.vault.json` + `reloadOnChange: true`), and `DirectMtls` (`File` + `WindowsStore`).
- Preserves empty baseline `AppSettings:VaultSecretMessage = ""` in `appsettings.json`, overrides on auth pass, and safely falls back to `""` on auth fail.
