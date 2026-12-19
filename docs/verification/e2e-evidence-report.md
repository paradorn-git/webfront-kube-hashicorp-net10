# Mode 2 E2E Verification Evidence Report (`Direct mTLS + Windows Cert Store`)

**Branch:** `feat/mode2-store-scripts-docs-e2e` (base: `mode2-direct-mtls-certstore`)  
**Automated E2E Runner:** [`scripts/verify-e2e.ps1`](../../scripts/verify-e2e.ps1)  
**Target Architecture:** **Mode 2 — Direct mTLS + Windows Certificate Store (`Cert:\LocalMachine\My`)** with Subject CN auto-rotation (`CN=webfront-net10.iis.local`) and optional Thumbprint lookup (zero `.pfx` files / PFX passwords at runtime, zero Vault Agent, zero K8s).  
**Execution Context:** Non-elevated user `DESKTOP-LKF184C\Off_o` (`IsAdmin=False`) against live `webfront-vault` (`1.21.4`) and isolated temporary worktree app on `http://127.0.0.1:5086`.  
**Overall Result:** **3/4 Checks PASS, 1 Check FAIL (Expected non-elevated Private Key ACL denial on `LocalMachine\My`; fail-safe `""` & `TestDirectNoCert=FAIL` verified)**.

---

## 1. Environment Summary

| Component | Version / Status |
| :--- | :--- |
| **Vault Server (`webfront-vault`)** | `hashicorp/vault:1.21.4`, initialized & unsealed (`CA-pinned GET https://localhost:8200/v1/sys/health -> HTTP 200`) |
| **Root CA** | `D:\Github\Webfront-Net10\certs\root-ca.crt` (`Thumbprint=E1EF0A860548F455FBC11A5B8B74874B18318E43`) |
| **Windows Store Client Cert** | `Cert:\LocalMachine\My` — `CN=webfront-net10.iis.local` (`Thumbprint=0B3B808DC2D30BA5CEC3FF9BC90517B3AF96CB87`, `HasPrivateKey=True`, `NotAfterUtc=2029-03-23 02:53:38Z`) |
| **IIS Role (`W3SVC` / `AspNetCoreModuleV2`)** | Installed (`W3SVC: Running`, `appcmd.exe` present, `aspnetcorev2.dll` `20.0.26324.16`, `Microsoft.AspNetCore.App 10.0.5` & `10.0.16`) |
| **Current Shell Elevation** | `Elevated=False` (`DESKTOP-LKF184C\Off_o`) — Read ACL on `LocalMachine\My` private key not granted to this non-elevated user; ACLs intentionally **not** modified |

---

## 2. Verification Checks

### 2.1 PowerShell AST Syntax Check (`scripts/*.ps1`)
All 6 remaining PowerShell scripts passed `[System.Management.Automation.Language.Parser]::ParseFile(...)` with `0` parse errors:

```text
AST OK: bootstrap-vault.ps1
AST OK: deploy-iis.ps1
AST OK: generate-certs.ps1
AST OK: setup-and-deploy-iis-all.ps1
AST OK: unseal-vault.ps1
AST OK: verify-e2e.ps1
```

### 2.2 Dry-Run Verification (`deploy-iis.ps1 -DryRun` & `setup-and-deploy-iis-all.ps1 -DryRun`)
Both exited `0` without modifying IIS, certificates, or ACLs:
- `deploy-iis.ps1 -DryRun -CaCertPath D:\Github\Webfront-Net10\certs\root-ca.crt` -> Exit `0`
  - Confirmed `Mode=DirectMtls`, `CertStoreLocation=LocalMachine`, `CertStoreName=My`, `CertSubjectName=webfront-net10.iis.local`, `CertThumbprint=""` (Subject CN auto-rotation), zero `.pfx` / PFX password runtime settings, and Read-only ACL on public `root-ca.crt` only.
- `setup-and-deploy-iis-all.ps1 -DryRun -CaCertPath D:\Github\Webfront-Net10\certs\root-ca.crt` -> Exit `0`
  - Confirmed `Vault Server (webfront-vault): Unsealed (Version=1.21.4)`, `LocalMachine\My` cert found (`Thumbprint=0B3B808DC2D30BA5CEC3FF9BC90517B3AF96CB87`), `LocalMachine\Root CA: Present=True`, and single-site Mode 2 plan on `:8086` (zero Mode 1 `:8085`, Vault Agent, or K8s steps).

