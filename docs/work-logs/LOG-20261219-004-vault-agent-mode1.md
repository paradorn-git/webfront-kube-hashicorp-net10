---
log_id: LOG-20261219-004
date: 2026-12-19
title: "Mode 1: HashiCorp Vault Agent 1.21.4 (vault.exe) & Secret Rendering"
status: Approved
approved_by: "User"
approved_at: "2026-12-19T10:43:19+07:00"
---

# LOG-20261219-004: Mode 1: HashiCorp Vault Agent 1.21.4 (vault.exe) & Secret Rendering

## Summary
พัฒนาระบบ Mode 1 (Vault Agent `1.21.4` บน Windows Host) โดยเพิ่ม template `appsettings.vault.json.ctmpl`, `vault-agent.template.hcl`, สคริปต์ติดตั้ง `vault.exe` (`install-vault-agent.ps1`), สคริปต์รันและทดสอบ (`start-vault-agent.ps1`), และสคริปต์ช่วยลงทะเบียน Windows Service (`register-vault-agent-service.ps1`) ผ่าน PR #3

## 1. Checklist
- [x] มอบหมายงาน Task 3 ให้ subagent (`feature-engineer`) ทำงานบน branch `feat/vault-agent-mode1`
- [x] สร้าง `vault/agent/appsettings.vault.json.ctmpl` และ `vault/agent/vault-agent.template.hcl`
- [x] สร้าง `scripts/install-vault-agent.ps1`, `scripts/start-vault-agent.ps1`, `scripts/register-vault-agent-service.ps1`
- [x] ทดสอบดาวน์โหลด `vault.exe` `v1.21.4` และทดสอบ `start-vault-agent.ps1 -CertType Authorized -RunOnce` (render JSON สำเร็จ)
- [x] ทดสอบ negative case `start-vault-agent.ps1 -CertType Unauthorized -RunOnce` (Vault ปฏิเสธ HTTP 400 และไม่สร้างไฟล์ `appsettings.vault.json`)
- [x] ทดสอบ `register-vault-agent-service.ps1 -DryRun` และตรวจสอบว่าไม่มี `vault.exe` ค้างใน memory
- [x] Orchestrator Review ผ่านและ Squash Merge PR #3 เข้า `main` แล้วลบ branch `feat/vault-agent-mode1`
- [x] ได้รับการอนุมัติ (Approved) จากผู้ใช้งานสำหรับปิดงาน

## 2. Testing
| Test / Check | Command / Method | Result | Notes |
| :--- | :--- | :--- | :--- |
| PowerShell AST Parse Check | `[System.Management.Automation.Language.Parser]::ParseFile(...)` on all 6 `scripts/*.ps1` | `PASS` | 0 parse errors |
| Vault Binary Install & Version | `.\scripts\install-vault-agent.ps1` & `.\tools\vault.exe version` | `PASS` | `Vault v1.21.4 (ffe7023c481dc1ea2d8550bbaca8d85f8e611e0b)` |
| Authorized Vault Agent RunOnce | `powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\start-vault-agent.ps1 -CertType Authorized -RunOnce` | `PASS` | ExitCode `0`; render `vault/agent/appsettings.vault.json` valid JSON มี `VaultSecretMessage` ครบ |
| Unauthorized Vault Agent Negative Test | `powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\start-vault-agent.ps1 -CertType Unauthorized -RunOnce -TimeoutSeconds 8` | `PASS` | Vault reject `Code: 400 (* failed to match all constraints for this login certificate)`, ExitCode `1`, `file_exists=False` |
| Service Registration Dry-Run | `powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\register-vault-agent-service.ps1 -DryRun` | `PASS` | แสดง runtime HCL และคำสั่ง `sc.exe` โดยไม่แก้ state เครื่อง |
| Orphan Process Check | `Get-Process vault -ErrorAction SilentlyContinue` | `PASS` | 0 processes running |

## 3. Evidence
- **PR URL**: https://github.com/paradorn-git/webfront-kube-hashicorp-net10/pull/3
- **Review Comment**: https://github.com/paradorn-git/webfront-kube-hashicorp-net10/pull/3#issuecomment-7859837681
- **Merge Commit (`main`)**: `5945e5b` (`feat(vault-agent): add Mode 1 Vault Agent 1.21.4 templates and PowerShell automation (#3)`)
- **Branch Cleanup**: `origin/feat/vault-agent-mode1` และ local `feat/vault-agent-mode1` ถูกลบแล้ว
- **Files Created**:
  - `vault/agent/appsettings.vault.json.ctmpl`
  - `vault/agent/vault-agent.template.hcl`
  - `scripts/install-vault-agent.ps1`
  - `scripts/start-vault-agent.ps1`
  - `scripts/register-vault-agent-service.ps1`
- **Key Output**:
  ```text
  Vault v1.21.4 (ffe7023c481dc1ea2d8550bbaca8d85f8e611e0b), built 2026-03-04T17:40:05Z
  Vault Agent -RunOnce succeeded (CertType=Authorized, ExitCode=0).
  Rendered VaultSecretMessage: Secret from HashiCorp Vault 1.21.4 (mTLS Auth Passed!)
  Confirmed: Vault rejected Unauthorized certificate and 'D:\Github\Webfront-Net10\vault\agent\appsettings.vault.json' was NOT created.
  ```

## 4. Issues & Resolutions
| Issue ID | Symptom (อาการ/Error) | Root Cause (สาเหตุ) | Resolution (วิธีแก้ไข) |
| :--- | :--- | :--- | :--- |
| `ISS-006` | `Invoke-WebRequest` บน PowerShell 5.1 ดาวน์โหลด zip ช้ามาก (>60s) | Progress bar UI ของ `Invoke-WebRequest` ใน PS 5.1 กินเวลา render สูง | ตั้ง `$ProgressPreference = "SilentlyContinue"` ชั่วคราวภายใน `try/finally` ใน `install-vault-agent.ps1` |
| `ISS-007` | `Start-Process -PassThru` คืนค่า `$process.ExitCode` เป็น null หลัง `WaitForExit(int)` | พฤติกรรมของ PowerShell `Start-Process` กับ process ที่ปิดเร็ว | ใช้ `System.Diagnostics.Process` + `ProcessStartInfo` ร่วมกับ `ReadToEndAsync()` และ `WaitForExit()` ใน `start-vault-agent.ps1` |

## 5. Learning (สำหรับอนาคต)
- **What Worked**: การแปลง Windows path เป็น `/` ใน HCL (`ConvertTo-HclPath`) และแยก `template_config { exit_on_retry_failure = true }` สำหรับ `-RunOnce` ทำให้คุม timeout และ test automation ได้แม่นยำ
- **Pitfalls / Watch-outs**: ใน PowerShell 5.1 ต้องใช้ `System.Diagnostics.Process` แทน `Start-Process` เมื่อต้องการจับ `ExitCode` + stdout/stderr + timeout พร้อมกัน
- **Actionable Takeaway**: ใช้ pattern `System.Diagnostics.Process` และ `try/finally` cleanup process ใน `scripts/verify-e2e.ps1` (Task 7) ด้วย

## 6. Approval
- **Status**: `Approved`
- **Reviewer**: User (Orchestrator PR Review: Approved & Merged PR #3)
- **Approved At**: `2026-12-19T10:43:19+07:00`
- **Notes**: รอผู้ใช้งานยืนยัน Approve เพื่อปิดงานภาพรวมหลังจบทุก Task
