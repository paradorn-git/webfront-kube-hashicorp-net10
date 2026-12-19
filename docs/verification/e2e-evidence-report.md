# Mode 3 E2E Verification Evidence Report (`Direct mTLS + PKCS#12 .pfx File`)

- **Branch:** `mode2-direct-mtls-pfx` (PR branch: `feat/mode2-pfx-scripts-docs-e2e`)
- **Mode:** Mode 3 — Direct mTLS (`auth/cert`) using PKCS#12 (`.pfx`) files on disk (`CertSource=Pkcs12File`)
- **Security Guarantee:** Least-privilege NTFS Read ACL (`:R`) on `root-ca.crt` and `.pfx` files for `IIS AppPool\<PoolName>`. Zero Windows Certificate Store import, zero Vault Agent, zero Kubernetes.
- **Secret Handling:** Raw Vault tokens and secret values are intentionally redacted/omitted from all logs and evidence.

---

## 1. PowerShell AST Parse Check (`scripts\*.ps1`)

Command:
```powershell
$scripts = Get-ChildItem -Path scripts -Filter *.ps1 | Sort-Object Name; $totalErrors = 0; foreach ($s in $scripts) { $tokens = $null; $errors = $null; [void][System.Management.Automation.Language.Parser]::ParseFile($s.FullName, [ref]$tokens, [ref]$errors); $count = @($errors).Count; $totalErrors += $count; Write-Host ("{0,-35} : {1} parse error(s)" -f $s.Name, $count); foreach ($e in $errors) { Write-Host "  ERROR: $($e.Message) at line $($e.Extent.StartLineNumber)" } }; Write-Host "TOTAL PARSE ERRORS: $totalErrors"
```

Verbatim output (Exit code `0`):
```text
bootstrap-vault.ps1                 : 0 parse error(s)
deploy-iis.ps1                      : 0 parse error(s)
generate-certs.ps1                  : 0 parse error(s)
setup-and-deploy-iis-all.ps1        : 0 parse error(s)
unseal-vault.ps1                    : 0 parse error(s)
verify-e2e.ps1                      : 0 parse error(s)
TOTAL PARSE ERRORS: 0
```

---

## 2. Dead Reference Scan

Command:
```powershell
git grep -n -i -E "VaultAgent|appsettings\.vault\.json|KubernetesAuth|auth/kubernetes|setup-k8s-kind|Cert:\\LocalMachine|WindowsStore|LoadFromWindowsStore|CertThumbprint" -- scripts/ README.md certs/README.md vault/policies/ docs/iis-deployment-guide.md
```

Verbatim output:
```text
scripts/verify-e2e.ps1:416:            'TestDirectWindowsStore',
```

> Explanation: The single match at `scripts/verify-e2e.ps1:416` is an intentional negative assertion verifying that legacy UI copy (`TestDirectWindowsStore`) does **not** appear in the rendered `GET /` HTML. Zero unintended legacy references remain.

---

## 3. IIS Deployment Dry-Runs (Non-Elevated, Read-Only PKI Paths)

### 3.1 `scripts/deploy-iis.ps1 -DryRun`

Command:
```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File scripts/deploy-iis.ps1 -DryRun -CaCertPath D:\Github\Webfront-Net10\certs\root-ca.crt -ClientPfxPath D:\Github\Webfront-Net10\certs\webfront-net10.pfx -UnauthorizedPfxPath D:\Github\Webfront-Net10\certs\unauthorized-service.pfx
```

