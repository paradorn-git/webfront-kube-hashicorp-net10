# End-to-End Verification Evidence Report (`Webfront.Net10` + HashiCorp Vault `1.21.4`)

**Verification Timestamp (UTC):** `2026-12-19T03:27:19Z` – `2026-12-19T03:27:32Z`  
**Branch:** `feat/e2e-verification-suite`  
**Automated E2E Runner:** [`scripts/verify-e2e.ps1`](../../scripts/verify-e2e.ps1)  
**Overall Result:** **PASS** (`25/25` unit/integration tests, `8/8` PowerShell script syntax checks, `7/7` live E2E scenarios)

---

## 1. Environment & Tooling Versions

| Component | Version / Detail |
|---|---|
| **.NET SDK** | `10.0.201` |
| **ASP.NET Core Runtime** | `Microsoft.AspNetCore.App 10.0.5` (`C:\Program Files\dotnet\shared\Microsoft.AspNetCore.App`) |
| **Docker Engine** | `Docker version 29.10.2, build 57d3ebd` |
| **Vault Server Container** | `webfront-vault` (`hashicorp/vault:1.21.4`), `Vault v1.21.4 (ffe7023c481dc1ea2d8550bbaca8d85f8e611e0b)`, `0.0.0.0:8200->8200/tcp` |
| **Vault Agent Binary (`tools/vault.exe`)** | `Vault v1.21.4 (ffe7023c481dc1ea2d8550bbaca8d85f8e611e0b), built 2026-03-04T17:40:05Z` |
| **IIS Host Role (`W3SVC` / `AspNetCoreModuleV2`)** | **Not installed on this dev machine** (`W3SVC: NotInstalled`, `appcmd.exe: Missing`, `aspnetcorev2.dll: Missing`); validated via `deploy-iis.ps1 -PublishOnly` + `deploy-iis.ps1 -DryRun` |

---

## 2. Pre-Verification Checks

### 2.1 PowerShell AST Syntax Check (`scripts/*.ps1`)
Command:
```powershell
$errors = @(); Get-ChildItem -Path .\scripts\*.ps1 | ForEach-Object { $parseErrors = $null; [System.Management.Automation.Language.Parser]::ParseFile($_.FullName, [ref]$null, [ref]$parseErrors) | Out-Null; if ($parseErrors.Count -gt 0) { $errors += "$($_.Name): $($parseErrors | Out-String)" } else { Write-Host "OK: $($_.Name)" } }; if ($errors.Count -gt 0) { throw ($errors -join "`n") }
```
Output:
```text
OK: bootstrap-vault.ps1
OK: deploy-iis.ps1
OK: generate-certs.ps1
OK: install-vault-agent.ps1
OK: register-vault-agent-service.ps1
OK: start-vault-agent.ps1
OK: unseal-vault.ps1
OK: verify-e2e.ps1
```

### 2.2 .NET Unit & Integration Test Suite (`dotnet test`)
Command:
```powershell
dotnet test Webfront.Net10.slnx --verbosity normal
```
Output Summary:
```text
Test Run Successful.
Total tests: 25
     Passed: 25
 Total time: 1.5460 Seconds

Build succeeded.
    0 Warning(s)
    0 Error(s)
```

---

## 3. Live End-to-End Suite Summary (`scripts/verify-e2e.ps1`)

Command:
```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\verify-e2e.ps1
```

Summary Table:
```text
Scenario                                              Status DurationMs Notes
--------                                              ------ ---------- -----
Scenario 1: Local Dev Mode                            PASS          859 mode=Local, authStatus=LocalDev, directVaultApiCalled=False
Scenario 2: Vault 1.21.4 Bootstrap & Auth/Cert        PASS         2526 Vault 1.21.4 healthy/unsealed; KV v2 seeded; auth/cert 200 vs 400 verified
Scenario 3: Mode 1 (Vault Agent) PASS                 PASS         2067 mode=VaultAgent, authStatus=Pass, directVaultApiCalled=False
Scenario 4: Mode 1 (Vault Agent) FAIL / FALLBACK      PASS          719 mode=VaultAgent, authStatus=Fail, fallback=empty, directVaultApiCalled=False
Scenario 5: Mode 2 (Direct mTLS) PASS + Live UI POST  PASS         1619 authStatus=Pass, steps=6, POST Authorized=PASS, POST Unauthorized=FAIL
Scenario 6: Mode 2 (Direct mTLS) FAIL / FALLBACK      PASS         1400 Case 6A (HTTP 400) & Case 6B (missing cert 'not found') safely fell back to empty
Scenario 7: IIS Framework-Dependent Publish & Dry-Run PASS         3333 Framework-dependent publish (no coreclr.dll) & deploy-iis.ps1 -DryRun passed

