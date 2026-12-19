---
log_id: LOG-YYYYMMDD-NNN
date: YYYY-MM-DD
title: "<Short Task Title>"
status: Pending Approval # In Progress | Pending Approval | Approved
approved_by: ""
approved_at: ""
---

# <log_id>: <Short Task Title>

## Summary
อธิบายภาพรวมของงาน เป้าหมาย และขอบเขตที่ทำ

## 1. Checklist
- [ ] เข้าใจ Requirement และขอบเขตงานครบถ้วน
- [ ] ดำเนินการแก้ไข/สร้างไฟล์ตามเป้าหมายแล้ว
- [ ] ทดสอบ (Testing) หลังการแก้ไขครั้งสุดท้ายแล้ว
- [ ] เก็บหลักฐาน (Evidence) ครบถ้วน
- [ ] บันทึก Issue, Resolution และ Learning เรียบร้อย
- [ ] ได้รับการอนุมัติ (Approved) จากผู้ใช้งาน

## 2. Testing
| Test / Check | Command / Method | Result | Notes |
| :--- | :--- | :--- | :--- |
| `<test name>` | `<command>` | `PASS / FAIL / N/A` | `<details>` |

## 3. Evidence
- **Files Changed**:
  - `<path/to/file>`
- **Command Outputs / Logs**:
  ```text
  <paste key output or verification result>
  ```

## 4. Issues & Resolutions
> หากไม่มี Issue ให้ระบุ `None — ไม่พบปัญหาในการดำเนินงาน`

| Issue ID | Symptom (อาการ/Error) | Root Cause (สาเหตุ) | Resolution (วิธีแก้ไข) |
| :--- | :--- | :--- | :--- |
| `ISS-001` | `<error/symptom>` | `<root cause>` | `<how it was fixed>` |

## 5. Learning (สำหรับอนาคต)
- **What Worked**: `<สิ่งที่ทำแล้วได้ผลดี>`
- **Pitfalls / Watch-outs**: `<ข้อควรระวังสำหรับงานถัดไป>`
- **Actionable Takeaway**: `<แนวทาง/Pattern ที่ควรนำไปใช้ซ้ำ>`

## 6. Approval
- **Status**: `Pending`
- **Reviewer**: `<User>`
- **Approved At**: `-`
- **Notes**: `-`
