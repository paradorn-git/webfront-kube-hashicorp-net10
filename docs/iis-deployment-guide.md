# Windows IIS Deployment & Operations Guide — Mode 3 (Direct mTLS + PKCS#12 `.pfx` File)

This guide documents how to publish, configure, secure, and troubleshoot **Webfront.Net10** on **Windows IIS** in **Mode 3 (`DirectMtls` + PKCS#12 `.pfx` files on disk)** using **Framework-dependent deployment**, **`AspNetCoreModuleV2` (`inprocess`)**, and **least-privilege NTFS Read ACLs** ([ADR-004](adr/ADR-004-iis-framework-dependent-deployment.md)).

> **Mode 3 Guarantee:** Zero Windows Certificate Store import, zero Vault Agent sidecar process, and zero Kubernetes dependencies.

---

## 1. Prerequisites

### 1.1 Windows IIS Role (`W3SVC`)
Install the IIS Web Server role and management tools (elevated PowerShell):

```powershell
# Windows Server
Install-WindowsFeature -Name Web-Server, Web-Mgmt-Tools -IncludeManagementConsole

# Windows 10 / 11
Enable-WindowsOptionalFeature -Online -FeatureName IIS-WebServerRole, IIS-WebServer, IIS-CommonHttpFeatures, IIS-HttpErrors, IIS-ApplicationDevelopment, IIS-WebSockets, IIS-ManagementConsole, IIS-ManagementScriptingTools -All
```

Verify IIS components:
- Service `W3SVC` is present and `Running`.
- `C:\Windows\System32\inetsrv\appcmd.exe` exists.

### 1.2 .NET 10 ASP.NET Core Hosting Bundle (`AspNetCoreModuleV2`)
Because `Webfront.Net10` is published **framework-dependent** (`--no-self-contained`), the IIS server must have the **.NET 10 ASP.NET Core Hosting Bundle** installed:

1. Install `Microsoft.DotNet.HostingBundle.10`.
2. Restart IIS so `W3SVC` loads the module:
   ```powershell
   net stop was /y
   net start w3svc
   ```
3. Verify installation:
   ```powershell
   Test-Path "$env:ProgramFiles\IIS\Asp.Net Core Module\V2\aspnetcorev2.dll"
   dotnet --list-runtimes | Select-String "Microsoft.AspNetCore.App 10"
   ```

Run a non-destructive prerequisite check without Administrator rights:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File scripts/deploy-iis.ps1 -DryRun
```

---

## 2. Framework-Dependent Publish Verification

`src/Webfront.Net10/web.config` configures `AspNetCoreModuleV2` with `hostingModel="inprocess"`:

```xml
<aspNetCore processPath="dotnet" arguments=".\Webfront.Net10.dll" stdoutLogEnabled="false" stdoutLogFile=".\logs\stdout" hostingModel="inprocess" />
```

Validate framework-dependent publishing (no admin required):

```powershell
.\scripts\deploy-iis.ps1 -PublishOnly -PublishPath .\out\iis-publish
```

Verified outputs:
- `Webfront.Net10.dll` exists.
- `web.config` exists and contains `AspNetCoreModuleV2` + `hostingModel="inprocess"`.
- `appsettings.json` exists.
- `coreclr.dll` does **not** exist (`--no-self-contained`).

---

## 3. Mode 3 Architecture on IIS (`DirectMtls` + PKCS#12 `.pfx` File)

During live deployment, `scripts/deploy-iis.ps1` writes `appsettings.Production.json` inside `$PublishPath` with absolute paths so IIS never depends on relative `../../` resolution:

```json
{
  "Vault": {
    "Mode": "DirectMtls",
    "Address": "https://localhost:8200",
    "CaCertPath": "D:\\Github\\Webfront-Net10\\certs\\root-ca.crt",
    "ClientPfxPath": "D:\\Github\\Webfront-Net10\\certs\\webfront-net10.pfx",
    "ClientPfxPassword": "<from -ClientPfxPassword>",
    "UnauthorizedPfxPath": "D:\\Github\\Webfront-Net10\\certs\\unauthorized-service.pfx",
    "UnauthorizedPfxPassword": "<from -UnauthorizedPfxPassword>"
  }
}
```

### Least-Privilege NTFS ACLs
`scripts/deploy-iis.ps1` applies permissions scoped to `IIS AppPool\<AppPoolName>`:

| Target | Permission | Purpose |
| :--- | :--- | :--- |
| `<PublishPath>` | `(OI)(CI)RX` | Read & Execute published binaries and static assets |
| `<CaCertPath>` (`root-ca.crt`) | `:R` (Read-only) | Pin Vault server TLS chain via `CustomRootTrust` |
| `<ClientPfxPath>` (`webfront-net10.pfx`) | `:R` (Read-only) | Present authorized mTLS client certificate (`CN=webfront-net10.iis.local`) |
| `<UnauthorizedPfxPath>` (`unauthorized-service.pfx`) | `:R` (Read-only) | Support negative-test dashboard action (`CN=unauthorized-service.iis.local`) |

**Security Guardrails:**
- `IIS AppPool\<AppPoolName>` is **never** granted Write, Modify, or Full Control on any certificate file.
- `IIS AppPool\<AppPoolName>` is **never** granted access to `root-ca.key` or `vault-server.key`.
- No certificates or private keys are imported into the Windows Certificate Store.
- In production deployments where negative UI testing is not required, omit or replace `-UnauthorizedPfxPath` with an empty/disabled path so only the authorized bundle is readable by the AppPool.

---

## 4. `scripts/deploy-iis.ps1` Usage Examples

### 4.1 Dry-Run with Explicit PKI Paths (No Admin Required)
```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File scripts/deploy-iis.ps1 `
    -DryRun `
    -CaCertPath D:\Github\Webfront-Net10\certs\root-ca.crt `
    -ClientPfxPath D:\Github\Webfront-Net10\certs\webfront-net10.pfx `
    -UnauthorizedPfxPath D:\Github\Webfront-Net10\certs\unauthorized-service.pfx
```

### 4.2 Live Deploy (Elevated PowerShell)
```powershell
.\scripts\deploy-iis.ps1 `
    -SiteName "WebfrontNet10" `
    -AppPoolName "WebfrontNet10Pool" `
    -Port 8086 `
    -PublishPath "C:\inetpub\wwwroot\WebfrontNet10" `
    -VaultAddress "https://localhost:8200" `
    -CaCertPath "D:\Github\Webfront-Net10\certs\root-ca.crt" `
    -ClientPfxPath "D:\Github\Webfront-Net10\certs\webfront-net10.pfx" `
    -UnauthorizedPfxPath "D:\Github\Webfront-Net10\certs\unauthorized-service.pfx"
```

---

## 5. Automated Host Setup & Deployment (`scripts/setup-and-deploy-iis-all.ps1`)

`scripts/setup-and-deploy-iis-all.ps1` automates end-to-end Mode 3 IIS provisioning:

1. **Prerequisite discovery:** Checks elevation, `W3SVC`, `appcmd.exe`, `AspNetCoreModuleV2`, `.NET 10` ASP.NET Core runtime, CA-pinned Vault `/v1/sys/health` (via `curl.exe`), and the three PKI files (`root-ca.crt`, `webfront-net10.pfx`, `unauthorized-service.pfx`).
2. **IIS role features:** Enables missing IIS features via `Enable-WindowsOptionalFeature`.
3. **.NET 10 Hosting Bundle:** Installs `Microsoft.DotNet.HostingBundle.10` via `winget` if `aspnetcorev2.dll` is absent, then restarts `WAS`/`W3SVC`.
4. **Mode 3 site deploy:** Invokes `scripts/deploy-iis.ps1` to publish, configure the `No Managed Code` 64-bit AppPool, write `appsettings.Production.json`, and apply least-privilege NTFS `:R` ACLs on `root-ca.crt` and `.pfx` files.
5. **Live verification:** Verifies `Server: Microsoft-IIS`, `GET /api/status` (`mode=DirectMtls`, `certSource=Pkcs12File`, `authStatus=Pass`, `directVaultApiCalled=true`), `GET /` (`HTTP 200`), and antiforgery-protected POST tests (`TestDirectAuthorized` = `PASS`, `TestDirectUnauthorized` = `FAIL`, `TestDirectNoCert` = `FAIL`).

### Dry-Run (No Admin Required)
```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File scripts/setup-and-deploy-iis-all.ps1 `
    -DryRun `
    -CaCertPath D:\Github\Webfront-Net10\certs\root-ca.crt `
    -ClientPfxPath D:\Github\Webfront-Net10\certs\webfront-net10.pfx `
    -UnauthorizedPfxPath D:\Github\Webfront-Net10\certs\unauthorized-service.pfx
```

### Live Run (Elevated PowerShell)
```powershell
.\scripts\setup-and-deploy-iis-all.ps1
```

---

## 6. Verification & Post-Deploy Checks

1. Verify NTFS ACLs on the three files (confirm only `(R)` for `IIS AppPool\<AppPoolName>`):
   ```powershell
   icacls D:\Github\Webfront-Net10\certs\root-ca.crt
   icacls D:\Github\Webfront-Net10\certs\webfront-net10.pfx
   icacls D:\Github\Webfront-Net10\certs\unauthorized-service.pfx
   ```
2. Check status endpoint:
   ```powershell
   Invoke-RestMethod http://localhost:8086/api/status | Select-Object mode, certSource, authStatus, directVaultApiCalled
   ```
   Expected: `mode=DirectMtls`, `certSource=Pkcs12File`, `authStatus=Pass`, `directVaultApiCalled=True`.
3. Open `http://localhost:8086/` and test the three dashboard buttons (`Test Direct mTLS (Authorized .pfx)` -> `PASS`, `Test Direct mTLS (Unauthorized .pfx)` -> `FAIL`, `Test Direct mTLS (No Client Cert)` -> `FAIL`).

---

## 7. Troubleshooting

| Symptom / Error | Likely Cause | Resolution |
| :--- | :--- | :--- |
| **HTTP Error 500.19 (0x8007000d)** | `AspNetCoreModuleV2` not registered | Install `.NET 10 ASP.NET Core Hosting Bundle` and run `net stop was /y; net start w3svc`. |
| **HTTP Error 500.31** | `.NET 10` ASP.NET Core runtime missing | Verify `dotnet --list-runtimes` includes `Microsoft.AspNetCore.App 10.x`. |
| **HTTP Error 500.30** | In-process startup error or wrong AppPool runtime | Confirm `managedRuntimeVersion=""` (`No Managed Code`) and `enable32BitAppOnWin64=false`. |
| **`UnauthorizedAccessException` loading `.pfx` or `root-ca.crt`** | AppPool lacks NTFS Read ACL on certificate file(s) | Re-run `icacls "<file>" /grant "IIS AppPool\<AppPoolName>:R"` for each required file. |
| **`CryptographicException` loading `.pfx`** | Wrong password or corrupt PKCS#12 file | Confirm `ClientPfxPassword` / `UnauthorizedPfxPassword` matches the password passed to `generate-certs.ps1`. |
| **Vault login fails with HTTP 400** | Client cert CN mismatch or CA mismatch | Confirm Vault is initialized with `.\scripts\bootstrap-vault.ps1` and `auth/cert/certs/webfront-net10` trusts `root-ca.crt` with `allowed_common_names="webfront-net10.iis.local"`. |
| **Relative path error after manual copy** | Missing `appsettings.Production.json` overrides | Re-deploy using `scripts/deploy-iis.ps1` so absolute paths are generated. |