Verbatim output (Exit code `0`):
```text
=== Mode 3 (Direct mTLS + PKCS#12 .pfx) IIS Prerequisite Report ===
[WARN] Administrator Elevation    : Not elevated (required for live IIS deploy)
[PASS] IIS Service (W3SVC)        : Running
[PASS] IIS appcmd.exe             : C:\WINDOWS\System32\inetsrv\appcmd.exe
[PASS] IIS PS Modules             : IISAdministration, WebAdministration
[PASS] AspNetCoreModuleV2 DLL     : Installed (Version: 20.0.26324.16)
[INFO] applicationHost.config     : AccessDenied (Non-elevated; run as Administrator to inspect)
[PASS] .NET 10 Hosting Runtime    : Microsoft.AspNetCore.App 10.0.5 [C:\Program Files\dotnet\shared\Microsoft.AspNetCore.App]; Microsoft.AspNetCore.App 10.0.16 [C:\Program Files\dotnet\shared\Microsoft.AspNetCore.App]
[INFO] Publish Path               : C:\inetpub\wwwroot\WebfrontNet10 (ArtifactsReady=False)
[PASS] Root CA (root-ca.crt)      : D:\Github\Webfront-Net10\certs\root-ca.crt (Exists=True)
[PASS] Client PFX (Authorized)    : D:\Github\Webfront-Net10\certs\webfront-net10.pfx (Exists=True)
[PASS] Client PFX (Unauthorized)  : D:\Github\Webfront-Net10\certs\unauthorized-service.pfx (Exists=True)

=== [DRY-RUN] Mode 3 (Direct mTLS + PKCS#12 .pfx) IIS Deployment Plan ===
Site Name             : WebfrontNet10
AppPool Name          : WebfrontNet10Pool (Identity: IIS AppPool\WebfrontNet10Pool, No Managed Code, 64-bit)
Binding               : http/*:8086: (http://localhost:8086/)
Publish Path          : C:\inetpub\wwwroot\WebfrontNet10 (ArtifactsReady=False)
Vault Mode            : DirectMtls (CertSource=Pkcs12File)
Vault Address         : https://localhost:8200
CaCertPath            : D:\Github\Webfront-Net10\certs\root-ca.crt
ClientPfxPath         : D:\Github\Webfront-Net10\certs\webfront-net10.pfx
UnauthorizedPfxPath   : D:\Github\Webfront-Net10\certs\unauthorized-service.pfx

--- 4. IIS Production Overrides (C:\inetpub\wwwroot\WebfrontNet10\appsettings.Production.json) ---
{
    "Vault":  {
                  "Mode":  "DirectMtls",
                  "Address":  "https://localhost:8200",
                  "CaCertPath":  "D:\\Github\\Webfront-Net10\\certs\\root-ca.crt",
                  "ClientPfxPath":  "D:\\Github\\Webfront-Net10\\certs\\webfront-net10.pfx",
                  "ClientPfxPassword":  "(redacted)",
                  "UnauthorizedPfxPath":  "D:\\Github\\Webfront-Net10\\certs\\unauthorized-service.pfx",
                  "UnauthorizedPfxPassword":  "(redacted)"
              }
}

--- 5. Least-Privilege NTFS Read ACLs (Files Only — No Write/Modify/FullControl) ---
icacls.exe "C:\inetpub\wwwroot\WebfrontNet10" /grant "IIS AppPool\WebfrontNet10Pool:(OI)(CI)RX"
icacls.exe "D:\Github\Webfront-Net10\certs\root-ca.crt" /grant "IIS AppPool\WebfrontNet10Pool:R"
icacls.exe "D:\Github\Webfront-Net10\certs\webfront-net10.pfx" /grant "IIS AppPool\WebfrontNet10Pool:R"
icacls.exe "D:\Github\Webfront-Net10\certs\unauthorized-service.pfx" /grant "IIS AppPool\WebfrontNet10Pool:R"
# Guardrail: Zero Windows Certificate Store import, zero Vault Agent, zero Kubernetes.
# Guardrail: AppPool identity receives Read (:R) only on root-ca.crt and .pfx files (never on CA/server private keys).

[DRY-RUN] Completed without modifying IIS or the filesystem.
EXIT CODE: 0
```

### 3.2 `scripts/setup-and-deploy-iis-all.ps1 -DryRun`

Command:
```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File scripts/setup-and-deploy-iis-all.ps1 -DryRun -CaCertPath D:\Github\Webfront-Net10\certs\root-ca.crt -ClientPfxPath D:\Github\Webfront-Net10\certs\webfront-net10.pfx -UnauthorizedPfxPath D:\Github\Webfront-Net10\certs\unauthorized-service.pfx
```

