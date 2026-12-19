---
log_id: LOG-20261219-001
date: 2026-12-19
title: "Setup Task Governance Rules & Workflow"
status: Pending Approval
approved_by: ""
approved_at: ""
---

# LOG-20261219-001: Setup Task Governance Rules & Workflow

## Summary
เพิ่ม Rules (`AGENTS.md`), Workflow Skill (`task-governance`), และระบบจัดเก็บ Work Log (`docs/work-logs/`) เพื่อให้ทุกงานใน Repository มี Checklist, Testing, Evidence, Log (`log_id` + Issue/Resolution/Learning), และ Approval Gate ก่อนปิดงาน

## 1. Checklist
- [x] ตรวจสอบโครงสร้าง `.agents/` และคู่มือ Antigravity Customizations
- [x] สร้าง Workspace Rule ใน `AGENTS.md` บังคับใช้ 5 Pillars (Checklist, Testing, Evidence, Log, Approved)
- [x] สร้าง Workflow Skill `.agents/skills/task-governance/SKILL.md`
- [x] สร้าง Work Log Template (`docs/work-logs/_template.md`) และ Index (`docs/work-logs/README.md`)
- [x] สร้าง Work Log แรก `LOG-20261219-001` และตรวจสอบไฟล์ทั้งหมด
- [ ] ได้รับการอนุมัติ (Approved) จากผู้ใช้งาน

## 2. Testing
| Test / Check | Command / Method | Result | Notes |
| :--- | :--- | :--- | :--- |
| File & Size Verification | `Get-Item` on all created files | `PASS` | ตรวจสอบว่าไฟล์มีอยู่จริง และ `AGENTS.md` ขนาดไม่เกิน 24,000 bytes |
| Skill Frontmatter Check | `Select-String` / `read_file` on `SKILL.md` | `PASS` | มี `name` และ `description` ครบตามมาตรฐาน |

## 3. Evidence
- **Files Created**:
  - `AGENTS.md`
  - `.agents/skills/task-governance/SKILL.md`
  - `docs/work-logs/_template.md`
  - `docs/work-logs/README.md`
  - `docs/work-logs/LOG-20261219-001-setup-task-governance.md`
- **Command Outputs**:
  ```text
  Verified after final edit (see verification command output in session).
  ```

## 4. Issues & Resolutions
None — ไม่พบปัญหาในการดำเนินงาน

## 5. Learning (สำหรับอนาคต)
- **What Worked**: การแยกส่วนระหว่าง `AGENTS.md` (Always-on Rule ที่กระชับ) กับ `.agents/skills/task-governance/SKILL.md` (ขั้นตอนละเอียดแบบ Progressive Disclosure) ช่วยไม่ให้เปลือง Context Budget ของ Rule
- **Pitfalls / Watch-outs**: ไฟล์ Rule (`AGENTS.md`) มีขีดจำกัด 24,000 bytes จึงควรเก็บเฉพาะกฎหลักที่กระชับ แล้วอ้างอิงรายละเอียดไปที่ Skill และ Template แทน
- **Actionable Takeaway**: ทุกงานถัดไปให้เริ่มจากการเช็ก `docs/work-logs/` เพื่อรัน `log_id` ใหม่และสร้างไฟล์ Log ตาม `_template.md` ทันที

## 6. Approval
- **Status**: `Pending`
- **Reviewer**: User
- **Approved At**: `-`
- **Notes**: รอผู้ใช้งานตรวจสอบและยืนยัน Approve เพื่อปิดงาน
