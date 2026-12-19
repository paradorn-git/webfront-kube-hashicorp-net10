# End-to-End Verification Evidence Report — Mode 1 (`VaultAgent` + PEM)

**Verification Date (UTC):** `2026-12-19`  
**Branch:** `feat/mode1-scripts-docs-e2e` (base: `mode1-vault-agent-pem`)  
**Automated E2E Runner:** [`scripts/verify-e2e.ps1`](../../scripts/verify-e2e.ps1)  
**Overall Result:** **PASS** (`9/9` PowerShell AST syntax checks, `0` warnings / `0` errors build, `17/17` unit/integration tests, `4/4` Mode 1 E2E checks)

---

## 1. Environment & Tooling Summary

| Component | Detail |
|---|---|
| **Architecture Scope** | Mode 1 — Vault Agent + PEM `.crt`/`.key` → `appsettings.vault.json` → IIS `:8085` (plus `Local` dev fallback `""`) |
| **ASP.NET Core Runtime** | `Microsoft.AspNetCore.App 10.0.5`, `Microsoft.AspNetCore.App 10.0.16` |
| **IIS Host Role (`W3SVC` / `AspNetCoreModuleV2`)** | `W3SVC: Running`, `appcmd.exe` present, `aspnetcorev2.dll` (`20.0.26324.16`) installed (non-elevated run; validated via `-DryRun` without altering live IIS `:8085`) |
| **Vault Server Container** | `webfront-vault` (`hashicorp/vault:1.21.4`), `0.0.0.0:8200->8200/tcp`, initialized & unsealed |
| **Live Rendered Secret File** | `D:\Github\Webfront-Net10\vault\agent\appsettings.vault.json` (read-only validated; never modified or deleted) |

---

## 2. Pre-Verification Checks

### 2.1 PowerShell AST Syntax Check (`scripts/*.ps1`)
Command:
```powershell
$errors = @(); Get-ChildItem -Path .\scripts\*.ps1 | Sort-Object Name | ForEach-Object { $parseErrors = $null; [System.Management.Automation.Language.Parser]::ParseFile($_.FullName, [ref]$null, [ref]$parseErrors) | Out-Null; if ($parseErrors.Count -gt 0) { $errors += "$($_.Name): $($parseErrors | Out-String)" } else { Write-Host "OK: $($_.Name) (0 parse errors)" } }
```
Output (all `9/9` remaining scripts):
```text
OK: bootstrap-vault.ps1 (0 parse errors)
OK: deploy-iis.ps1 (0 parse errors)
OK: generate-certs.ps1 (0 parse errors)
OK: install-vault-agent.ps1 (0 parse errors)
OK: register-vault-agent-service.ps1 (0 parse errors)
OK: setup-and-deploy-iis-all.ps1 (0 parse errors)
OK: start-vault-agent.ps1 (0 parse errors)
OK: unseal-vault.ps1 (0 parse errors)
OK: verify-e2e.ps1 (0 parse errors)
```
*(After editing `scripts/verify-e2e.ps1` to isolate `dotnet test` env vars, re-ran AST parser check: `AST OK: verify-e2e.ps1 (0 parse errors)`.)*

### 2.2 Solution Build & Tests
Commands:
```powershell
dotnet build Webfront.Net10.slnx -warnaserror
dotnet test Webfront.Net10.slnx --no-build --verbosity minimal
```
Result:
```text
Build succeeded.
    0 Warning(s)
    0 Error(s)

Passed!  - Failed:     0, Passed:    17, Skipped:     0, Total:    17, Duration: 1 s - Webfront.Net10.Tests.dll (net10.0)
```

