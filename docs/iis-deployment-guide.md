# Windows IIS Deployment & Operations Guide (`Webfront.Net10`)

This guide documents how to publish, configure, secure, and troubleshoot **Webfront.Net10** on **Windows IIS** using **Framework-dependent deployment**, **`AspNetCoreModuleV2` (`inprocess`)**, and **least-privilege NTFS / Certificate Private Key ACLs** as decided in [ADR-004](adr/ADR-004-iis-framework-dependent-deployment.md).

---

## 1. Prerequisites

### 1.1 Windows IIS Role (`W3SVC`)
Install the IIS Web Server role and management tools (elevated PowerShell):

```powershell
Install-WindowsFeature -Name Web-Server, Web-Mgmt-Tools -IncludeManagementConsole
```

On Windows 10/11 desktop hosts, use:

```powershell
Enable-WindowsOptionalFeature -Online -FeatureName IIS-WebServerRole, IIS-WebServer, IIS-ManagementConsole, IIS-ManagementScriptingTools -All
```

Verify IIS core components:
- Service `W3SVC` is present and `Running`.
- `C:\Windows\System32\inetsrv\appcmd.exe` exists.
- PowerShell module `WebAdministration` or `IISAdministration` is available (optional if `appcmd.exe` is used).

### 1.2 .NET 10 ASP.NET Core Hosting Bundle (`AspNetCoreModuleV2`)
Because `Webfront.Net10` is published **framework-dependent** (`--no-self-contained`), the target IIS server **must** have the **.NET 10 ASP.NET Core Hosting Bundle** installed:

1. Download and install the **.NET 10 Hosting Bundle** (includes .NET Runtime, ASP.NET Core Runtime, and `AspNetCoreModuleV2`).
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

You can also run a non-destructive prerequisite check without Admin rights via:

```powershell
.\scripts\deploy-iis.ps1 -DryRun
```

---

## 2. Framework-Dependent Publish Verification

The project includes an explicit `src/Webfront.Net10/web.config` configured for `AspNetCoreModuleV2` (`hostingModel="inprocess"`):

```xml
<aspNetCore processPath="dotnet" arguments=".\Webfront.Net10.dll" stdoutLogEnabled="false" stdoutLogFile=".\logs\stdout" hostingModel="inprocess" />
```

Run a standalone framework-dependent publish and verify its output:

```powershell
.\scripts\deploy-iis.ps1 -PublishOnly -PublishPath .\out\iis-publish
```

Expected verification checks:
- `Webfront.Net10.dll` **exists**
- `web.config` **exists** and specifies `AspNetCoreModuleV2` + `hostingModel="inprocess"`
- `appsettings.json` **exists**
- `coreclr.dll` **does NOT exist** (proves `--no-self-contained` framework-dependent output)

### IIS Runtime Path Resolution (`appsettings.Production.json`)
In local dev (`src/Webfront.Net10`), `appsettings.json` uses relative paths (`../../vault/agent/appsettings.vault.json`, `../../certs/...`). On IIS (e.g., `C:\inetpub\wwwroot\WebfrontNet10`), `../../` would resolve outside the repository. During live deployment, `scripts/deploy-iis.ps1` generates `appsettings.Production.json` inside `$PublishPath` with absolute paths pointing to `$VaultJsonDir` and `$CertsPath` and sets `Vault:Mode`.

---

## 3. Mode 1 on IIS — Vault Agent (`VaultAgent`)

In **Mode 1**, `Webfront.Net10` makes **zero Vault API calls**. Instead, `vault.exe` (`1.21.4`) runs on the Windows host as a Windows Service, authenticates via `auth/cert` mTLS, and renders `appsettings.vault.json`. The IIS app reads that file via `IConfiguration` (`reloadOnChange: true`).

