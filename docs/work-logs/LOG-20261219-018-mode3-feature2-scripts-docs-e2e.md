---
log_id: LOG-20261219-018
date: 2026-12-19
title: "Mode 3 Feature 2: Trim Scripts, Docs & E2E Verification to Direct mTLS + PKCS#12 .pfx File (PR #16)"
status: Pending Approval
approved_by: ""
approved_at: ""
---

# LOG-20261219-018: Mode 3 Feature 2 — Trim Scripts, Docs & E2E Verification to Direct mTLS + PKCS#12 `.pfx` File (`PR #16`)

## Summary
ดำเนินการ **Mode 3 (`mode2-direct-mtls-pfx`) Feature 2 (`feat/mode2-pfx-scripts-docs-e2e`)** โดยมอบหมายให้ Subagent (`Mode 3 PFX Scripts Docs E2E Engineer`, `Workspace: "branch"`) ลบ `Dockerfile`, `k8s/` (6 ไฟล์), `vault/agent/` (2 ไฟล์), สคริปต์ K8s / Vault Agent (6 ไฟล์), และเอกสาร K8s (2 ไฟล์) รวม **17 ไฟล์** และปรับ `scripts/`, `README.md`, `certs/README.md`, `vault/policies/webfront-net10-read.hcl`, `docs/iis-deployment-guide.md`, และ `docs/verification/e2e-evidence-report.md` (**11 ไฟล์**) ให้เน้นเฉพาะ **Direct mTLS + PKCS#12 `.pfx` File** (NTFS Read ACL `:R` บน `root-ca.crt` และ `.pfx` สำหรับ `IIS AppPool\<Pool>`, Zero Windows Cert Store import, Zero Vault Agent, Zero K8s) จากนั้น Review PR #16, Merge เข้า `mode2-direct-mtls-pfx` (`5a30f22`), และรัน verification อิสระครบทุกข้อบน `D:\Github\Webfront-Net10` (**E2E `4/4 PASS`**, `0` listeners ค้างบน `:5087`)

## 1. Checklist
- [x] ปิด `LOG-20261219-017` เป็น `Approved` และ push (`8ee6335`)
- [x] Delegate Feature 2 (`feat/mode2-pfx-scripts-docs-e2e`) ให้ Subagent (`Workspace: "branch"`) ตาม Zero Self-Edit Policy
- [x] ลบ `Dockerfile`, `k8s/` (6 ไฟล์), `vault/agent/` (2 ไฟล์), `scripts/{install-vault-agent,register-vault-agent-service,start-vault-agent,setup-k8s-kind,bootstrap-vault-k8s,verify-k8s-e2e}.ps1`, `docs/k8s-deployment-guide.md`, `docs/verification/k8s-and-iis-dual-auth-report.md` (รวม 17 ไฟล์)
- [x] ปรับ `scripts/*.ps1` (6 ไฟล์), `README.md`, `certs/README.md`, `vault/policies/webfront-net10-read.hcl`, `docs/iis-deployment-guide.md`, `docs/verification/e2e-evidence-report.md` (11 ไฟล์) สำหรับ Mode 3 Direct mTLS + PKCS#12 `.pfx` File
- [x] ไม่แก้ไข `src/`, `tests/`, `docs/work-logs/`, `docs/diagrams/`, `docs/adr/`, `PRD.md`, live `webfront-vault`, `certs/`, `vault/init/`, `Cert:\LocalMachine\My`, หรือ live IIS sites (`:8085`, `:8086`)
- [x] Review PR #16 (0 defects, dead-ref scan & `hvs.` token scan clean) และ Merge เข้า `mode2-direct-mtls-pfx` (`5a30f22`)
- [x] Verify อิสระบน `D:\Github\Webfront-Net10`: AST parse (`6/6`, `0` errors), IIS `-DryRun` (Exit `0`), และ live `scripts/verify-e2e.ps1 -LivePort 5087` (**`4/4 PASS`**, `0` leftover listeners)
- [x] เก็บหลักฐาน (Evidence) และบันทึก Issue, Resolution และ Learning เรียบร้อย
- [ ] ได้รับการอนุมัติ (Approved) จากผู้ใช้งานเพื่อปิด Mode 3 (`mode2-direct-mtls-pfx`)