E2E verification PASSED (7/7 scenarios).
```

---

## 4. Captured Scenario Outputs (Secrets & Tokens Redacted)

### Build Step
```text
Building solution in Release mode (-warnaserror)...
Release build succeeded: D:\Github\Webfront-Net10\src\Webfront.Net10\bin\Release\net10.0\Webfront.Net10.dll
```

### Scenario 1 — Local Dev Mode (`ASPNETCORE_ENVIRONMENT=Development`, `Vault__Mode=Local`)
- **Assertions:** `GET /api/status` HTTP 200, `GET /` HTTP 200 (`[Local Dev]` rendered), `mode == "Local"`, `authStatus == "LocalDev"`, `baselineSecretMessage == ""`, `directVaultApiCalled == false`.
- **Captured `/api/status`:**
```json
{"environmentName":"Development","mode":"Local","certSource":"File","vaultAddress":"https://localhost:8200","baselineSecretMessage":"","effectiveSecretMessage":"[Local Dev] Loaded from appsettings.Development.json (No Vault Required)","effectiveSecretSource":"appsettings.Development.json","authStatus":"LocalDev","directVaultApiCalled":false,"startupTraceSteps":[{"stepName":"Mode Resolution","status":"Pass","durationMs":0,"detail":"Operating mode is Local (Environment='Development'). Zero Vault API calls will be made.","timestampUtc":"2026-12-19T03:27:19.6693288+00:00"},{"stepName":"Local Configuration","status":"Pass","durationMs":0,"detail":"Local secret loaded from configuration (Source='appsettings.Development.json').","timestampUtc":"2026-12-19T03:27:19.6693791+00:00"},{"stepName":"Result / Fallback","status":"LocalDev","durationMs":0,"detail":"Running in Local Dev mode without Docker or Vault.","timestampUtc":"2026-12-19T03:27:19.6693792+00:00"}],"agentFileInfo":null}
```

### Scenario 2 — Vault `1.21.4` Bootstrap & `auth/cert` Verification
- **Assertions:** `bootstrap-vault.ps1` exited `0`, Vault healthy/unsealed (`1.21.4`), KV v2 secret seeded, authorized client cert (`CN=webfront-net10.iis.local`) returned HTTP `200`, unauthorized client cert (`CN=unauthorized-service.iis.local`) rejected with HTTP `400`.
- **Captured CLI Output:**
```text
Root CA already exists; reusing existing root-ca.crt / root-ca.key.
Vault server cert already exists; skipping.
Authorized client cert (webfront-net10) already exists; skipping.
Unauthorized client cert (unauthorized-service) already exists; skipping.
Verifying PKCS#12 (.pfx) bundles...
PKI generation and verification completed successfully under: D:\Github\Webfront-Net10\certs
Starting HashiCorp Vault 1.21.4 container via Docker Compose...
Vault health endpoint reachable (HTTP 200).
Vault is already initialized.
Vault is already unsealed (version: 1.21.4).
KV secrets engine already enabled at 'secret/'.
Writing initial secret at 'secret/webfront-net10'...
Writing Vault policy 'webfront-net10-read'...
Success! Uploaded policy: webfront-net10-read
'auth/cert' authentication method is already enabled.
Configuring 'auth/cert/certs/webfront-net10' (Root CA + allowed_common_names=webfront-net10.iis.local)...
Success! Data written to: auth/cert/certs/webfront-net10
[Bootstrap Check] Testing authorized mTLS login (CN=webfront-net10.iis.local)...
[Bootstrap Check] Authorized mTLS login PASSED (HTTP 200; policies: [default, webfront-net10-read]; token redacted).
[Bootstrap Check] KV v2 read PASSED (VaultSecretMessage='Secret from HashiCorp Vault 1.21.4 (mTLS Auth Passed!)', SecretSource='HashiCorp Vault 1.21.4 KV v2', ServiceIdentity='webfront-net10.iis.local').
[Negative Test] Testing unauthorized mTLS login (CN=unauthorized-service.iis.local)...
[Negative Test] Unauthorized mTLS login REJECTED as expected (HTTP 400).
Vault bootstrap and verification completed successfully.
```

### Scenario 3 — Mode 1 (Vault Agent) PASS
- **Assertions:** `start-vault-agent.ps1 -CertType Authorized -RunOnce` exited `0`, `vault/agent/appsettings.vault.json` created, `GET /api/status` & `GET /` returned HTTP `200` with `mode == "VaultAgent"`, `authStatus == "Pass"`, `baselineSecretMessage == ""`, `effectiveSecretMessage == "Secret from HashiCorp Vault 1.21.4 (mTLS Auth Passed!)"`, `directVaultApiCalled == false`.
- **Captured Vault Agent Output:**
```text
Rendered runtime Vault Agent config: 'D:\Github\Webfront-Net10\vault\agent\vault-agent.runtime.hcl' (CertType=Authorized, RunOnce=True).
Running Vault Agent in -RunOnce mode (timeout: 20s, CertType: Authorized)...
Vault Agent -RunOnce succeeded (CertType=Authorized, ExitCode=0).
Rendered output: 'D:\Github\Webfront-Net10\vault\agent\appsettings.vault.json'
AppSettings.VaultSecretMessage: 'Secret from HashiCorp Vault 1.21.4 (mTLS Auth Passed!)'
```
- **Captured `/api/status`:**
```json
{"environmentName":"Production","mode":"VaultAgent","certSource":"File","vaultAddress":"https://localhost:8200","baselineSecretMessage":"","effectiveSecretMessage":"Secret from HashiCorp Vault 1.21.4 (mTLS Auth Passed!)","effectiveSecretSource":"HashiCorp Vault 1.21.4 KV v2","authStatus":"Pass","directVaultApiCalled":false,"startupTraceSteps":[{"stepName":"Mode Resolution","status":"Pass","durationMs":0,"detail":"Operating mode is VaultAgent. Application reads rendered JSON file and makes zero Vault API calls.","timestampUtc":"2026-12-19T03:27:24.3226893+00:00"},{"stepName":"Vault Agent File Inspection","status":"Pass","durationMs":0,"detail":"Vault Agent file valid at 'D:\\Github\\Webfront-Net10\\vault\\agent\\appsettings.vault.json' (LastModifiedUtc=2026-12-19T03:27:24.1029605+00:00, HasSecretMessage=True).","timestampUtc":"2026-12-19T03:27:24.3227513+00:00"},{"stepName":"Result / Fallback","status":"Pass","durationMs":0,"detail":"Vault Agent rendered secret loaded into IConfiguration (reloadOnChange=true).","timestampUtc":"2026-12-19T03:27:24.3227515+00:00"}],"agentFileInfo":{"exists":true,"resolvedPath":"D:\\Github\\Webfront-Net10\\vault\\agent\\appsettings.vault.json","lastModifiedUtc":"2026-12-19T03:27:24.1029605+00:00","isValidJson":true,"hasSecretMessage":true,"secretSource":"HashiCorp Vault 1.21.4 KV v2","serviceIdentity":"webfront-net10.iis.local","renderedBy":"HashiCorp Vault Agent 1.21.4","detail":"Vault Agent file valid at 'D:\\Github\\Webfront-Net10\\vault\\agent\\appsettings.vault.json' (LastModifiedUtc=2026-12-19T03:27:24.1029605+00:00, HasSecretMessage=True)."}}
```

### Scenario 4 — Mode 1 (Vault Agent) FAIL / FALLBACK
- **Assertions:** Removed `vault/agent/appsettings.vault.json`, started Webfront in `Production` (`VaultAgent`), confirmed HTTP `200` (no crash), `authStatus == "Fail"`, `effectiveSecretMessage == ""`, `directVaultApiCalled == false`, HTML contains `Fallback to appsettings.json`.
- **Captured `/api/status`:**
```json
{"environmentName":"Production","mode":"VaultAgent","certSource":"File","vaultAddress":"https://localhost:8200","baselineSecretMessage":"","effectiveSecretMessage":"","effectiveSecretSource":"","authStatus":"Fail","directVaultApiCalled":false,"startupTraceSteps":[{"stepName":"Mode Resolution","status":"Pass","durationMs":0,"detail":"Operating mode is VaultAgent. Application reads rendered JSON file and makes zero Vault API calls.","timestampUtc":"2026-12-19T03:27:25.0496992+00:00"},{"stepName":"Vault Agent File Inspection","status":"Fail","durationMs":0,"detail":"Vault Agent rendered file not found at 'D:\\Github\\Webfront-Net10\\vault\\agent\\appsettings.vault.json'.","timestampUtc":"2026-12-19T03:27:25.0497563+00:00"},{"stepName":"Result / Fallback","status":"Fail","durationMs":0,"detail":"Vault Agent rendered secret unavailable; retaining empty baseline secret (\"\") from appsettings.json.","timestampUtc":"2026-12-19T03:27:25.0497565+00:00"}],"agentFileInfo":{"exists":false,"resolvedPath":"D:\\Github\\Webfront-Net10\\vault\\agent\\appsettings.vault.json","lastModifiedUtc":null,"isValidJson":false,"hasSecretMessage":false,"secretSource":null,"serviceIdentity":null,"renderedBy":null,"detail":"Vault Agent rendered file not found at 'D:\\Github\\Webfront-Net10\\vault\\agent\\appsettings.vault.json'."}}
```

### Scenario 5 — Mode 2 (Direct mTLS) PASS + Live UI POST Handlers
- **Assertions:**
  - Startup `GET /api/status` returned HTTP `200` with `mode == "DirectMtls"`, `authStatus == "Pass"`, `baselineSecretMessage == ""`, `effectiveSecretMessage == "Secret from HashiCorp Vault 1.21.4 (mTLS Auth Passed!)"`, `directVaultApiCalled == true`, and `6` `startupTraceSteps` (`>= 4`).
  - `GET /` returned `__RequestVerificationToken`.
  - `POST /?handler=TestDirectAuthorized` returned HTTP `200` with `PASS` and `Secret from HashiCorp Vault 1.21.4 (mTLS Auth Passed!)`.
  - `POST /?handler=TestDirectUnauthorized` returned HTTP `200` with `FAIL` and `Fallback to appsettings.json`.
- **Captured `/api/status`:**
```json
{"environmentName":"Production","mode":"DirectMtls","certSource":"File","vaultAddress":"https://localhost:8200","baselineSecretMessage":"","effectiveSecretMessage":"Secret from HashiCorp Vault 1.21.4 (mTLS Auth Passed!)","effectiveSecretSource":"HashiCorp Vault 1.21.4 KV v2","authStatus":"Pass","directVaultApiCalled":true,"startupTraceSteps":[{"stepName":"Client Certificate Load","status":"Pass","durationMs":20,"detail":"Authorized Client Certificate (.pfx) loaded from 'D:\\Github\\Webfront-Net10\\certs\\webfront-net10.pfx' (Subject='CN=webfront-net10.iis.local', Thumbprint=0B3B808DC2D30BA5CEC3FF9BC90517B3AF96CB87, HasPrivateKey=True).","timestampUtc":"2026-12-19T03:27:25.7951295+00:00"},{"stepName":"Root CA Load","status":"Pass","durationMs":0,"detail":"Root CA loaded from 'D:\\Github\\Webfront-Net10\\certs\\root-ca.crt' (Subject='CN=Webfront-Net10 Local Root CA', Thumbprint=E1EF0A860548F455FBC11A5B8B74874B18318E43).","timestampUtc":"2026-12-19T03:27:25.7958773+00:00"},{"stepName":"CA Pinning","status":"Pass","durationMs":0,"detail":"CA pinning verified against Root CA 'CN=Webfront-Net10 Local Root CA' (Thumbprint=E1EF0A860548F455FBC11A5B8B74874B18318E43).","timestampUtc":"2026-12-19T03:27:26.0157435+00:00"},{"stepName":"mTLS Auth Login","status":"Pass","durationMs":218,"detail":"POST /v1/auth/cert/login succeeded (HTTP 200; client_token=[REDACTED]; policies=[default, webfront-net10-read]).","timestampUtc":"2026-12-19T03:27:26.0165876+00:00"},{"stepName":"KV v2 Secret Read","status":"Pass","durationMs":49,"detail":"GET /v1/secret/data/webfront-net10 succeeded (HTTP 200; SecretSource='HashiCorp Vault 1.21.4 KV v2').","timestampUtc":"2026-12-19T03:27:26.0670966+00:00"},{"stepName":"Result / Fallback","status":"Pass","durationMs":0,"detail":"Secret retrieved from HashiCorp Vault via Direct mTLS.","timestampUtc":"2026-12-19T03:27:26.0671064+00:00"}],"agentFileInfo":null}
```

### Scenario 6 — Mode 2 (Direct mTLS) FAIL / FALLBACK
- **Case 6A (Unauthorized cert `unauthorized-service.pfx`):** HTTP `200`, `authStatus == "Fail"`, `effectiveSecretMessage == ""`, startup trace includes `POST /v1/auth/cert/login returned HTTP 400 (Bad Request). Vault errors: [failed to match all constraints for this login certificate]`.
```json
{"environmentName":"Production","mode":"DirectMtls","certSource":"File","vaultAddress":"https://localhost:8200","baselineSecretMessage":"","effectiveSecretMessage":"","effectiveSecretSource":"","authStatus":"Fail","directVaultApiCalled":true,"startupTraceSteps":[{"stepName":"Client Certificate Load","status":"Pass","durationMs":18,"detail":"Authorized Client Certificate (.pfx) loaded from 'D:\\Github\\Webfront-Net10\\certs\\unauthorized-service.pfx' (Subject='CN=unauthorized-service.iis.local', Thumbprint=76657C48DF6F724CDD048472BAC73D03A1531C4B, HasPrivateKey=True).","timestampUtc":"2026-12-19T03:27:27.4131427+00:00"},{"stepName":"Root CA Load","status":"Pass","durationMs":0,"detail":"Root CA loaded from 'D:\\Github\\Webfront-Net10\\certs\\root-ca.crt' (Subject='CN=Webfront-Net10 Local Root CA', Thumbprint=E1EF0A860548F455FBC11A5B8B74874B18318E43).","timestampUtc":"2026-12-19T03:27:27.413788+00:00"},{"stepName":"CA Pinning","status":"Pass","durationMs":0,"detail":"CA pinning verified against Root CA 'CN=Webfront-Net10 Local Root CA' (Thumbprint=E1EF0A860548F455FBC11A5B8B74874B18318E43).","timestampUtc":"2026-12-19T03:27:27.5087507+00:00"},{"stepName":"mTLS Auth Login","status":"Fail","durationMs":93,"detail":"POST /v1/auth/cert/login returned HTTP 400 (Bad Request). Vault errors: [failed to match all constraints for this login certificate]","timestampUtc":"2026-12-19T03:27:27.5113167+00:00"},{"stepName":"Result / Fallback","status":"Fail","durationMs":0,"detail":"Vault mTLS login rejected; falling back to empty baseline secret (\"\").","timestampUtc":"2026-12-19T03:27:27.5113171+00:00"}],"agentFileInfo":null}
```
- **Case 6B (Missing cert `nonexistent.pfx`):** HTTP `200` (no crash), `authStatus == "Fail"`, `effectiveSecretMessage == ""`, startup trace includes `Authorized Client Certificate (.pfx) file was not found at 'D:\Github\Webfront-Net10\certs\nonexistent.pfx'.`.
```json
{"environmentName":"Production","mode":"DirectMtls","certSource":"File","vaultAddress":"https://localhost:8200","baselineSecretMessage":"","effectiveSecretMessage":"","effectiveSecretSource":"","authStatus":"Fail","directVaultApiCalled":false,"startupTraceSteps":[{"stepName":"Client Certificate Load","status":"Fail","durationMs":0,"detail":"Authorized Client Certificate (.pfx) file was not found at 'D:\\Github\\Webfront-Net10\\certs\\nonexistent.pfx'.","timestampUtc":"2026-12-19T03:27:28.0853652+00:00"},{"stepName":"Result / Fallback","status":"Fail","durationMs":0,"detail":"Client certificate load failed; falling back to empty baseline secret (\"\").","timestampUtc":"2026-12-19T03:27:28.0854995+00:00"}],"agentFileInfo":null}
```

### Scenario 7 — IIS Framework-Dependent Publish & Deploy Dry-Run
- **IIS Host Note:** On this development workstation, the Windows IIS role (`W3SVC`), `appcmd.exe`, and `AspNetCoreModuleV2` (`C:\Program Files\IIS\Asp.Net Core Module\V2\aspnetcorev2.dll`) are **not installed**, while the `.NET 10 Hosting Runtime` (`Microsoft.AspNetCore.App 10.0.5`) is installed. Therefore, IIS deployment readiness was verified via `-PublishOnly` and `-DryRun` against temporary directory `.\out\e2e-iis-publish` (subsequently removed in cleanup).
- **Captured CLI Output:**
```text
=== Framework-Dependent Publish Verification ===
[PASS] Webfront.Net10.dll : D:\Github\Webfront-Net10\out\e2e-iis-publish\Webfront.Net10.dll
[PASS] web.config         : D:\Github\Webfront-Net10\out\e2e-iis-publish\web.config (AspNetCoreModuleV2, inprocess)
[PASS] appsettings.json   : D:\Github\Webfront-Net10\out\e2e-iis-publish\appsettings.json
[PASS] coreclr.dll absent : Confirmed framework-dependent output (D:\Github\Webfront-Net10\out\e2e-iis-publish\coreclr.dll)