### 3.1 Register & Start Vault Agent Windows Service
1. Ensure Vault Server is initialized/unsealed and certificates exist (`.\scripts\bootstrap-vault.ps1`).
2. Install `tools\vault.exe` (`.\scripts\install-vault-agent.ps1`).
3. Register the continuous Windows Service (elevated PowerShell):
   ```powershell
   .\scripts\register-vault-agent-service.ps1 -CertType Authorized -StartService
   ```
   > Use `-DryRun` first to preview the runtime HCL and `nssm.exe` / `sc.exe` commands.
4. Confirm `vault\agent\appsettings.vault.json` is rendered.

### 3.2 Deploy IIS Site & Least-Privilege NTFS ACLs
Run (elevated PowerShell):

```powershell
.\scripts\deploy-iis.ps1 -VaultMode VaultAgent
```

This creates/configures:
- AppPool `WebfrontNet10Pool` with `managedRuntimeVersion=""` (**No Managed Code**), `enable32BitAppOnWin64=false`, and `ApplicationPoolIdentity`.
- IIS Site `WebfrontNet10` bound to `http/*:8085:` pointing to `C:\inetpub\wwwroot\WebfrontNet10`.
- Least-privilege NTFS ACLs:
  - `C:\inetpub\wwwroot\WebfrontNet10` -> `IIS AppPool\WebfrontNet10Pool:(OI)(CI)RX`
  - `<repoRoot>\certs` -> `IIS AppPool\WebfrontNet10Pool:(OI)(CI)R`
  - `<repoRoot>\vault\agent` -> `IIS AppPool\WebfrontNet10Pool:(OI)(CI)R` (read-only access to `appsettings.vault.json`; **never** granted Write/Modify/FullControl).

### 3.3 Mode 1 Verification on IIS
- **Pass:** Browse `http://localhost:8085/` (or `http://localhost:8085/api/status`) -> `Mode=VaultAgent`, `AuthStatus=Pass`, `DirectVaultApiCalled=false`, and secret value from Vault is displayed.
- **Fail / Fallback:** Stop `WebfrontVaultAgent` service and delete/rename `appsettings.vault.json` (or re-register with `-CertType Unauthorized` after removing the file) -> AppPool keeps running without crashing, displays `AuthStatus=Fail`, and falls back to `""` from `appsettings.json`.

---

## 4. Mode 2 on IIS — Direct mTLS (`DirectMtls`)

In **Mode 2**, `Webfront.Net10` uses native `HttpClient` to call `POST /v1/auth/cert/login` and `GET /v1/secret/data/webfront-net10` directly over HTTPS/mTLS. It supports two certificate sources (`Vault:CertSource`).

### 4.1 Option A: File-Based `.pfx` (`CertSource = "File"`, Default)
1. Deploy in `DirectMtls` mode (elevated PowerShell):
   ```powershell
   .\scripts\deploy-iis.ps1 -VaultMode DirectMtls
   ```
2. Verify `appsettings.Production.json` in `$PublishPath` sets:
   - `Vault:Mode = "DirectMtls"`
   - `Vault:CaCertPath` -> `<CertsPath>\root-ca.crt`
   - `Vault:ClientPfxPath` -> `<CertsPath>\webfront-net10.pfx`
   - `Vault:UnauthorizedPfxPath` -> `<CertsPath>\unauthorized-service.pfx`
3. Verify `IIS AppPool\WebfrontNet10Pool` has **Read-only** `(OI)(CI)R` NTFS access on `$CertsPath`:
   ```powershell
   icacls "<repoRoot>\certs"
   ```
   Ensure no Write/Modify rights are granted to the AppPool identity.

### 4.2 Option B: Windows Certificate Store (`CertSource = "WindowsStore"`)
For production hosts where private keys should reside in the Windows CNG/Crypto store rather than `.pfx` files on disk:

1. **Import the client `.pfx` into `LocalMachine\My` (elevated PowerShell):**
   ```powershell
   $pfxPass = ConvertTo-SecureString -String "changeit" -AsPlainText -Force
   $imported = Import-PfxCertificate `
       -FilePath "<repoRoot>\certs\webfront-net10.pfx" `
       -CertStoreLocation "Cert:\LocalMachine\My" `
       -Password $pfxPass `
       -Exportable:$false
   $imported.Thumbprint
   ```
   > `ClientCertificateLoader` also requires `Vault:CaCertPath` (`root-ca.crt`) to remain readable by `IIS AppPool\WebfrontNet10Pool` for custom Root CA pinning. Optionally also import `root-ca.crt` into `Cert:\LocalMachine\Root`.

2. **Grant Private Key Read ACL to `IIS AppPool\WebfrontNet10Pool`:**
   Because the AppPool runs as the virtual identity `IIS AppPool\WebfrontNet10Pool`, it cannot read a `LocalMachine\My` private key until explicitly granted read access.

   - **Method 1 — GUI (`certlm.msc`):**
     1. Run `certlm.msc` as Administrator.
     2. Expand **Personal** -> **Certificates**.
     3. Right-click the `webfront-net10.iis.local` certificate -> **All Tasks** -> **Manage Private Keys...**.
     4. Click **Add...**, change **Locations** to the local computer name, enter `IIS AppPool\WebfrontNet10Pool`, click **Check Names**, then **OK**.
     5. Grant **Read** permission only (do **not** grant Full Control) and apply.

   - **Method 2 — CLI (`winhttpcertcfg` or `icacls` on key container):**
     ```cmd
     winhttpcertcfg -g -c LOCAL_MACHINE\My -s "webfront-net10.iis.local" -a "IIS AppPool\WebfrontNet10Pool"
     ```
     Or via PowerShell + `icacls` on the CNG/RSA machine key file:
     ```powershell
     $cert = Get-ChildItem Cert:\LocalMachine\My | Where-Object { $_.Thumbprint -eq "<THUMBPRINT>" }
     $rsaKey = [System.Security.Cryptography.X509Certificates.RSACertificateExtensions]::GetRSAPrivateKey($cert)
     $uniqueName = $rsaKey.Key.UniqueName
     $keyPath = Join-Path "$env:ProgramData\Microsoft\Crypto\Keys" $uniqueName
     if (-not (Test-Path $keyPath)) {
         $keyPath = Join-Path "$env:ProgramData\Microsoft\Crypto\RSA\MachineKeys" $uniqueName
     }
     icacls $keyPath /grant "IIS AppPool\WebfrontNet10Pool:R"
     ```

3. **Configure `appsettings.Production.json` (in `$PublishPath`):**
   ```json
   {
     "Vault": {
       "Mode": "DirectMtls",
       "CertSource": "WindowsStore",
       "CertThumbprint": "<THUMBPRINT>",
       "CertStoreLocation": "LocalMachine",
       "CertStoreName": "My",
       "CaCertPath": "D:\\Github\\Webfront-Net10\\certs\\root-ca.crt"
     }
   }
   ```
   Recycle the AppPool (`Restart-WebAppPool -Name WebfrontNet10Pool` or `appcmd recycle apppool /apppool.name:WebfrontNet10Pool`) and verify `http://localhost:8085/`.

---

## 5. `scripts/deploy-iis.ps1` Usage Examples

### 5.1 Publish-Only (CI / Build Validation, No Admin Required)
```powershell
.\scripts\deploy-iis.ps1 -PublishOnly -PublishPath .\out\iis-publish
```

### 5.2 Dry-Run (Prerequisite Report + Exact Command Plan, No Admin Required)
```powershell
.\scripts\deploy-iis.ps1 -DryRun -PublishPath .\out\iis-publish
```

### 5.3 Full Deploy — Mode 1 (`VaultAgent`, Elevated PowerShell)
```powershell
.\scripts\deploy-iis.ps1 `
    -SiteName "WebfrontNet10" `
    -AppPoolName "WebfrontNet10Pool" `
    -Port 8085 `
    -PublishPath "C:\inetpub\wwwroot\WebfrontNet10" `
    -VaultMode VaultAgent