Verbatim output (Exit code `0`):
```text
=== Step 1: Mode 3 (Direct mTLS + PKCS#12 .pfx) IIS Prerequisite Report ===
[WARN] Administrator Elevation      : Not elevated (required for live mode)
[PASS] IIS Service (W3SVC)          : Running
[PASS] IIS appcmd.exe               : C:\WINDOWS\System32\inetsrv\appcmd.exe
[PASS] AspNetCoreModuleV2           : Installed (20.0.26324.16)
[PASS] .NET 10 ASP.NET Runtime      : Microsoft.AspNetCore.App 10.0.5 [C:\Program Files\dotnet\shared\Microsoft.AspNetCore.App]; Microsoft.AspNetCore.App 10.0.16 [C:\Program Files\dotnet\shared\Microsoft.AspNetCore.App]
[PASS] Vault Server (https://localhost:8200) : Unsealed: HTTP 200 (CA-pinned)
[PASS] Root CA (root-ca.crt)        : D:\Github\Webfront-Net10\certs\root-ca.crt (Exists=True)
[PASS] Authorized PFX               : D:\Github\Webfront-Net10\certs\webfront-net10.pfx (Exists=True)
[PASS] Unauthorized PFX             : D:\Github\Webfront-Net10\certs\unauthorized-service.pfx (Exists=True)
[INFO] winget.exe                   : C:\Users\Off_o\AppData\Local\Microsoft\WindowsApps\winget.exe

=== [DRY-RUN] Mode 3 IIS Full Setup & Deployment Plan ===

--- Step 2: Ensure IIS Windows Features ---
[SKIP] IIS (W3SVC and appcmd.exe) is already installed.

--- Step 3: Ensure .NET 10 ASP.NET Core Hosting Bundle (AspNetCoreModuleV2) ---
[SKIP] AspNetCoreModuleV2 is already installed at 'C:\Program Files\IIS\Asp.Net Core Module\V2\aspnetcorev2.dll'.

--- Step 4: Deploy Mode 3 IIS Site (DirectMtls + PKCS#12 .pfx File on :8086) ---
.\scripts\deploy-iis.ps1 -SiteName "WebfrontNet10-DirectMtls" -AppPoolName "WebfrontNet10DirectPool" -Port 8086 -PublishPath "C:\inetpub\wwwroot\WebfrontNet10-DirectMtls" -CaCertPath "D:\Github\Webfront-Net10\certs\root-ca.crt" -ClientPfxPath "D:\Github\Webfront-Net10\certs\webfront-net10.pfx" -UnauthorizedPfxPath "D:\Github\Webfront-Net10\certs\unauthorized-service.pfx" -VaultAddress "https://localhost:8200"
# Note: Grants least-privilege NTFS Read (:R) ACLs on root-ca.crt and .pfx files to IIS AppPool\WebfrontNet10DirectPool.
# Guardrail: Zero Windows Certificate Store import, zero Vault Agent, zero Kubernetes.

--- Step 5: Live HTTP & Antiforgery POST Verification ---
GET  http://localhost:8086/api/status                  -> Server~Microsoft-IIS, mode=DirectMtls, certSource=Pkcs12File, authStatus=Pass, directVaultApiCalled=true, non-empty effectiveSecretMessage
GET  http://localhost:8086/                            -> Server~Microsoft-IIS, HTTP 200
POST http://localhost:8086/?handler=TestDirectAuthorized   (with antiforgery token -> Pass)
POST http://localhost:8086/?handler=TestDirectUnauthorized (with antiforgery token -> Fail)
POST http://localhost:8086/?handler=TestDirectNoCert       (with antiforgery token -> Fail)

[DRY-RUN] Completed without modifying IIS, certificates, services, or files.
EXIT CODE: 0
```

---

## 4. Live E2E Verification (`scripts/verify-e2e.ps1`)