### 2.3 Live Mode 2 E2E Run (`scripts/verify-e2e.ps1`)
Command executed against an isolated temporary worktree app (`--no-launch-profile --urls http://127.0.0.1:5086`, `ASPNETCORE_ENVIRONMENT=Production`, `Vault__Mode=DirectMtls`, `Vault__CaCertPath=D:\Github\Webfront-Net10\certs\root-ca.crt`, `Vault__CertStoreLocation=LocalMachine`, `Vault__CertStoreName=My`, `Vault__CertSubjectName=webfront-net10.iis.local`):

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File scripts/verify-e2e.ps1 -LiveUrl http://127.0.0.1:5086 -CaCertPath D:\Github\Webfront-Net10\certs\root-ca.crt
```

Exact captured output (secrets redacted):

```text
========================================================================
Running Check 1: Build & Test (-warnaserror, ClearAppEnv)
========================================================================
Build succeeded.
    0 Warning(s)
    0 Error(s)

Time Elapsed 00:00:01.57
Passed!  - Failed:     0, Passed:    41, Skipped:     0, Total:    41, Duration: 864 ms - Webfront.Net10.Tests.dll (net10.0)
[PASS] Check 1: Build & Test (-warnaserror, ClearAppEnv) (4255 ms) - Build 0W/0E; Tests 41/41 Passed (ClearAppEnv)

========================================================================
Running Check 2: Vault Health & Windows Cert Store
========================================================================
CA-pinned GET https://localhost:8200/v1/sys/health -> HTTP 200
Store cert found: Subject='CN=webfront-net10.iis.local', Thumbprint=0B3B808DC2D30BA5CEC3FF9BC90517B3AF96CB87, HasPrivateKey=True, NotAfterUtc=2029-03-23 02:53:38Z
[INFO] Current user cannot read private key directly in PowerShell (Exception calling "GetRSAPrivateKey" with "1" argument(s): "Invalid provider type specified.").
[PASS] Check 2: Vault Health & Windows Cert Store (238 ms) - Vault HTTP 200 (CA-pinned); Store=LocalMachine\My Thumbprint=0B3B808DC2D30BA5CEC3FF9BC90517B3AF96CB87 (Elevated=False, PrivateKeyRead=Denied(...))

========================================================================
Running Check 3: Live Mode 2 Windows Store App
========================================================================
Verifying live Mode 2 endpoint at 'http://127.0.0.1:5086'...
Captured /api/status (redacted): env=Production, mode=DirectMtls, certSource=WindowsStore, authStatus=Fail, directVaultApiCalled=True, secretLen=0, hasAgentFileInfo=False, traceSteps=4
[OK] POST TestDirectNoCert -> HTTP 200, FAIL (fallback to empty baseline verified)
Startup trace details: Client Certificate Load: Pass - Loaded certificate from Windows Store LocalMachine\My by Subject CN (Subject='CN=webfront-net10.iis.local', Thumbprint=0B3B808DC2D30BA5CEC3FF9BC90517B3AF96CB87, NotAfterUtc=2029-03-23 02:53:38 UTC, HasPrivateKey=True). | Root CA Load: Pass - Root CA loaded from 'D:\Github\Webfront-Net10\certs\root-ca.crt' (Subject='CN=Webfront-Net10 Local Root CA', Thumbprint=E1EF0A860548F455FBC11A5B8B74874B18318E43). | mTLS Auth Login: Fail - POST /v1/auth/cert/login failed: HttpRequestException: The SSL connection could not be established, see inner exception. -> AuthenticationException: Authentication failed, see inner exception. -> Win32Exception: The credentials supplied to the package were not recognized | Result / Fallback: Fail - Vault mTLS request failed; falling back to empty baseline secret ("").
[FAIL] Check 3: Live Mode 2 Windows Store App (309 ms) - Private Key ACL required: app safely fell back to empty secret ('') and POST TestDirectNoCert=FAIL passed, but Windows Store authStatus=Fail. Grant Read ACL on Cert:\LocalMachine\My private key (or run elevated / target live IIS :8086).