```

### 5.4 Full Deploy — Mode 2 (`DirectMtls`, Elevated PowerShell)
```powershell
.\scripts\deploy-iis.ps1 `
    -SiteName "WebfrontNet10" `
    -AppPoolName "WebfrontNet10Pool" `
    -Port 8085 `
    -PublishPath "C:\inetpub\wwwroot\WebfrontNet10" `
    -VaultMode DirectMtls `
    -CertSource File `
    -CertThumbprint "<THUMBPRINT>" `
    -VaultAddress "https://localhost:8200"
```

> `-CertSource` (`File` | `WindowsStore`, default `File`), `-CertThumbprint` (default `""`), and `-VaultAddress` (default `"https://localhost:8200"`) are optional and written into `appsettings.Production.json` under `Vault`.

---

## 6. Dual-Site Real IIS Setup (`:8085` VaultAgent + `:8086` DirectMtls)

For end-to-end verification on real Windows IIS hosting **both** modes side-by-side (including Windows Certificate Store private key ACLs), use the idempotent orchestrator script `scripts/setup-and-deploy-iis-all.ps1`:

| Site Name | AppPool Name | Port | Physical Path | Mode & Certificate Config |
|---|---|---|---|---|
| `WebfrontNet10-Agent` | `WebfrontNet10AgentPool` | `8085` | `C:\inetpub\wwwroot\WebfrontNet10-Agent` | `VaultAgent` (reads `vault\agent\appsettings.vault.json` rendered continuously by `tools\vault.exe` `1.21.4`) |
| `WebfrontNet10-DirectMtls` | `WebfrontNet10DirectPool` | `8086` | `C:\inetpub\wwwroot\WebfrontNet10-DirectMtls` | `DirectMtls` (`CertSource=File` + `CertThumbprint` populated from `LocalMachine\My` and Read ACL granted to `IIS AppPool\WebfrontNet10DirectPool` so both `.pfx` and **Windows Store** live test buttons work) |

### 6.1 Dry-Run Prerequisite Report & Execution Plan (No Admin Required)
```powershell
.\scripts\setup-and-deploy-iis-all.ps1 -DryRun
```

This safely inspects Administrator elevation, `W3SVC` / `appcmd.exe`, `AspNetCoreModuleV2` (`aspnetcorev2.dll`), `.NET 10` ASP.NET Core runtime, `tools\vault.exe`, Vault Server seal status, `certs\webfront-net10.pfx` + `certs\root-ca.crt`, `LocalMachine\My` / `LocalMachine\Root`, `nssm.exe`, and `winget.exe`, then prints the full 7-step plan without modifying the host.

### 6.2 Full Automated Setup, Deployment & Live Verification (Elevated PowerShell)
Ensure Docker Vault is running and bootstrapped (`docker compose up -d; .\scripts\bootstrap-vault.ps1`), then run in an **Administrator** PowerShell prompt:

```powershell
.\scripts\setup-and-deploy-iis-all.ps1
```

What the script automates idempotently:
1. **Prerequisites check** (requires Administrator elevation in live mode).
2. **IIS features**: installs `IIS-WebServerRole` and management/ASP.NET features via `Enable-WindowsOptionalFeature` if `W3SVC` or `appcmd.exe` is missing.
3. **.NET 10 Hosting Bundle (`AspNetCoreModuleV2`)**: installs `Microsoft.DotNet.HostingBundle.10` via `winget` if `aspnetcorev2.dll` is missing, restarts `WAS` & `W3SVC`, and verifies `aspnetcorev2.dll`.
4. **Continuous Vault Agent (`1.21.4`)**: ensures `tools\vault.exe` is installed and Vault is unsealed, installs/detects `nssm.exe` to register `WebfrontVaultAgent` as a continuous Windows Service (or falls back to a `SYSTEM` Scheduled Task `WebfrontVaultAgent` with `AtStartup`, `RestartCount=3`, `ExecutionTimeLimit=PT0S` if `nssm.exe` is unavailable), and waits up to 20s for a freshly rendered `vault\agent\appsettings.vault.json`.
5. **IIS Site 1 (`:8085`)**: deploys `WebfrontNet10-Agent` (`VaultAgent` mode) via `scripts/deploy-iis.ps1`.
6. **Certificate Store + IIS Site 2 (`:8086`) + Key ACL**: imports `certs\webfront-net10.pfx` (`Password = "changeit"`) into `Cert:\LocalMachine\My` (and `certs\root-ca.crt` into `Cert:\LocalMachine\Root` if missing), deploys `WebfrontNet10-DirectMtls` (`DirectMtls` mode with `CertThumbprint`) via `scripts/deploy-iis.ps1`, and grants Read-only private key ACL (`icacls.exe "<KeyFile>" /grant "IIS AppPool\WebfrontNet10DirectPool:R"`).
7. **Live HTTP & Antiforgery Verification**: verifies `Server: Microsoft-IIS` and `/api/status` JSON on both `:8085` (`VaultAgent`, `Pass`, `directVaultApiCalled=false`) and `:8086` (`DirectMtls`, `Pass`, `directVaultApiCalled=true`), and runs antiforgery-protected POST checks (`InspectAgentFile` on `:8085`; `TestDirectAuthorized`, `TestDirectUnauthorized`, `TestDirectNoCert`, `TestDirectWindowsStore` on `:8086`).

---

## 7. Troubleshooting

| Symptom / Error | Likely Cause | Resolution |
|---|---|---|
| **HTTP Error 500.19 (0x8007000d)** on `web.config` | `AspNetCoreModuleV2` is not registered in IIS `applicationHost.config` | Install the **.NET 10 ASP.NET Core Hosting Bundle** and run `net stop was /y; net start w3svc`. |
| **HTTP Error 500.31** (`Failed to load ASP.NET Core runtime`) | .NET 10 Runtime / ASP.NET Core Runtime not installed on IIS host | Verify `dotnet --list-runtimes` shows `Microsoft.AspNetCore.App 10.x` and reinstall the .NET 10 Hosting Bundle. |
| **HTTP Error 500.30** (`In-Process Startup Failure`) | App startup exception or wrong `managedRuntimeVersion` | Confirm AppPool has `managedRuntimeVersion=""` (`No Managed Code`) and `enable32BitAppOnWin64=false`. Temporarily set `stdoutLogEnabled="true"` in `web.config` (ensure `logs` directory exists and AppPool has write access only to `logs`) to inspect startup output. |
| **VaultAgent mode shows `AuthStatus = Fail`** on IIS | `appsettings.vault.json` missing, `WebfrontVaultAgent` stopped, or AppPool lacks read ACL | Verify `Get-Service WebfrontVaultAgent` is `Running`, confirm `appsettings.vault.json` exists, check `appsettings.Production.json` `AgentRenderedFilePath`, and verify `icacls` grants `IIS AppPool\WebfrontNet10Pool:(OI)(CI)R`. |
| **DirectMtls `File` mode fails with `UnauthorizedAccessException`** | AppPool lacks read permission on `certs` | Re-run `icacls "<CertsPath>" /grant "IIS AppPool\WebfrontNet10Pool:(OI)(CI)R"`. |
| **DirectMtls `WindowsStore` fails with `CryptographicException` / `Keyset does not exist`** | Private key ACL missing for `IIS AppPool\WebfrontNet10Pool` or thumbprint mismatch | Grant **Read** permission on the private key via `certlm.msc` (**Manage Private Keys**) or `winhttpcertcfg` / `icacls`, and verify `CertThumbprint` matches `LocalMachine\My`. |
| **Relative path failure after manual file copy** | Copied `appsettings.json` without IIS overrides | Run `deploy-iis.ps1` (or configure `appsettings.Production.json` with absolute paths for `Vault:AgentRenderedFilePath`, `Vault:CaCertPath`, `Vault:ClientPfxPath`). |