## 2. Testing
| Test / Check | Command / Method | Result | Notes |
| :--- | :--- | :--- | :--- |
| Dead Reference Scan | `git grep -n -i -E "VaultAgent\|appsettings\.vault\.json\|KubernetesAuth\|auth/kubernetes\|setup-k8s-kind\|Cert:\\\\LocalMachine\|WindowsStore\|LoadFromWindowsStore\|CertThumbprint" origin/feat/mode2-pfx-scripts-docs-e2e -- scripts/ README.md certs/README.md vault/policies/ docs/iis-deployment-guide.md` | `PASS` | 1 intentional negative assertion (`TestDirectWindowsStore`) in `scripts/verify-e2e.ps1:416` |
| Vault Token Literal Scan | `git grep -n "hvs\." origin/feat/mode2-pfx-scripts-docs-e2e -- scripts/ README.md certs/README.md vault/policies/ docs/iis-deployment-guide.md docs/verification/e2e-evidence-report.md` | `PASS` | Exit `1` (`0` matches) |
| PowerShell AST Parse Check | `[System.Management.Automation.Language.Parser]::ParseFile(...)` on `scripts\*.ps1` | `PASS` | `6/6` scripts, `TOTAL PARSE ERRORS: 0` |
| IIS Dry-Run (`deploy-iis.ps1`) | `powershell -NoProfile -ExecutionPolicy Bypass -File scripts/deploy-iis.ps1 -DryRun` | `PASS` | Exit `0`, `DirectMtls` + `Pkcs12File` + NTFS `:R` ACLs on `root-ca.crt` & `.pfx` files |
| IIS Dry-Run (`setup-and-deploy-iis-all.ps1`) | `powershell -NoProfile -ExecutionPolicy Bypass -File scripts/setup-and-deploy-iis-all.ps1 -DryRun` | `PASS` | Exit `0`, Vault `HTTP 200 (CA-pinned)`, Mode 3 `:8086` only |
| E2E Check 1 (Build & Tests) | `scripts/verify-e2e.ps1 -LivePort 5087` (`-ClearAppEnv` active) | `PASS` | `Build 0W/0E; Tests Passed=36, Failed=0, Total=36` (8795 ms) |
| E2E Check 2 (Vault Health & PKI Files) | `curl.exe --ssl-no-revoke --cacert ...` + file checks | `PASS` | All 3 PKI files present; `https://localhost:8200/v1/sys/health -> HTTP 200` (78 ms) |
| E2E Check 3 (Live App `:5087`) | GET `/` + `/api/status` + Antiforgery POSTs | `PASS` | `mode=DirectMtls, certSource=Pkcs12File, authStatus=Pass`; `Authorized .pfx`=PASS, `Unauthorized .pfx`=FAIL→`""`, `NoCert`=FAIL→`""` (3422 ms) |
| E2E Check 4 (Fail-Safe Modes) | `4A LocalDev` & `4B UnrecognizedMode` | `PASS` | `LocalDev` (`mode=Local, certSource=None, directVaultApiCalled=False`); `InvalidMode99` (`authStatus=Fail, certSource=Unknown, effectiveSecretMessage=''`) (3600 ms) |
| Cleanup Check | Listener check on `:5087` | `PASS` | `0 active listener(s)` |
| PR Merge | `gh pr view 16 --json state,mergeCommit,url` | `PASS` | `state: MERGED`, merge commit `5a30f229fa6e676563b3f1ea08d3cf52c4a508ff` |

