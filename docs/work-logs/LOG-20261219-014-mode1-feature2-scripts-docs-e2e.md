---
log_id: LOG-20261219-014
date: 2026-12-19
title: "Mode 1 Feature 2: Trim Scripts, Docs & E2E Verification to Vault Agent + PEM Mode (PR #11)"
status: Pending Approval
approved_by: ""
approved_at: ""
---

# LOG-20261219-014: Mode 1 Feature 2 — Trim Scripts, Docs & E2E Verification to Vault Agent + PEM Mode (`PR #11`)

## Summary
ดำเนินการ **Mode 1 (`mode1-vault-agent-pem`) Feature 2 (`feat/mode1-scripts-docs-e2e`)** โดยมอบหมายให้ Subagent (`Mode 1 Scripts Docs E2E Engineer`) ลบ `Dockerfile`, `k8s/`, สคริปต์และเอกสารเฉพาะ K8s/Mode 2 ออกทั้งหมด และปรับ `scripts/`, `README.md`, `certs/README.md`, `vault/`, `docs/iis-deployment-guide.md`, และ `docs/verification/e2e-evidence-report.md` ให้เน้นเฉพาะ **Mode 1: Vault Agent + PEM `.crt`/`.key` → `appsettings.vault.json` → IIS `:8085`** พร้อมทดสอบจริงผ่าน `verify-e2e.ps1` (`4/4 PASS`) และผ่านการ Review PR + ตรวจสอบอิสระก่อน Merge PR #11 เข้าสู่ `mode1-vault-agent-pem`

## 1. Checklist
- [x] แตก feature branch `feat/mode1-scripts-docs-e2e` จาก `mode1-vault-agent-pem` และมอบหมายให้ Subagent ดำเนินการ
- [x] ลบ `Dockerfile`, `k8s/` (6 ไฟล์), `scripts/{setup-k8s-kind,bootstrap-vault-k8s,verify-k8s-e2e}.ps1`, `docs/k8s-deployment-guide.md`, `docs/verification/k8s-and-iis-dual-auth-report.md` (รวม 12 ไฟล์)
- [x] Refactor `scripts/*.ps1` (9 ไฟล์) ให้เน้นเฉพาะ Mode 1 Vault Agent PEM + IIS `:8085` + least-privilege NTFS `(OI)(CI)R` ACL เฉพาะ `VaultJsonDir`
- [x] อัปเดต `README.md`, `certs/README.md`, `vault/config/vault.hcl`, `vault/policies/webfront-net10-read.hcl`, `docs/iis-deployment-guide.md`, `docs/verification/e2e-evidence-report.md`
- [x] ไม่แก้ไข `src/`, `tests/`, `docs/work-logs/`, `docs/diagrams/`, `docs/adr/*`, `PRD.md`, live Docker Vault, `certs/`, หรือ live IIS `:8085`
- [x] Review PR diff ตาม Zero Self-Edit Policy และตรวจสอบอิสระ (PowerShell AST parser `9/9`, dry-run scripts, dead-ref scan)
- [x] ยืนยันผล E2E verification (`4/4 PASS`, `0 Warning(s)`, `17/17 Passed`) และ secret hygiene
- [x] Merge PR #11 เข้า `mode1-vault-agent-pem` (`cccae9f`)
- [x] บันทึก Issue, Resolution และ Learning เรียบร้อย
- [ ] ได้รับการอนุมัติ (Approved) จากผู้ใช้งานเพื่อปิด **Mode 1 (`mode1-vault-agent-pem`)** และเริ่ม **Mode 2 (Windows Cert Store)**

## 2. Testing
| Test / Check | Command / Method | Result | Notes |
| :--- | :--- | :--- | :--- |
| PowerShell AST Parse Check (Independent) | `[System.Management.Automation.Language.Parser]::ParseFile(...)` on `scripts\*.ps1` | `PASS` | `9/9` scripts passed, `0` parse errors |
| Dead Reference Scan (Independent) | `git grep -n -i -E "DirectMtls\|WindowsStore\|CertThumbprint\|CertSource\|unauthorized-service\|\.pfx\|8086\|kubernetes\|k8s\|..."` | `PASS` | `0` leftover references; only negative assertions checking `certSource` is absent |
| IIS Dry-Run (Independent) | `scripts\deploy-iis.ps1 -DryRun` & `scripts\setup-and-deploy-iis-all.ps1 -DryRun` | `PASS` | Exit `0`, Mode 1 `:8085` only, `(OI)(CI)R` on `VaultJsonDir` only |
| Build & Tests (Subagent E2E Check 1) | `dotnet build Webfront.Net10.slnx -warnaserror; dotnet test Webfront.Net10.slnx --no-build` | `PASS` | Exit `0`, `0 Warning(s)`, `0 Error(s)`, `17/17 Passed` |
| Live Mode 1 E2E (`verify-e2e.ps1`) | `scripts\verify-e2e.ps1 -LiveUrl http://127.0.0.1:5085 -AgentRenderedFilePath D:\Github\Webfront-Net10\vault\agent\appsettings.vault.json` | `PASS` | Exit `0`, **`4/4` checks PASSED** (see `docs/verification/e2e-evidence-report.md`) |
| PR Merge | `gh pr merge 11 --merge; gh pr view 11 --json state,mergeCommit,url` | `PASS` | `state: MERGED`, merge commit `cccae9fe09e054581d4d01733fb45105bffb76cb` |

