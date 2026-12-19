---
log_id: LOG-20261219-016
date: 2026-12-19
title: "Mode 2 Feature 2: Trim Scripts, Docs & E2E Verification to Direct mTLS + Windows Cert Store (PR #13)"
status: Pending Approval
approved_by: ""
approved_at: ""
---

# LOG-20261219-016: Mode 2 Feature 2 — Trim Scripts, Docs & E2E Verification to Direct mTLS + Windows Cert Store (`PR #13`)

## Summary
ดำเนินการ **Mode 2 (`mode2-direct-mtls-certstore`) Feature 2 (`feat/mode2-store-scripts-docs-e2e`)** โดยมอบหมายให้ Subagent (`Mode 2 CertStore Scripts Docs E2E Engineer`) ลบ `Dockerfile`, `k8s/`, `vault/agent/`, สคริปต์และเอกสาร K8s / Mode 1 Vault Agent ออกทั้งหมด (17 ไฟล์) และปรับ `scripts/`, `README.md`, `certs/README.md`, `vault/policies/webfront-net10-read.hcl`, `docs/iis-deployment-guide.md`, และ `docs/verification/e2e-evidence-report.md` ให้เน้นเฉพาะ **Direct mTLS + Windows Certificate Store (`Cert:\LocalMachine\My`, Subject CN & Thumbprint)** โดยไม่ใช้ `.pfx` หรือ PFX password ใน runtime จากนั้นผ่านการ Review PR และตรวจสอบอิสระก่อน Merge PR #13 เข้าสู่ `mode2-direct-mtls-certstore`

## 1. Checklist
- [x] แตก feature branch `feat/mode2-store-scripts-docs-e2e` จาก `mode2-direct-mtls-certstore` และมอบหมายให้ Subagent ดำเนินการ
- [x] ลบ `Dockerfile`, `k8s/` (6 ไฟล์), `vault/agent/` (2 ไฟล์), `scripts/{install-vault-agent,register-vault-agent-service,start-vault-agent,setup-k8s-kind,bootstrap-vault-k8s,verify-k8s-e2e}.ps1`, `docs/k8s-deployment-guide.md`, `docs/verification/k8s-and-iis-dual-auth-report.md` (รวม 17 ไฟล์)
- [x] Refactor `scripts/*.ps1` (6 ไฟล์ที่เหลือ) สำหรับ Mode 2 `:8086` Windows Cert Store (Subject CN auto-rotation + optional `-CertThumbprint`, Read-only ACL บน public `root-ca.crt` เท่านั้น, Private Key Read ACL note สำหรับ `IIS AppPool\<Pool>`)
- [x] อัปเดต `README.md`, `certs/README.md`, `vault/policies/webfront-net10-read.hcl`, `docs/iis-deployment-guide.md`, `docs/verification/e2e-evidence-report.md`
- [x] ไม่แก้ไข `src/`, `tests/`, `docs/work-logs/`, `docs/diagrams/`, `docs/adr/*`, `PRD.md`, live Docker Vault, `Cert:\LocalMachine\My`, หรือ live IIS sites
- [x] Review PR diff ตาม Zero Self-Edit Policy และตรวจสอบอิสระ (PowerShell AST parser `6/6`, IIS dry-runs, dead-ref scan)
- [x] บันทึกผล E2E verification ตามจริง (Check 1, 2, 4 PASS; Check 3 expected non-elevated `LocalMachine\My` Private Key ACL denial + fail-safe `""` & `TestDirectNoCert=FAIL` verified)
- [x] Merge PR #13 เข้า `mode2-direct-mtls-certstore` (`a6d5235`)
- [x] บันทึก Issue, Resolution และ Learning เรียบร้อย
- [ ] ได้รับการอนุมัติ (Approved) จากผู้ใช้งานเพื่อปิด **Mode 2 (`mode2-direct-mtls-certstore`)** และเริ่ม **Mode 3 (`mode2-direct-mtls-pfx`)**

## 2. Testing
| Test / Check | Command / Method | Result | Notes |
| :--- | :--- | :--- | :--- |
| PowerShell AST Parse Check (Independent) | `[System.Management.Automation.Language.Parser]::ParseFile(...)` on `scripts\*.ps1` | `PASS` | `6/6` scripts passed, `0` parse errors |
| Dead Reference Scan (Independent) | `git grep -n -i -E "VaultAgent\|appsettings\.vault\.json\|...\|kubernetes\|k8s\|ClientPfxPassword"` | `PASS` | `0` leftover references in scripts/config (2 prose notes in `e2e-evidence-report.md` only) |
| IIS Dry-Run (Independent) | `deploy-iis.ps1 -DryRun -CaCertPath ...` & `setup-and-deploy-iis-all.ps1 -DryRun -CaCertPath ...` | `PASS` | Exit `0`, Mode 2 `:8086` only, `CertSubjectName=webfront-net10.iis.local`, `CertThumbprint=""`, zero `.pfx` runtime settings |
| E2E Check 1 (Build & Test) | `dotnet build Webfront.Net10.slnx -warnaserror; dotnet test Webfront.Net10.slnx --no-build` (`-ClearAppEnv`) | `PASS` | Exit `0`, `0 Warning(s)`, `0 Error(s)`, `41/41 Passed` |
| E2E Check 2 (Vault Health & Cert Store) | `curl.exe --ssl-no-revoke --cacert ...` + `Cert:\LocalMachine\My` | `PASS` | Vault `HTTP 200` (CA-pinned); `CN=webfront-net10.iis.local`, `HasPrivateKey=True` |
| E2E Check 3 (Live Mode 2 App `:5086`, non-elevated) | `scripts\verify-e2e.ps1 -LiveUrl http://127.0.0.1:5086 -CaCertPath ...` | `FAIL (Expected ACL)` | `Client Certificate Load: Pass` (Subject CN), `Root CA Load: Pass`; Schannel denied private key for non-elevated user `Off_o` (`Win32Exception: The credentials supplied to the package were not recognized`); app fail-safe verified (`authStatus=Fail`, `secretLen=0`, `hasAgentFileInfo=False`, `POST TestDirectNoCert=FAIL`) |
| E2E Check 4 (Local Dev & Fail-Safe) | `4A LocalDev`, `4B MissingCert`, `4C UnrecognizedMode` | `PASS` | All 3 fail-safe cases passed (`""`, `hasAgentFileInfo=False`) |
| PR Merge | `gh pr merge 13 --merge; gh pr view 13 --json state,mergeCommit,url` | `PASS` | `state: MERGED`, merge commit `a6d523566a81640b0523661754ed5a9297ebec76` |