## 3. Evidence
- **Pull Request**: [PR #16](https://github.com/paradorn-git/webfront-kube-hashicorp-net10/pull/16) (`feat/mode2-pfx-scripts-docs-e2e` → `mode2-direct-mtls-pfx`)
- **Commits**:
  - Feature commit: `b712022b2c2273caf81068616d0d3053f6f04e64`
  - Merge commit: `5a30f229fa6e676563b3f1ea08d3cf52c4a508ff`
- **Diff Stats**: `28 files changed, 909 insertions(+), 3707 deletions(-)` (17 deleted, 11 modified)
- **Evidence Report**: [docs/verification/e2e-evidence-report.md](../verification/e2e-evidence-report.md)
- **Independent Live E2E Output (on `D:\Github\Webfront-Net10` at `5a30f22`)**:
  ```text
  Check                                                    Status DurationMs
  -----                                                    ------ ----------
  Check 1: Build (-warnaserror) & Unit/Integration Tests   PASS         8795
  Check 2: Vault Health (CA-pinned curl.exe) & Cert Files  PASS           78
  Check 3: Live Mode 3 App (:5087) GET + Antiforgery POST  PASS         3422
  Check 4: LocalDev (4A) & UnrecognizedMode (4B) Fail-Safe PASS         3600

  Final listener check on :5087 -> 0 active listener(s)
  E2E verification PASSED (4/4 checks, 0 leftover listeners on :5087).
  ```
- **Protected Resources**: Live `webfront-vault`, `certs/`, `vault/init/`, `Cert:\LocalMachine\My`, และ live IIS sites (`:8085`, `:8086`) ไม่ถูกแก้ไข/หยุด/reset

## 4. Issues & Resolutions
None — PowerShell AST (`6/6`), dead-reference scan, IIS dry-runs, และ E2E verification (`4/4` บน `:5087`) ผ่านตั้งแต่รอบแรกทั้งฝั่ง Subagent และฝั่ง Coordinator (หมายเหตุ: Subagent เปลี่ยน label password redacted ใน `deploy-iis.ps1` จาก `<redacted>` เป็น `(redacted)` เพื่อหลีกเลี่ยง PS 5.1 JSON escaping `\u003c` ก่อนเปิด PR)

## 5. Learning (สำหรับอนาคต)
- **What Worked**: การใช้ `.pfx` file + NTFS Read ACL (`:R`) ทำให้แอปทดสอบ live E2E (`Authorized .pfx` PASS, `Unauthorized .pfx` FAIL→`""`, `NoCert` FAIL→`""`) ได้จริง 100% แม้รันด้วย non-elevated user บน Windows (ต่างจาก Mode 2 Windows Cert Store ที่ติด machine private key ACL); และ `curl.exe --ssl-no-revoke --cacert` เสถียรที่สุดใน PowerShell 5.1
- **Pitfalls / Watch-outs**: ใน PowerShell 5.1 `ConvertTo-Json` จะ escape `<` และ `>` เป็น `\u003c`/`\u003e` ดังนั้นใน dry-run output ใช้ `(redacted)` จะอ่านง่ายกว่า `<redacted>`
- **Actionable Takeaway**: Mode 3 (`mode2-direct-mtls-pfx`) ครบสมบูรณ์ทั้งโค้ด, unit/integration tests (`36/36`), deployment scripts, docs, และ live E2E (`4/4 PASS`) — พร้อมเปรียบเทียบกับ `main` (Full dual-auth), Mode 1 (`mode1-vault-agent-pem`), และ Mode 2 (`mode2-direct-mtls-certstore`)

## 6. Review
- **Reviewer**: Coordinator (Zero Self-Edit Policy)
- **Result**: `Approved (Merged)` — 0 defects, 6/6 PS AST OK, dry-runs PASS, live E2E 4/4 PASS on `D:\Github\Webfront-Net10`, strict scope & secret hygiene confirmed.

## 7. Approval
- **Status**: `Pending`
- **Reviewer**: `User`
- **Approved At**: `-`
- **Notes**: รอการยืนยันจากผู้ใช้งานเพื่อปิด Feature 2 (`LOG-20261219-018`) และปิดงาน **Mode 3 (`mode2-direct-mtls-pfx`)**
