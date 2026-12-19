# ADR-004: IIS Framework-Dependent Deployment with `AspNetCoreModuleV2` and Least-Privilege NTFS ACLs

- **Status:** Accepted
- **Date:** 2026-12-19

## Context

The `Webfront.Net10` Razor Pages application must be deployed onto Windows IIS and verified in both Mode 1 (Vault Agent) and Mode 2 (Direct mTLS). On IIS, ASP.NET Core applications require clear decisions regarding:
- Deployment packaging (Framework-dependent vs. Self-contained).
- IIS Application Pool runtime configuration and hosting module (`AspNetCoreModuleV2`).
- Filesystem security boundaries so the IIS worker process (`w3wp.exe`) can read the certificates and rendered secret file it needs without exposing private keys or Vault artifacts to overly broad accounts or write access.

## Decision

We will deploy `Webfront.Net10` to IIS using **framework-dependent publishing**, **`AspNetCoreModuleV2` with an isolated `No Managed Code` AppPool**, and **automated least-privilege NTFS ACL provisioning**:

1. **Framework-Dependent Publish:**
   - Publish `Webfront.Net10` as a framework-dependent deployment (`dotnet publish -c Release -o out`) targeting the `.NET 10` Runtime / ASP.NET Core Hosting Bundle (`AspNetCoreModuleV2`) installed on the Windows host.
   - Keeps deployment artifacts small, fast to redeploy during POC iteration, and aligned with standard enterprise IIS patching where the `.NET` runtime is maintained centrally on the server.
2. **IIS Hosting Configuration (`scripts/deploy-iis.ps1`):**
   - Verifies that IIS (`WebAdministration` / `IISAdministration`) and `AspNetCoreModuleV2` are installed before modifying site state.
   - Creates a dedicated Application Pool configured with `managedRuntimeVersion = ""` (**No Managed Code**) so `AspNetCoreModuleV2` hosts the `.NET 10` out-of-process/in-process CoreCLR worker cleanly without loading legacy .NET Framework CLR.
   - Creates/updates the IIS Site pointing to the published output directory.
3. **Least-Privilege NTFS ACLs:**
   - Grants `IIS AppPool\<AppPoolName>` **Read / ReadAndExecute** permissions only to the site folder, the designated `certs` directory (for `.pfx`/`.crt` files needed by Mode 2), and the rendered `appsettings.vault.json` (for Mode 1).
   - Never grants write permissions for the AppPool identity over certificates or Vault Agent rendered secrets, and never grants broad `Everyone` or unprivileged user access to private keys (`.key`, `.pfx`).

## Consequences

### Positive
- Smaller publish footprint and faster deploy cycles compared to self-contained builds.
- Standard enterprise IIS setup using `AspNetCoreModuleV2` and `No Managed Code` AppPool isolation.
- Automated, repeatable `scripts/deploy-iis.ps1` prevents manual IIS misconfiguration and enforces least-privilege NTFS permissions on sensitive certificate and secret files.

### Negative / Trade-offs
- Target Windows/IIS host must have the `.NET 10` ASP.NET Core Hosting Bundle (`AspNetCoreModuleV2`) pre-installed.
- Running `scripts/deploy-iis.ps1` requires elevated Administrator privileges on Windows to manage IIS configuration and NTFS ACLs.

## Alternatives Considered

1. **Self-Contained Deployment (`--self-contained true`):** Rejected because it bundles the entire `.NET` runtime (~100 MB+) into every publish directory and bypasses centralized OS runtime security updates.
2. **Classic `.NET` AppPool (`v4.0` Managed Runtime):** Rejected because ASP.NET Core on `.NET 10` does not execute on the legacy .NET Framework CLR and requires `No Managed Code` with `AspNetCoreModuleV2`.
3. **Running AppPool as `LocalSystem` or Granting `Users` Full Access:** Rejected because running as `LocalSystem` or relaxing NTFS ACLs violates least-privilege security for private keys and rendered secrets.

## Alignment with PRD

Directly implements the **IIS Deployment** and **Goals & Verification Criteria** sections of [PRD.md](../../PRD.md):
- Publishes **Framework-dependent**.
- Automates IIS + `AspNetCoreModuleV2` verification, `No Managed Code` AppPool + Site creation, and least-privilege NTFS ACLs for `certs` and `appsettings.vault.json` in `scripts/deploy-iis.ps1`.