## 3. Evidence
- **Pull Request**: [PR #13](https://github.com/paradorn-git/webfront-kube-hashicorp-net10/pull/13) (`feat/mode2-store-scripts-docs-e2e` → `mode2-direct-mtls-certstore`)
- **Commits**:
  - Feature commit: `5afbfe099cc89bab69536f5ff4382558b8f83e88`
  - Merge commit: `a6d523566a81640b0523661754ed5a9297ebec76`
- **Diff Stats**: `27 files changed, 1170 insertions(+), 3864 deletions(-)` (17 deleted, 10 modified)
- **Evidence Report**: [docs/verification/e2e-evidence-report.md](../verification/e2e-evidence-report.md)
- **Cleanup**: `Leftover listeners on :5086: 0`

## 4. Issues & Resolutions
| Issue ID | Symptom (อาการ/Error) | Root Cause (สาเหตุ) | Resolution (วิธีแก้ไข) |
| :--- | :--- | :--- | :--- |
| `ISS-001` | PowerShell 5.1 `HttpClientHandler.ServerCertificateCustomValidationCallback` ล้มเหลว | PowerShell scriptblock ไม่สามารถรันบน background TLS handshake thread (ไม่มี runspace) | เปลี่ยน `Invoke-CaPinnedVaultHealthCheck` ใน `verify-e2e.ps1` เป็น `curl.exe --silent --show-error --ssl-no-revoke --cacert ...` (ได้ `HTTP 200` ทันที) |
| `ISS-002` | E2E Check 3 ล้มเหลวที่ mTLS handshake (`Win32Exception: The credentials supplied to the package were not recognized`) | รันด้วย non-elevated user `Off_o` ซึ่งไม่มี Read ACL บน machine private key ใน `Cert:\LocalMachine\My` (และตั้งใจไม่แก้ ACL เครื่อง) | เพิ่ม detection ข้อความ Schannel นี้ใน `verify-e2e.ps1` เพื่อให้แสดงคำแนะนำ `Private Key ACL required` ชัดเจน และยืนยันว่า fail-safe `""` + `POST TestDirectNoCert=FAIL` ทำงานถูกต้อง; สำหรับ live IIS ให้รัน `setup-and-deploy-iis-all.ps1` แบบ elevated เพื่อ grant `Read` ACL ให้ `IIS AppPool\WebfrontNet10DirectPool` |

## 5. Learning (สำหรับอนาคต)
- **What Worked**: การไม่แก้ไข `LocalMachine\My` ACL โดยพลการระหว่างทดสอบ ทำให้เห็นพฤติกรรมจริงทั้งฝั่ง success ของ cert lookup (Subject CN) และ fail-safe (`""`) เมื่อขาด private key ACL; `curl.exe --ssl-no-revoke --cacert` เสถียรกว่า PowerShell TLS callback มากใน PS 5.1
- **Pitfalls / Watch-outs**: Error `Win32Exception: The credentials supplied to the package were not recognized` บน Windows .NET Schannel มักหมายถึง missing Read ACL บน CNG/RSA machine private key container ไม่ใช่ cert หาย
- **Actionable Takeaway**: Mode 2 (`mode2-direct-mtls-certstore`) เสร็จสมบูรณ์และพร้อมเป็นต้นแบบให้ Mode 3 (`mode2-direct-mtls-pfx`) — ใน Mode 3 ให้เน้น `X509CertificateLoader.LoadPkcs12FromFile`, NTFS Read ACL บน `.pfx`, และ negative test modes

## 6. Review
- **Reviewer**: Coordinator (Zero Self-Edit Policy)
- **Result**: `Approved (Ready to Merge)` — 0 defects, 6/6 PS scripts parse OK, dry-runs pass, Check 1/2/4 pass, Check 3 ACL denial accurately captured with fail-safe verified, strict scope & secret hygiene confirmed.

## 7. Approval
- **Status**: `Pending`
- **Reviewer**: `User`
- **Approved At**: `-`
- **Notes**: รอผู้ใช้งานยืนยัน Approve เพื่อปิด **Mode 2 (`mode2-direct-mtls-certstore`)** และเริ่ม **Mode 3 (`mode2-direct-mtls-pfx`)**
