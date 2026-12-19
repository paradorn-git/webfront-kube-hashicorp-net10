# Windows IIS Deployment & Operations Guide — Mode 1 (`VaultAgent` + PEM)

This guide documents how to publish, configure, secure, verify, and troubleshoot **Webfront.Net10** on **Windows IIS (`:8085`)** using **Mode 1: HashiCorp Vault Agent + PEM `.crt`/`.key`**, **framework-dependent deployment**, **`AspNetCoreModuleV2` (`inprocess`)**, and **least-privilege NTFS ACLs**.

---

## 1. Prerequisites

### 1.1 Windows IIS Role (`W3SVC`)
Install the IIS Web Server role and management tools (elevated PowerShell):

```powershell
# Windows Server
Install-WindowsFeature -Name Web-Server, Web-Mgmt-Tools -IncludeManagementConsole

# Windows 10/11 desktop
Enable-WindowsOptionalFeature -Online -FeatureName IIS-WebServerRole, IIS-WebServer, IIS-CommonHttpFeatures, IIS-HttpErrors, IIS-ApplicationDevelopment, IIS-WebSockets, IIS-ManagementConsole, IIS-ManagementScriptingTools -All
```

Verify IIS core components:
- Service `W3SVC` is present and `Running`.
- `C:\Windows\System32\inetsrv\appcmd.exe` exists.

### 1.2 .NET 10 ASP.NET Core Hosting Bundle (`AspNetCoreModuleV2`)
Because `Webfront.Net10` is published **framework-dependent** (`--no-self-contained`), the target IIS server **must** have the **.NET 10 ASP.NET Core Hosting Bundle** installed:

1. Download and install the **.NET 10 Hosting Bundle**.
2. Restart IIS so `W3SVC` loads the module:
   ```powershell
   net stop was /y
   net start w3svc
   ```
3. Verify `AspNetCoreModuleV2` and runtime installation:
   ```powershell
   Test-Path "$env:ProgramFiles\IIS\Asp.Net Core Module\V2\aspnetcorev2.dll"
   dotnet --list-runtimes | Select-String "Microsoft.AspNetCore.App 10"
   ```

Run a non-destructive prerequisite check without Admin rights:

```powershell
.\scripts\deploy-iis.ps1 -DryRun
```

---

## 2. Framework-Dependent Publish Verification

The project includes `src/Webfront.Net10/web.config` configured for `AspNetCoreModuleV2` (`hostingModel="inprocess"`):

```xml
<aspNetCore processPath="dotnet" arguments=".\Webfront.Net10.dll" stdoutLogEnabled="false" stdoutLogFile=".\logs\stdout" hostingModel="inprocess" />
```

Run a standalone framework-dependent publish and verify its output:

```powershell
.\scripts\deploy-iis.ps1 -PublishOnly -PublishPath .\out\iis-publish
```

Expected checks:
- `Webfront.Net10.dll` **exists**
- `web.config` **exists** and specifies `AspNetCoreModuleV2` + `hostingModel="inprocess"`
- `appsettings.json` **exists**
- `coreclr.dll` **does NOT exist** (proves `--no-self-contained` framework-dependent output)

### IIS Runtime Path Resolution (`appsettings.Production.json`)
In local dev, `appsettings.json` points to `../../vault/agent/appsettings.vault.json`. During live IIS deployment, `scripts/deploy-iis.ps1` generates `appsettings.Production.json` inside `$PublishPath` with the absolute path to `appsettings.vault.json`:

```json
{
  "Vault": {
    "Mode": "VaultAgent",
    "Address": "https://localhost:8200",
    "AgentRenderedFilePath": "<VaultJsonDir>\\appsettings.vault.json"
  }
}
```

> `Vault:Address` is display metadata only — the `.NET 10` application makes **zero** HTTP calls to Vault in Mode 1.

---

## 3. Mode 1 Architecture & Least-Privilege Boundaries

```text
HashiCorp Vault 1.21.4 (Docker :8200)
        ▲
        │ HTTPS + mTLS auth/cert (PEM: webfront-net10.crt + webfront-net10.key)
        │ [Vault Agent reads certs/ — IIS AppPool NEVER accesses certs/]
tools\vault.exe agent (Windows Service / SYSTEM Scheduled Task)
        │
        │ renders atomically
        ▼
vault\agent\appsettings.vault.json
        ▲
        │ NTFS Read-Only (OI)(CI)R via IConfiguration (reloadOnChange: true)
        │
IIS :8085 (Webfront.Net10, AspNetCoreModuleV2 inprocess)
```

---

## 4. Step-by-Step Deployment

### 4.1 Bootstrap Vault Server & Mode 1 PEM Certificates
```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File scripts/bootstrap-vault.ps1
```
Generates `certs\root-ca.{crt,key}`, `certs\vault-server.{crt,key}`, and `certs\webfront-net10.{crt,key}`, starts Vault `1.21.4` via Docker Compose, initializes/unseals Vault, seeds `secret/webfront-net10`, configures `auth/cert/certs/webfront-net10`, and verifies PEM login + KV v2 read.