Command:
```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File scripts/verify-e2e.ps1 -CaCertPath D:\Github\Webfront-Net10\certs\root-ca.crt -ClientPfxPath D:\Github\Webfront-Net10\certs\webfront-net10.pfx -UnauthorizedPfxPath D:\Github\Webfront-Net10\certs\unauthorized-service.pfx -LivePort 5087
```

Verbatim output (Exit code `0`, Duration `20s`):
```text
========================================================================
Running Check 1: Build (-warnaserror) & Unit/Integration Tests
========================================================================
Build succeeded.
    0 Warning(s)
    0 Error(s)

Time Elapsed 00:00:06.87
Test run for ...\Webfront.Net10.Tests.dll (.NETCoreApp,Version=v10.0)
A total of 1 test files matched the specified pattern.

Passed!  - Failed:     0, Passed:    36, Skipped:     0, Total:    36, Duration: 1 s - Webfront.Net10.Tests.dll (net10.0)
[PASS] Check 1: Build (-warnaserror) & Unit/Integration Tests (10742 ms) - Build 0W/0E; Tests Passed=36, Failed=0, Total=36 (ClearAppEnv=True)

========================================================================
Running Check 2: Vault Health (CA-pinned curl.exe) & Cert Files
========================================================================
Verified cert files exist: root-ca.crt, webfront-net10.pfx, unauthorized-service.pfx
[PASS] Check 2: Vault Health (CA-pinned curl.exe) & Cert Files (78 ms) - All 3 PKI files present; https://localhost:8200/v1/sys/health -> HTTP 200 (CA-pinned curl.exe)

========================================================================
Running Check 3: Live Mode 3 App (:5087) GET + Antiforgery POST
========================================================================
GET /api/status -> mode=DirectMtls, certSource=Pkcs12File, authStatus=Pass, directVaultApiCalled=True, secretPresent=True (redacted), traceSteps=6
GET / -> HTTP 200, Mode 3 copy verified, 0 legacy UI strings found
POST /?handler=TestDirectAuthorized -> HTTP 200, PASS, secret retrieved (value redacted)
POST /?handler=TestDirectUnauthorized -> HTTP 200, FAIL, fallback to empty string ''
POST /?handler=TestDirectNoCert -> HTTP 200, FAIL, fallback to empty string ''
[PASS] Check 3: Live Mode 3 App (:5087) GET + Antiforgery POST (3590 ms) - mode=DirectMtls, certSource=Pkcs12File, authStatus=Pass, POST Auth=PASS/Unauth=FAIL/NoCert=FAIL, 0 listeners after stop

========================================================================
Running Check 4: LocalDev (4A) & UnrecognizedMode (4B) Fail-Safe
========================================================================
4A LocalDev -> mode=Local, certSource=None, authStatus=LocalDev, directVaultApiCalled=False
4B UnrecognizedMode -> mode=InvalidMode99, certSource=Unknown, authStatus=Fail, effectiveSecretMessage='', directVaultApiCalled=False
[PASS] Check 4: LocalDev (4A) & UnrecognizedMode (4B) Fail-Safe (3572 ms) - 4A LocalDev & 4B UnrecognizedMode passed; 0 listeners remaining on :5087

========================================================================
MODE 3 E2E VERIFICATION SUMMARY
========================================================================

Check                                                    Status DurationMs Notes
-----                                                    ------ ---------- -----
Check 1: Build (-warnaserror) & Unit/Integration Tests   PASS        10744 Build 0W/0E; Tests Passed=36, Failed=0, T...
Check 2: Vault Health (CA-pinned curl.exe) & Cert Files  PASS           78 All 3 PKI files present; https://localhos...
Check 3: Live Mode 3 App (:5087) GET + Antiforgery POST  PASS         3590 mode=DirectMtls, certSource=Pkcs12File, a...
Check 4: LocalDev (4A) & UnrecognizedMode (4B) Fail-Safe PASS         3572 4A LocalDev & 4B UnrecognizedMode passed;...

Final listener check on :5087 -> 0 active listener(s)
E2E verification PASSED (4/4 checks, 0 leftover listeners on :5087).
```
