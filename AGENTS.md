# Workspace Rules — Task Governance & Learning

ทุกงาน (Task) ใน Repository นี้ **ต้อง** ปฏิบัติตามมาตรฐาน 5 องค์ประกอบหลัก ได้แก่ **Checklist**, **Testing**, **Evidence**, **Log (`log_id`)**, และ **Approved** เพื่อความถูกต้อง ตรวจสอบย้อนหลังได้ และสะสมองค์ความรู้ (Learning) สำหรับงานในอนาคต

## 1. Mandatory 5 Pillars (บังคับทุกงาน)

1. **`log_id` & Work Log (`docs/work-logs/`)**
   - ทุกงานต้องมี `log_id` รูปแบบ `LOG-YYYYMMDD-NNN` (เช่น `LOG-20261219-001`) โดยรันเลขลำดับต่อจากไฟล์ล่าสุดของวันนั้นใน `docs/work-logs/`
   - ต้องบันทึกไฟล์ Log ไว้ที่ `docs/work-logs/<log_id>-<short-slug>.md` โดยอ้างอิงโครงสร้างจาก [docs/work-logs/_template.md](./docs/work-logs/_template.md)
   - ต้องบันทึก **Issue ที่เกิดขึ้น**, **Root Cause**, **วิธีแก้ไขปัญหา (Resolution)** และ **Learning สำหรับอนาคต** (แม้ไม่มี Issue ก็ให้ระบุ `None` และสรุป Key Learning ของงานนั้น)

2. **Checklist**
   - กำหนดรายการตรวจสอบ (Acceptance & Verification Checklist) ของงานนั้นให้ชัดเจน
   - ทุกรายการต้องมีสถานะ `[x]` (ผ่าน) หรือ `[-]` (N/A พร้อมเหตุผล) ก่อนขออนุมัติปิดงาน

3. **Testing**
   - ต้องทดสอบจริงหลังการแก้ไขครั้งสุดท้าย (เช่น `dotnet build`, `dotnet test`, script verification, browser check, หรือการตรวจสอบไฟล์/โครงสร้าง)
   - ห้ามกล่าวอ้างว่าผ่านหากยังไม่ได้รันตรวจสอบจริงหลังแก้ไขล่าสุด

4. **Evidence**
   - ต้องแนบหลักฐานที่ตรวจสอบได้จริงใน Log และสรุปผล เช่น คำสั่งที่รัน, ผลลัพธ์/Exit code, Path ของไฟล์ที่สร้าง/แก้ไข, หรือ Screenshot

5. **Approved**
   - งานที่มีผลกระทบสำคัญ (เช่น แก้ไขโครงสร้างหลัก, ลบข้อมูล, เปลี่ยน security/config สำคัญ) ต้องขออนุมัติก่อนดำเนินการ
   - ก่อนปิดงานทุกครั้ง ต้องสรุปสถานะ `Approved: Pending` พร้อม Checklist / Testing / Evidence / `log_id` ให้ผู้ใช้งานตรวจสอบและอนุมัติ เมื่อผู้ใช้งานยืนยันแล้วจึงอัปเดตสถานะใน Log เป็น `Approved`

## 2. Workflow Reference

- ใช้ Skill [task-governance](./.agents/skills/task-governance/SKILL.md) เป็นขั้นตอนมาตรฐานในการดำเนินงานทุกครั้ง