PublishOnly completed successfully.
=== IIS & AspNetCoreModuleV2 Prerequisite Report ===
[WARN] Administrator Elevation    : Not elevated (required for live IIS deploy)
[FAIL] IIS Service (W3SVC)        : NotInstalled
[FAIL] IIS appcmd.exe             : Missing (C:\WINDOWS\System32\inetsrv\appcmd.exe)
[WARN] IIS PS Modules             : NotAvailable
[FAIL] AspNetCoreModuleV2 DLL     : Missing (C:\Program Files\IIS\Asp.Net Core Module\V2\aspnetcorev2.dll)
[INFO] applicationHost.config     : Missing (C:\WINDOWS\System32\inetsrv\config\applicationHost.config)
[PASS] .NET 10 Hosting Runtime    : Microsoft.AspNetCore.App 10.0.5 [C:\Program Files\dotnet\shared\Microsoft.AspNetCore.App]
[PASS] Publish Path               : D:\Github\Webfront-Net10\out\e2e-iis-publish (ArtifactsReady=True)
[PASS] Certs Path                 : D:\Github\Webfront-Net10\certs (Exists=True)
[PASS] Vault JSON Dir             : D:\Github\Webfront-Net10\vault\agent (Exists=True, Mode=VaultAgent)
...
[DRY-RUN] Completed without modifying IIS or the filesystem.
```

---

## 5. Process & Workspace Cleanup Verification

- Verified `Get-CimInstance Win32_Process -Filter "Name='dotnet.exe' OR Name='vault.exe'"` returned **0** lingering processes after `verify-e2e.ps1` exited.
- Verified temporary publish directory `.\out\e2e-iis-publish` was removed.
- Verified no Vault tokens, private keys, or `.pfx` passwords are exposed in logs or this report.
