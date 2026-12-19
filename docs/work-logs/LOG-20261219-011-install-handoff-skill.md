# Work Log: LOG-20261219-011-install-handoff-skill

- **log_id**: `LOG-20261219-011`
- **Date**: 2026-12-19
- **Summary**: ติดตั้ง skill `handoff` จาก `mattpocock/skills@handoff` แบบ project scope ลงใน `.agents/skills/handoff/`
- **Approved**: `Approved`

## Checklist

- [x] ค้นหา skill `handoff` ของ `mattpocock` ผ่าน Skills CLI (`npx.cmd --yes skills find handoff --owner mattpocock`)
- [x] ติดตั้ง `mattpocock/skills@handoff` แบบ project scope (`npx.cmd --yes skills add mattpocock/skills@handoff -y`)
- [x] ตรวจสอบโครงสร้างไฟล์และเนื้อหา `SKILL.md` หลังติดตั้งใน `.agents/skills/handoff/`
- [x] บันทึก Work Log (`LOG-20261219-011`)

## Testing

- รัน `Get-ChildItem -Path "d:\Github\Webfront-Net10\.agents\skills\handoff" -Recurse` (Exit code `0`) พบไฟล์ครบถ้วน:
  - `.agents/skills/handoff/SKILL.md` (1154 bytes)
  - `.agents/skills/handoff/agents/openai.yaml` (146 bytes)
- อ่านไฟล์ `.agents/skills/handoff/SKILL.md` ตรวจสอบเนื้อหาเรียบร้อย

## Evidence

- Command 1: `npx.cmd --yes skills find handoff --owner mattpocock`
  - Result: Exit code `0`, พบ `mattpocock/skills@handoff` (1.3M installs, https://skills.sh/mattpocock/skills/handoff)
- Command 2: `npx.cmd --yes skills add mattpocock/skills@handoff -y`
  - Result: Exit code `0`, `✓ handoff (copied) → .\.agents\skills\handoff`, Security Risk: Gen `Safe`, Socket `0 alerts`, Snyk `Low Risk`
- Installed files:
  - `.agents/skills/handoff/SKILL.md`
  - `.agents/skills/handoff/agents/openai.yaml`

## Issues / Root Cause / Resolution / Learning

- **Issue**: การรัน `npx` โดยตรงบน Windows PowerShell ถูกบล็อกด้วย Execution Policy (`PSSecurityException: npx.ps1 cannot be loaded`)
- **Root Cause**: PowerShell Execution Policy ไม่อนุญาตให้รันสคริปต์ `npx.ps1` ที่ไม่ได้เซ็นชื่อดิจิทัล
- **Resolution**: ใช้ `npx.cmd` แทน `npx`
- **Learning**: บนเครื่อง Windows นี้ให้เรียก `npx.cmd` เมื่อใช้งาน Skills CLI หรือ npm package binaries ผ่าน PowerShell