## 3. Evidence
- **Pull Request**: [PR #11](https://github.com/paradorn-git/webfront-kube-hashicorp-net10/pull/11) (`feat/mode1-scripts-docs-e2e` → `mode1-vault-agent-pem`)
- **Commits**:
  - Feature commit: `6014f9b0494e7bb96f99d489f3a2c8ee25622c1f`
  - Merge commit: `cccae9fe09e054581d4d01733fb45105bffb76cb`
- **Diff Stats**: `25 files changed, 722 insertions(+), 3008 deletions(-)` (12 deleted, 13 modified)
- **Evidence Report**: [docs/verification/e2e-evidence-report.md](../verification/e2e-evidence-report.md)
- **Key Output Summary**:
  ```text
  Total scripts=9, Total parse errors=0
  Check 1: Build (-warnaserror) & Unit/Integration Tests        PASS  (0 warn / 0 err; Passed=17)
  Check 2: Vault Health & Rendered File Validation              PASS  (Vault 1.21.4 unsealed; secretLen=54)
  Check 3: Live Mode 1 App Verification (http://127.0.0.1:5085) PASS  (mode=VaultAgent, authStatus=Pass, directVaultApiCalled=False, certSourceAbsent=True)
  Check 4: Local Dev & Missing-File Fail-Safe Verification      PASS  (LocalDev & Fail -> '', certSourceAbsent=True)
  Mode 1 E2E verification PASSED (4/4 checks).
  ```

## 4. Issues & Resolutions
| Issue ID | Symptom (อาการ/Error) | Root Cause (สาเหตุ) | Resolution (วิธีแก้ไข) |
| :--- | :--- | :--- | :--- |
| `ISS-001` | `verify-e2e.ps1` Check 1 รอบแรก `15/17` passed (2 `Local` tests เห็น `VaultAgent`) | Caller shell มี `Vault__Mode=VaultAgent` และ `ASPNETCORE_ENVIRONMENT=Production` รั่วเข้าไปใน `dotnet test` | เพิ่ม `-ClearAppEnv` ให้ `Invoke-ChildProcess` เพื่อลบ env vars `ASPNETCORE_*` และ `Vault__*` ก่อนรัน `dotnet test` |
| `ISS-002` | Check 3 `dotnet run` ใช้ `Development` แทน `Production` | `dotnet run` โหลด `Properties/launchSettings.json` โดยอัตโนมัติ | ส่ง `--no-launch-profile` ตอนเปิด temporary app สำหรับ E2E test |
| `ISS-003` | Log output ใน Case 4B แสดง `effectiveSecret='"'` | PowerShell double-quoted string escaping | เปลี่ยนเป็น `effectiveSecret=empty` |

## 5. Learning (สำหรับอนาคต)
- **What Worked**: การเพิ่ม `-ClearAppEnv` ใน E2E runner ป้องกัน environment leakage จาก shell ผู้เรียก ทำให้ `verify-e2e.ps1` reproducible ได้จากทุกเครื่อง และการใช้ `secretLen=54` แทนการพิมพ์ secret จริงใน log ช่วยรักษา secret hygiene ได้ 100%
- **Pitfalls / Watch-outs**: เมื่อรัน `dotnet run` จาก CLI พร้อมตั้ง `ASPNETCORE_ENVIRONMENT` ต้องใส่ `--no-launch-profile` เสมอเพื่อไม่ให้ `launchSettings.json` ทับค่า environment
- **Actionable Takeaway**: Pattern 2-PR ต่อ 1 Mode (App refactor + Scripts/Docs/E2E) พร้อม subagent isolation และ zero self-edit review ทำให้ **Mode 1 (`mode1-vault-agent-pem`)** สมบูรณ์และพร้อมเป็นแม่แบบสำหรับ **Mode 2 (Windows Cert Store)** และ **Mode 3 (PFX File)**

## 6. Review
- **Reviewer**: Coordinator (Zero Self-Edit Policy)
- **Result**: `Approved (Ready to Merge)` — 0 defects, 9/9 PS scripts parse OK, 4/4 E2E checks pass, strict scope & secret hygiene confirmed.

## 7. Approval
- **Status**: `Pending`
- **Reviewer**: `User`
- **Approved At**: `-`
- **Notes**: รอผู้ใช้งานยืนยัน Approve เพื่อปิด **Mode 1 (`mode1-vault-agent-pem`)** และเริ่ม **Mode 2 (`mode2-direct-mtls-certstore`)**