### 2.3 IIS Deployment Dry-Run Validation
Commands:
```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File scripts/deploy-iis.ps1 -DryRun -PublishPath .\out\mode1-dryrun-check
powershell -NoProfile -ExecutionPolicy Bypass -File scripts/setup-and-deploy-iis-all.ps1 -DryRun
```
Both exited `0` and verified Mode 1-only output (`Vault:Mode=VaultAgent`, single site `:8085`, NTFS `(OI)(CI)R` only on `VaultJsonDir`, no `certs\` ACL granted to IIS AppPool, zero Direct mTLS / PFX / Windows Store / K8s steps).

---

## 3. Live Mode 1 E2E Verification (`scripts/verify-e2e.ps1`)

Test harness launched the worktree app in an isolated process (`--no-launch-profile --urls http://127.0.0.1:5085`) with `ASPNETCORE_ENVIRONMENT=Production`, `Vault__Mode=VaultAgent`, and `Vault__AgentRenderedFilePath=D:\Github\Webfront-Net10\vault\agent\appsettings.vault.json`, then stopped it cleanly in `finally`.

Command:
```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File scripts/verify-e2e.ps1 -LiveUrl http://127.0.0.1:5085 -AgentRenderedFilePath D:\Github\Webfront-Net10\vault\agent\appsettings.vault.json
```

Exit Code: **`0`**

Captured Output:
```text
AST OK: verify-e2e.ps1 (0 parse errors)
Mode 1 E2E Verification Configuration:
  LiveUrl               : http://127.0.0.1:5085
  AgentRenderedFilePath : D:\Github\Webfront-Net10\vault\agent\appsettings.vault.json
  VaultAddress          : https://localhost:8200
  CaCertPath            : C:\Users\Off_o\.gemini\antigravity\worktrees\82c5e63e-9c19-44dc-bdad-a2342dd15d79\subagent-Mode-1-Scripts-Docs-E2E-Engineer-mode-refactor-worker-694675e4\certs\root-ca.crt (Exists=False)

========================================================================
Running Check 1: Build (-warnaserror) & Unit/Integration Tests
========================================================================
Build succeeded.
    0 Warning(s)
    0 Error(s)

Time Elapsed 00:00:01.63
Passed!  - Failed:     0, Passed:    17, Skipped:     0, Total:    17, Duration: 617 ms - Webfront.Net10.Tests.dll (net10.0)
[PASS] Check 1: Build (-warnaserror) & Unit/Integration Tests (4033 ms) - Build 0 warn/0 err; Passed=17

========================================================================
Running Check 2: Vault Health & Rendered File Validation
========================================================================
Vault health OK via docker exec webfront-vault (CA-pinned /vault/certs/root-ca.crt): version=1.21.4, initialized=True, sealed=False
Rendered file valid: path='D:\Github\Webfront-Net10\vault\agent\appsettings.vault.json', secretLen=54, source='HashiCorp Vault 1.21.4 KV v2', identity='webfront-net10.iis.local', renderedBy='HashiCorp Vault Agent 1.21.4'
[PASS] Check 2: Vault Health & Rendered File Validation (249 ms) - Vault 1.21.4 unsealed; rendered JSON valid (secretLen=54, renderedBy='HashiCorp Vault Agent 1.21.4')

========================================================================
Running Check 3: Live Mode 1 App Verification (http://127.0.0.1:5085)
========================================================================
GET /api/status OK: env=Production, mode=VaultAgent, authStatus=Pass, directVaultApiCalled=False, secretLen=54, certSourceAbsent=True, traceSteps=3
GET / HTTP 200 & POST /?handler=InspectAgentFile PASS (Direct Vault API Called: No)
[PASS] Check 3: Live Mode 1 App Verification (http://127.0.0.1:5085) (181 ms) - mode=VaultAgent, authStatus=Pass, directVaultApiCalled=False, certSourceAbsent=True, POST InspectAgentFile=PASS

========================================================================
Running Check 4: Local Dev & Missing-File Fail-Safe Verification
========================================================================
Case 4A (Local Dev) OK: mode=Local, authStatus=LocalDev, directVaultApiCalled=False, certSourceAbsent=True
Case 4B (Missing File Fail-Safe) OK: mode=VaultAgent, authStatus=Fail, effectiveSecret=empty, directVaultApiCalled=False, certSourceAbsent=True
[PASS] Check 4: Local Dev & Missing-File Fail-Safe Verification (1458 ms) - Local Dev (LocalDev) & Missing File (Fail -> '') both passed with zero certSource

========================================================================
MODE 1 E2E VERIFICATION SUMMARY
========================================================================

Check                                                         Status DurationMs Notes
-----                                                         ------ ---------- -----
Check 1: Build (-warnaserror) & Unit/Integration Tests        PASS         4036 Build 0 warn/0 err; Passed=17
Check 2: Vault Health & Rendered File Validation              PASS          250 Vault 1.21.4 unsealed; rendered JSON...
Check 3: Live Mode 1 App Verification (http://127.0.0.1:5085) PASS          181 mode=VaultAgent, authStatus=Pass, di...
Check 4: Local Dev & Missing-File Fail-Safe Verification      PASS         1459 Local Dev (LocalDev) & Missing File ...

Mode 1 E2E verification PASSED (4/4 checks).
```

---

## 4. Issues Encountered & Resolutions

1. **Parent env vars leaking into `dotnet test`:** On the first `verify-e2e.ps1` run, `Vault__Mode=VaultAgent` and `ASPNETCORE_ENVIRONMENT=Production` set in the caller shell leaked into `dotnet test`, causing 2 integration tests expecting `Local` default behavior to fail (`15/17`).
   - **Resolution:** Added `-ClearAppEnv` to `Invoke-ChildProcess` in `scripts/verify-e2e.ps1` so `dotnet test` runs with `ASPNETCORE_*` and `Vault__*` removed.
2. **`dotnet run` overriding `ASPNETCORE_ENVIRONMENT`:** Without `--no-launch-profile`, `dotnet run` applied `Properties/launchSettings.json` (`Development`).
   - **Resolution:** Launched the temporary Mode 1 verification process with `--no-launch-profile`, confirming `env=Production`.
3. **Minor string escaping in Case 4B log output:** `effectiveSecret='""'` printed `effectiveSecret='"'` in PowerShell double-quoted strings; changed to `effectiveSecret=empty`.

---

## 5. Process & Secret Hygiene Verification

- Confirmed zero listeners remain on port `5085` and zero `Webfront.Net10` background `dotnet.exe` processes remain running.
- Confirmed running `webfront-vault` container, `D:\Github\Webfront-Net10\certs\`, `D:\Github\Webfront-Net10\vault\init\`, and live IIS `:8085` were untouched.
- Confirmed no private keys, certificates, Vault tokens, unseal keys, or rendered secret values are committed or printed in this report.