### 4.2 Install & Register Continuous Vault Agent Windows Service
```powershell
.\scripts\install-vault-agent.ps1

# Preview runtime HCL and service commands without modifying the host
.\scripts\register-vault-agent-service.ps1 -DryRun

# Register and start WebfrontVaultAgent (elevated PowerShell)
.\scripts\register-vault-agent-service.ps1 -StartService
```
Confirm `vault\agent\appsettings.vault.json` is created with `AppSettings.VaultSecretMessage` and `AppSettings.VaultRenderedBy: "HashiCorp Vault Agent 1.21.4"`.

### 4.3 Deploy IIS Site (`:8085`) & NTFS ACLs
Run in elevated PowerShell:

```powershell
.\scripts\deploy-iis.ps1 `
    -SiteName "WebfrontNet10" `
    -AppPoolName "WebfrontNet10Pool" `
    -Port 8085 `
    -PublishPath "C:\inetpub\wwwroot\WebfrontNet10" `
    -VaultJsonDir "D:\Github\Webfront-Net10\vault\agent"
```

This creates/configures:
- AppPool `WebfrontNet10Pool` with `managedRuntimeVersion=""` (**No Managed Code**), `enable32BitAppOnWin64=false`, and `ApplicationPoolIdentity`.
- IIS Site `WebfrontNet10` bound to `http/*:8085:` pointing to `C:\inetpub\wwwroot\WebfrontNet10`.
- Least-privilege NTFS ACLs:
  - `C:\inetpub\wwwroot\WebfrontNet10` → `IIS AppPool\WebfrontNet10Pool:(OI)(CI)RX`
  - `<VaultJsonDir>` → `IIS AppPool\WebfrontNet10Pool:(OI)(CI)R` (**read-only**; never Write/Modify/FullControl).
  - `certs\` is **not** granted to the IIS AppPool identity.

---

## 5. Automated One-Shot Mode 1 IIS Setup (`setup-and-deploy-iis-all.ps1`)

For automated end-to-end setup on Windows IIS:

```powershell
# Non-destructive prerequisite report & execution plan (no Admin required)
.\scripts\setup-and-deploy-iis-all.ps1 -DryRun

# Full idempotent setup, deploy (:8085), and live verification (elevated PowerShell)
.\scripts\setup-and-deploy-iis-all.ps1
```

What it automates:
1. Prerequisite discovery (IIS, Hosting Bundle, `.NET 10` runtime, `tools\vault.exe`, Vault seal status, Mode 1 PEM certs, NSSM / winget).
2. Enables IIS optional Windows features if missing.
3. Installs `Microsoft.DotNet.HostingBundle.10` via `winget` if `aspnetcorev2.dll` is missing and restarts `WAS` & `W3SVC`.
4. Ensures `tools\vault.exe` (`1.21.4`) is installed, Vault is unsealed, and `WebfrontVaultAgent` is running continuously (NSSM Windows Service or `SYSTEM` Scheduled Task fallback), waiting up to 20s for a fresh `appsettings.vault.json`.
5. Deploys `WebfrontNet10-Agent` (`WebfrontNet10AgentPool`) on `:8085` via `scripts/deploy-iis.ps1`.
6. Verifies live `GET /api/status` (`Server: Microsoft-IIS`, `mode: "VaultAgent"`, `authStatus: "Pass"`, `directVaultApiCalled: false`, no `certSource` property), `GET /`, and antiforgery-protected `POST /?handler=InspectAgentFile`.

---

## 6. Verification

Run the Mode 1 E2E verification script against the deployed IIS site:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File scripts/verify-e2e.ps1 `
    -LiveUrl http://localhost:8085 `
    -AgentRenderedFilePath D:\Github\Webfront-Net10\vault\agent\appsettings.vault.json
```

---

## 7. Troubleshooting

| Symptom / Error | Likely Cause | Resolution |
|---|---|---|
| **HTTP Error 500.19 (0x8007000d)** on `web.config` | `AspNetCoreModuleV2` is not registered in IIS | Install the **.NET 10 ASP.NET Core Hosting Bundle** and run `net stop was /y; net start w3svc`. |
| **HTTP Error 500.31** (`Failed to load ASP.NET Core runtime`) | .NET 10 ASP.NET Core Runtime missing | Verify `dotnet --list-runtimes` lists `Microsoft.AspNetCore.App 10.x` and reinstall the Hosting Bundle. |
| **HTTP Error 500.30** (`In-Process Startup Failure`) | App startup exception or wrong `managedRuntimeVersion` | Confirm AppPool has `managedRuntimeVersion=""` (`No Managed Code`) and `enable32BitAppOnWin64=false`. |
| **Dashboard shows `AuthStatus = Fail`** on IIS | `appsettings.vault.json` missing/invalid, `WebfrontVaultAgent` stopped, or AppPool lacks read ACL | Verify `WebfrontVaultAgent` service/task is running, check `appsettings.vault.json` exists and is valid JSON, verify `appsettings.Production.json` `Vault:AgentRenderedFilePath`, and confirm `icacls` grants `IIS AppPool\<PoolName>:(OI)(CI)R` on `<VaultJsonDir>`. |
| **Vault Agent fails to authenticate** | Vault sealed or expired/mismatched PEM certs | Run `.\scripts\unseal-vault.ps1` and check `certs\root-ca.crt`, `certs\webfront-net10.crt`, and `certs\webfront-net10.key`. |
