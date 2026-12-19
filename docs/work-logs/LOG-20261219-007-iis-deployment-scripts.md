---
log_id: LOG-20261219-007
date: 2026-12-19
title: "IIS Framework-Dependent Deployment, web.config & Least-Privilege NTFS ACL Scripts"
status: Approved
approved_by: "User"
approved_at: "2026-12-19T10:43:19+07:00"
---

# LOG-20261219-007: IIS Framework-Dependent Deployment, web.config & Least-Privilege NTFS ACL Scripts

## Summary
เพิ่ม `src/Webfront.Net10/web.config` (`AspNetCoreModuleV2`, `inprocess`), สคริปต์ `scripts/deploy-iis.ps1` (รองรับ `-PublishOnly`, `-DryRun`, ตรวจสอบ IIS & `AspNetCoreModuleV2`, สร้าง AppPool `No Managed Code` + IIS Site + ตั้ง NTFS ACLs แบบ Read-only บน `certs` และ `vault/agent`), และคู่มือ `docs/iis-deployment-guide.md` ผ่าน PR #6

## 1. Checklist
- [x] มอบหมายงาน Task 6 ให้ subagent (`feature-engineer`) ทำงานบน branch `feat/iis-deployment-scripts`
- [x] สร้าง `src/Webfront.Net10/web.config` กำหนด `AspNetCoreModuleV2` (`hostingModel="inprocess"`)
- [x] สร้าง `scripts/deploy-iis.ps1` รองรับ Framework-dependent publish, prerequisite check, AppPool/Site config, `appsettings.Production.json` override, และ least-privilege `icacls`
- [x] สร้าง `docs/iis-deployment-guide.md` ครอบคลุม Mode 1 (`VaultAgent`) และ Mode 2 (`File` + `WindowsStore` Private Key ACL)
- [x] ทดสอบ AST syntax check (0 errors), `-PublishOnly` (ยืนยันไม่มี `coreclr.dll`), และ `-DryRun`
- [x] Orchestrator Review ผ่านและ Squash Merge PR #6 เข้า `main` แล้วลบ branch `feat/iis-deployment-scripts`
- [x] ได้รับการอนุมัติ (Approved) จากผู้ใช้งานสำหรับปิดงาน

## 2. Testing
| Test / Check | Command / Method | Result | Notes |
| :--- | :--- | :--- | :--- |
| PowerShell AST Parse Check | `[System.Management.Automation.Language.Parser]::ParseFile(...)` on all 7 `scripts/*.ps1` | `PASS` | 0 syntax errors |
| Framework-Dependent Publish | `.\scripts\deploy-iis.ps1 -PublishOnly -PublishPath .\out\iis-publish` | `PASS` | Exit 0; พบ `Webfront.Net10.dll`, `web.config`, `appsettings.json` และไม่พบ `coreclr.dll` |
| IIS Deployment Dry-Run | `.\scripts\deploy-iis.ps1 -DryRun -PublishPath .\out\iis-publish` | `PASS` | Exit 0; ตรวจพบ `Microsoft.AspNetCore.App 10.0.5` และรายงานสถานะ IIS (`W3SVC`/`AspNetCoreModuleV2` ยังไม่ติดตั้งบนเครื่อง Dev) พร้อมแผนคำสั่ง AppPool/Site/`icacls` |
| Solution Build & Tests | `dotnet build -warnaserror` & `dotnet test` | `PASS` | `0 Warning(s), 0 Error(s)`, `25/25 Passed` |

## 3. Evidence
- **PR URL**: https://github.com/paradorn-git/webfront-kube-hashicorp-net10/pull/6
- **Review Comment**: https://github.com/paradorn-git/webfront-kube-hashicorp-net10/pull/6#issuecomment-7860027593
- **Merge Commit (`main`)**: `57d87f2` (`feat(iis): add web.config, deploy-iis.ps1, and IIS deployment guide (#6)`)
- **Branch Cleanup**: `origin/feat/iis-deployment-scripts` และ local `feat/iis-deployment-scripts` ถูกลบแล้ว
- **Files Created**:
  - `src/Webfront.Net10/web.config`
  - `scripts/deploy-iis.ps1`
  - `docs/iis-deployment-guide.md`
- **Key Output**:
  ```text
  [PASS] Webfront.Net10.dll : D:\Github\Webfront-Net10\out\iis-publish\Webfront.Net10.dll
  [PASS] web.config         : D:\Github\Webfront-Net10\out\iis-publish\web.config (AspNetCoreModuleV2, inprocess)
  [PASS] appsettings.json   : D:\Github\Webfront-Net10\out\iis-publish\appsettings.json
  [PASS] coreclr.dll absent : Confirmed framework-dependent output (D:\Github\Webfront-Net10\out\iis-publish\coreclr.dll)
  [PASS] .NET 10 Hosting Runtime : Microsoft.AspNetCore.App 10.0.5 [C:\Program Files\dotnet\shared\Microsoft.AspNetCore.App]
  ```

## 4. Issues & Resolutions
| Issue ID | Symptom (อาการ/Error) | Root Cause (สาเหตุ) | Resolution (วิธีแก้ไข) |
| :--- | :--- | :--- | :--- |
| `ISS-012` | Inline here-string ใน `gh pr create --body` เกิด parser error จากการ wrap บรรทัด | PowerShell parser จัดการข้อความหลายบรรทัดบน command line | เขียน PR body ลงไฟล์ชั่วคราวแล้วส่งผ่าน `gh pr create --body-file` (และลบไฟล์ชั่วคราวหลังสร้าง PR) |

## 5. Learning (สำหรับอนาคต)
- **What Worked**: การแยก `-PublishOnly` และ `-DryRun` ทำให้ทดสอบ artifact (`Webfront.Net10.dll`, `web.config`, ไม่มี `coreclr.dll`) และแผน `icacls` / `appcmd.exe` ได้เต็มรูปแบบโดยไม่ต้องมีสิทธิ์ Administrator หรือติดตั้ง IIS Role บนเครื่อง dev
- **Pitfalls / Watch-outs**: บนเครื่อง dev นี้ IIS Role (`W3SVC`) และ `AspNetCoreModuleV2` ยังไม่ได้ติดตั้ง (ตรวจพบชัดเจนใน Dry-Run report); เมื่อ deploy บน Windows Server/IIS จริงต้องติดตั้ง .NET 10 Hosting Bundle และรันใน elevated PowerShell และสคริปต์จะสร้าง `appsettings.Production.json` เพื่อ override relative path (`../../`) ให้เป็น absolute path บน IIS
- **Actionable Takeaway**: ใช้ `deploy-iis.ps1 -PublishOnly` และ `-DryRun` เป็น Scenario 7 ใน `scripts/verify-e2e.ps1` (Task 7)

## 6. Approval
- **Status**: `Approved`
- **Reviewer**: User (Orchestrator PR Review: Approved & Merged PR #6)
- **Approved At**: `2026-12-19T10:43:19+07:00`
- **Notes**: รอผู้ใช้งานยืนยัน Approve เพื่อปิดงานภาพรวมหลังจบทุก Task