========================================================================
Running Check 4: Local Dev & Fail-Safe Verification
========================================================================
Case 4A (Local Dev): env=Development, mode=Local, certSource=None, authStatus=LocalDev, directVaultApiCalled=False, secretLen=72, hasAgentFileInfo=False, traceSteps=3
Case 4B (Missing Cert): env=Production, mode=DirectMtls, certSource=WindowsStore, authStatus=Fail, directVaultApiCalled=False, secretLen=0, hasAgentFileInfo=False, traceSteps=2
Case 4C (Unrecognized Mode): env=Production, mode=UnrecognizedMode, certSource=Unknown, authStatus=Fail, directVaultApiCalled=False, secretLen=0, hasAgentFileInfo=False, traceSteps=2
[PASS] Check 4: Local Dev & Fail-Safe Verification (1865 ms) - 4A LocalDev=OK, 4B MissingCert=Fail(''), 4C UnrecognizedMode=Fail('')

========================================================================
MODE 2 E2E VERIFICATION SUMMARY (Direct mTLS + Windows Cert Store)
========================================================================

Check                                             Status DurationMs Notes
-----                                             ------ ---------- -----
Check 1: Build & Test (-warnaserror, ClearAppEnv) PASS         4258 Build 0W/0E; Tests 41/41 Passed (ClearAppEnv)
Check 2: Vault Health & Windows Cert Store        PASS          239 Vault HTTP 200 (CA-pinned); Store=LocalMachine\My ...
Check 3: Live Mode 2 Windows Store App            FAIL          309 Private Key ACL required: app safely fell back to ...
Check 4: Local Dev & Fail-Safe Verification       PASS         1866 4A LocalDev=OK, 4B MissingCert=Fail(''), 4C Unrec...

Mode 2 E2E verification FAILED (1 failed, 4/4 executed).
verify-e2e.ps1 ExitCode: 1
Leftover listeners on :5086: 0
```

---

## 3. Root Cause & Key Findings

1. **Private Key ACL Denial (Non-Elevated User):**
   - `Client Certificate Load` **PASSED** via Subject CN (`CN=webfront-net10.iis.local` -> `Thumbprint=0B3B808DC2D30BA5CEC3FF9BC90517B3AF96CB87`, `HasPrivateKey=True`).
   - `Root CA Load` **PASSED** (`D:\Github\Webfront-Net10\certs\root-ca.crt`).
   - Schannel TLS handshake failed with `Win32Exception: The credentials supplied to the package were not recognized` because the non-elevated user `DESKTOP-LKF184C\Off_o` does not have Read ACL on the `LocalMachine\My` private key container. (ACLs on `LocalMachine\My` were intentionally not modified during this task.)
   - **Fail-safe verified:** Application returned HTTP `200`, `authStatus=Fail`, `secretLen=0` (`""`), `hasAgentFileInfo=False`, and `POST TestDirectNoCert` rendered `FAIL` with fallback text.
   - To pass Check 3 live against IIS, run elevated `.\scripts\setup-and-deploy-iis-all.ps1` (which grants `Read` ACL to `IIS AppPool\WebfrontNet10DirectPool`) and then execute `.\scripts\verify-e2e.ps1 -LiveUrl http://localhost:8086`.
2. **PowerShell 5.1 Host CA-Pinned Health Check:**
   - Using a PowerShell scriptblock in `HttpClientHandler.ServerCertificateCustomValidationCallback` failed in Windows PowerShell 5.1 (no runspace on background TLS thread). Switching `Invoke-CaPinnedVaultHealthCheck` to `curl.exe --silent --show-error --ssl-no-revoke --cacert ...` succeeded with `HTTP 200` on Windows Schannel.

---

## 4. Cleanup Verification

- Verified `Leftover listeners on :5086: 0` after the temporary process terminated in `finally`.
- Verified live `webfront-vault`, `D:\Github\Webfront-Net10\certs\`, `D:\Github\Webfront-Net10\vault\init\`, `Cert:\LocalMachine\My`, and live IIS sites (`:8085`, `:8086`) were untouched.
- Verified zero Vault tokens, private keys, `.pfx` passwords, or secret values appear in this report.
