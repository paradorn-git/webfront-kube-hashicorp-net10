---
log_id: LOG-20261219-015
date: 2026-12-19
title: "Mode 2 Feature 1: Refactor .NET 10 App & Tests to Direct mTLS + Windows Cert Store (PR #12)"
status: Pending Approval
approved_by: ""
approved_at: ""
---

# LOG-20261219-015: Mode 2 Feature 1 — Refactor .NET 10 App & Tests to Direct mTLS + Windows Cert Store (`PR #12`)

## Summary
ดำเนินการ **Mode 2 (`mode2-direct-mtls-certstore`) Feature 1 (`feat/mode2-store-app-refactor`)** โดยมอบหมายให้ Subagent (`Mode 2 CertStore App Refactor Engineer`) ตัดโค้ด Mode 1 (`VaultAgent`), PFX file loader/password, และ `KubernetesAuth` ออกจาก `src/Webfront.Net10/` และ `tests/Webfront.Net10.Tests/` เหลือเฉพาะ **Direct mTLS + Windows Certificate Store (`Cert:\LocalMachine\My`)** ที่รองรับทั้ง **Subject CN** (เลือกใบล่าสุดที่ยังไม่หมดอายุสำหรับ ADCS auto-rotation) **และ Thumbprint** รวมถึง **Local Dev fail-safe fallback (`""`)** จากนั้นผ่านการ Review PR และตรวจสอบ build/test อิสระก่อน Merge PR #12 เข้าสู่ `mode2-direct-mtls-certstore`

## 1. Checklist
- [x] แตก feature branch `feat/mode2-store-app-refactor` จาก `mode2-direct-mtls-certstore` และมอบหมายให้ Subagent ดำเนินการ
- [x] ลบไฟล์ `VaultAgentFileInspector*`, `VaultAgentFileInfo`, `KubernetesAuth*`, `VaultKubernetes*` รวม 9 ไฟล์
- [x] ลบ `LoadPkcs12FromFile` และ PFX path/password options ออกจาก runtime ทั้งหมด
- [x] เพิ่ม Subject CN lookup (`FindBySubjectName` + exact CN match + `HasPrivateKey` + UTC validity window + latest `NotAfter` wins + dispose non-selected certs) ควบคู่ Thumbprint lookup (`FindByThumbprint`)
- [x] เพิ่ม `Enum.IsDefined` guards สำหรับ `VaultMode`, `StoreLocation`, `StoreName`, แทนที่ `stackalloc` ด้วย `StringBuilder` ใน `NormalizeThumbprint`, และ redact `clientToken` ในทุก error path
- [x] Review PR diff ตาม Zero Self-Edit Policy (0 defects, strict scope isolation เฉพาะ `src/Webfront.Net10/` และ `tests/Webfront.Net10.Tests/`)
- [x] ทดสอบ `dotnet build Webfront.Net10.slnx -warnaserror` และ `dotnet test Webfront.Net10.slnx --no-build` อิสระ (`0 Warning(s)`, `0 Error(s)`, `41/41 Passed`)
- [x] Merge PR #12 เข้า `mode2-direct-mtls-certstore` (`7e57562`)
- [x] บันทึก Issue, Resolution และ Learning เรียบร้อย
- [ ] ได้รับการอนุมัติ (Approved) จากผู้ใช้งาน

## 2. Testing
| Test / Check | Command / Method | Result | Notes |
| :--- | :--- | :--- | :--- |
| Legacy Reference Scan | `git grep -n -i -E "VaultAgent\|KubernetesAuth\|LoadPkcs12\|ClientPfxPath\|ClientPfxPassword\|UnauthorizedPfxPath\|UnauthorizedPfxPassword\|AgentRenderedFilePath\|IVaultAgentFileInspector\|IVaultKubernetesAuthClient\|\.pfx" origin/feat/mode2-store-app-refactor -- src/ tests/` | `PASS` | `0` hits in `src/`; only in-memory test fixture builders + `.DoesNotContain(".pfx")` assertion in `tests/` |
| Build (Warnings as Errors) | `dotnet build Webfront.Net10.slnx -warnaserror` | `PASS` | Exit `0`, `0 Warning(s)`, `0 Error(s)` (5.60s) |
| Automated Tests | `dotnet test Webfront.Net10.slnx --no-build --verbosity minimal` | `PASS` | Exit `0`, `Passed: 41, Failed: 0, Skipped: 0` (964 ms) |
| PR Merge | `gh pr merge 12 --merge; gh pr view 12 --json state,mergeCommit,url` | `PASS` | `state: MERGED`, merge commit `7e575622073e84893a29ed98420cc930c3e1fa15` |

## 3. Evidence
- **Pull Request**: [PR #12](https://github.com/paradorn-git/webfront-kube-hashicorp-net10/pull/12) (`feat/mode2-store-app-refactor` → `mode2-direct-mtls-certstore`)
- **Commits**:
  - Feature commit: `fed0183f7bf2e6955a7c2dc6d1872bf29241d37c`
  - Merge commit: `7e575622073e84893a29ed98420cc930c3e1fa15`
- **Diff Stats**: `29 files changed, 780 insertions(+), 2489 deletions(-)` (9 deleted, 20 modified)
- **Key Output**:
  ```text
  Build succeeded.
      0 Warning(s)
      0 Error(s)
  Passed!  - Failed:     0, Passed:    41, Skipped:     0, Total:    41, Duration: 964 ms
  ```

## 4. Issues & Resolutions
None — Build และ Tests (`41/41`) ผ่านตั้งแต่รอบแรก ไม่พบ defect หรือ warning

## 5. Learning (สำหรับอนาคต)
- **What Worked**: การแยก `internal static SelectBestCertificateBySubject(...)` ทำให้สามารถ unit test ADCS auto-rotation logic (exact CN match, validity window, `HasPrivateKey`, latest `NotAfter` wins, safe disposal) ด้วย ephemeral in-memory certs ได้ครบโดยไม่ต้องใช้สิทธิ์ admin หรือ `LocalMachine\My` จริง
- **Pitfalls / Watch-outs**: หลีกเลี่ยง `stackalloc` กับ string จาก configuration (`NormalizeThumbprint`) เพื่อป้องกัน `StackOverflowException` และตรวจ `Enum.IsDefined` เสมอกับ enum parsing จาก config string (`VaultMode`, `StoreLocation`, `StoreName`)
- **Actionable Takeaway**: ใช้ `VaultDirectMtlsClient.WindowsStoreCertSource` เป็น single source of truth และคง token redaction ในทุก error/exception path

## 6. Review
- **Reviewer**: Coordinator (Zero Self-Edit Policy)
- **Result**: `Approved (Ready to Merge)` — 0 defects, 0 warnings, 41/41 tests pass, strict scope & secret hygiene confirmed.

## 7. Approval
- **Status**: `Pending`
- **Reviewer**: `User`
- **Approved At**: `-`
- **Notes**: รอผู้ใช้งานยืนยัน Approve สำหรับ PR #12 (`LOG-20261219-015`) และดำเนินการ Mode 2 Feature 2 (`feat/mode2-store-scripts-docs-e2e`)
