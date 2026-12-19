---
log_id: LOG-20261219-010
date: 2026-12-19
title: "Create intregation-on-k8s Branch, Archify Vault-on-K8s Architecture & Auth Flows, and Feature Task Plan"
status: Approved
approved_by: "User"
approved_at: "2026-12-19"
---

# LOG-20261219-010: Create `intregation-on-k8s` Branch, Archify Vault-on-K8s Architecture & Auth Flows, and Feature Task Plan

## Summary
สร้างและสลับมายัง Git Branch `intregation-on-k8s` จาก `main` เพื่อเตรียมย้าย HashiCorp Vault `1.21.4` จาก Docker Compose ไป Deploy บน Kubernetes (`kind-webfront-k8s`) พร้อมจัดทำไดอะแกรม `/archify` ครบ 4 ชุด (Architecture, IIS `auth/cert` Sequence, K8s `auth/kubernetes` Sequence, และ Vault-on-K8s Lifecycle Workflow) และแตกแผนงานแบบ Feature-by-Feature (`Feature 1..5`) เพื่อขออนุมัติก่อนดำเนินการเปลี่ยนโครงสร้าง Infrastructure จริง

## 1. Checklist
- [x] แตก Branch ใหม่ชื่อ `intregation-on-k8s` และสลับการทำงานมาที่ Branch นี้แล้ว
- [x] จัดทำ `/archify` Architecture Diagram ครอบคลุม K8s + HashiCorp Vault on K8s + IIS Auth Prerequisites & Conditions (`vault-on-k8s-architecture.html`)
- [x] จัดทำ `/archify` Sequence Diagram สำหรับ IIS `auth/cert` รายแอป (Vault Agent + Direct mTLS + Fail-Safe) (`auth-cert-iis-flow.html`)
- [x] จัดทำ `/archify` Sequence Diagram สำหรับ K8s `auth/kubernetes` รายแอป (ServiceAccount JWT + TokenReview + Sidecar + Fail-Safe) (`auth-k8s-sa-flow.html`)
- [x] จัดทำ `/archify` Workflow Diagram สำหรับ Vault-on-K8s Lifecycle, Port 8200 TLS Passthrough, Unseal และ Secret Rotation (`vault-on-k8s-lifecycle.html`)
- [x] แยกไฟล์ Animation Line Flow ออกจากหน้า Architecture (`vault-on-k8s-flow-animated.stage.html` + animated SVGs `vault-on-k8s-flow-animated-light.svg` / `-dark.svg`) ด้วย `archify story`
- [x] ทดสอบ `archify finalize --quality showcase` (4/4) และ `archify story validate/stage/svg` ผ่านครบหลังแก้ไขครั้งสุดท้าย
- [x] เก็บหลักฐาน (Evidence), บันทึก Issue/Resolution/Learning และจัดทำแผน Feature Task Breakdown (`Feature 1..5`)
- [x] ได้รับการอนุมัติ (Approved) จากผู้ใช้งานก่อนปิดงานออกแบบและเริ่มลงมือ Feature 1..5

## 2. Testing
| Test / Check | Command / Method | Result | Notes |
| :--- | :--- | :--- | :--- |
| Branch Creation & Checkout | `git checkout -b intregation-on-k8s; git branch --show-current` | `PASS` | Active branch: `intregation-on-k8s`, Exit `0` |
| Archify Doctor Check | `node .agents/skills/archify/bin/archify.mjs doctor` | `PASS` | All renderers, schemas, finalize & visual-check runtimes OK, Exit `0` |
| Architecture Diagram Finalize | `node .agents/skills/archify/bin/archify.mjs finalize architecture docs/diagrams/vault-on-k8s-architecture.json docs/diagrams/vault-on-k8s-architecture.html --quality showcase --json` | `PASS` | `validate/deliver/check/browser-check: pass`, `diagnostics: 0`, Exit `0` |
| IIS `auth/cert` Sequence Finalize | `node .agents/skills/archify/bin/archify.mjs finalize sequence docs/diagrams/auth-cert-iis-flow.json docs/diagrams/auth-cert-iis-flow.html --quality showcase --out-dir docs/diagrams/review-2 --json` | `PASS` | `validate/deliver/check/browser-check: pass`, `diagnostics: 0`, Exit `0` |
| K8s `auth/kubernetes` Sequence Finalize | `node .agents/skills/archify/bin/archify.mjs finalize sequence docs/diagrams/auth-k8s-sa-flow.json docs/diagrams/auth-k8s-sa-flow.html --quality showcase --out-dir docs/diagrams/review-2 --json` | `PASS` | `validate/deliver/check/browser-check: pass`, `diagnostics: 0`, Exit `0` |
| Vault-on-K8s Lifecycle Workflow Finalize | `node .agents/skills/archify/bin/archify.mjs finalize workflow docs/diagrams/vault-on-k8s-lifecycle.json docs/diagrams/vault-on-k8s-lifecycle.html --quality showcase --json` | `PASS` | `validate/deliver/check/browser-check: pass`, `diagnostics: 0`, Exit `0` |
| Animated Flow Story Validate / Stage / SVG | `node .agents/skills/archify/bin/archify.mjs story validate/stage/svg docs/diagrams/vault-on-k8s-flow-story.json ...` | `PASS` | 7 steps, `66.5s` loop, generated `.stage.html` + `-light.svg` + `-dark.svg`, Exit `0` |

## 3. Evidence
- **Git Branch**: `intregation-on-k8s` (branched from `main` at `53dea6f`)
- **Files Created**:
  - `docs/diagrams/vault-on-k8s-architecture.json` & `docs/diagrams/vault-on-k8s-architecture.html`
  - `docs/diagrams/auth-cert-iis-flow.json` & `docs/diagrams/auth-cert-iis-flow.html`
  - `docs/diagrams/auth-k8s-sa-flow.json` & `docs/diagrams/auth-k8s-sa-flow.html`
  - `docs/diagrams/vault-on-k8s-lifecycle.json` & `docs/diagrams/vault-on-k8s-lifecycle.html`
  - `docs/diagrams/vault-on-k8s-flow-story.json`, `docs/diagrams/vault-on-k8s-flow-animated.stage.html`, `docs/diagrams/vault-on-k8s-flow-animated-light.svg`, `docs/diagrams/vault-on-k8s-flow-animated-dark.svg`
  - `docs/work-logs/LOG-20261219-010-vault-on-k8s-archify-and-plan.md`
  - `docs/work-logs/README.md` (updated index)
- **Verification Output Summary**:
  ```text
  vault-on-k8s-architecture.html : gates={validate:pass, deliver:pass, check:pass, browser-check:pass}, diagnostics=0, exit=0
  auth-cert-iis-flow.html        : gates={validate:pass, deliver:pass, check:pass, browser-check:pass}, diagnostics=0, exit=0
  auth-k8s-sa-flow.html          : gates={validate:pass, deliver:pass, check:pass, browser-check:pass}, diagnostics=0, exit=0
  vault-on-k8s-lifecycle.html    : gates={validate:pass, deliver:pass, check:pass, browser-check:pass}, diagnostics=0, exit=0
  ```

## 4. Issues & Resolutions

| Issue ID | Symptom (อาการ/Error) | Root Cause (สาเหตุ) | Resolution (วิธีแก้ไข) |
| :--- | :--- | :--- | :--- |
| `ISS-001` | `auth-cert-iis-flow` และ `auth-k8s-sa-flow` ไม่ผ่าน `validate` (`sequence/message-spacing`, `sequence/note-overlap`) และต่อมาไม่ผ่าน `browser-check` (`viewer/primary-label-collision` segment caption spill ~3px) | ระยะห่าง `y` ระหว่างข้อความ/โน้ตภาษาไทยแคบกว่าขั้นต่ำ และข้อความหัว segment ยาวเกิน label mask เล็กน้อย | ปรับค่า `y`, `segments`, `activations` ตาม `verifiedRepair` และย่อหัว segment ให้กระชับ จากนั้นรัน `finalize --out-dir docs/diagrams/review-2` จนผ่านทุกเกต |
| `ISS-002` | `vault-on-k8s-lifecycle` แบบ `layout.mode: "auto"` เกิด `composition/proper-crossing` ระหว่างเส้น error drop กับเส้น return loop ใน lane `guards` | Auto-layout สลับลำดับคอลัมน์ของโหนด exception ที่มี back-edge ทำให้เส้นแนวตั้งตัดกัน | ใช้ Workflow schema v2 แบบกำหนด `col` (`0..5`) วางแต่ละ exception node ตรงคอลัมน์ใต้ step ที่เกิดเหตุพอดี และเชื่อม recovery ไปยังขั้นตอนถัดไป (`config_auth`) ทำให้ 0 crossings และผ่านทุกเกตทันที |

## 5. Learning (สำหรับอนาคต)
- **What Worked**: การเชื่อม Cross-diagram navigation (`href` / `parentHref`) ใน Archify ทำให้เปิดดูภาพรวมจาก `vault-on-k8s-architecture.html` แล้วคลิกเจาะลึกไปแต่ละ Flow ได้ทันที; การระบุ `col: 0..5` ใน Workflow v2 สำหรับแผนภาพที่มีหลาย exception node ใต้แต่ละขั้นช่วยให้ได้ 0 crossings อย่างแน่นอน
- **Pitfalls / Watch-outs**: ข้อความภาษาไทยใน Sequence segment header มีความกว้างพิกเซลมากกว่าที่ประเมินคร่าวๆ ควรเขียนให้กระชับและย้ายคำอธิบายยาวไปไว้ใน `detail` หรือ `cards`; และเมื่อ `browser-check` เคยรันแล้วต้องส่ง `--out-dir <folder>/review-<n>` ในรอบแก้ถัดไป
- **Actionable Takeaway**: ก่อนลงมือย้าย Infrastructure สำคัญ (หยุด Docker Vault + สร้าง `kind` ใหม่เพื่อ map `hostPort 8200 -> NodePort 30820`) ควรออกแบบและยืนยันเรื่อง TLS SAN (`vault.vault.svc.cluster.local` + `localhost`), TLS Passthrough และแผนแยก Feature Task ก่อนเสมอ

## 6. Approval
- **Status**: `Approved`
- **Reviewer**: `User`
- **Approved At**: `2026-12-19`
- **Notes**: Approved by user during Step 0 cleanup prior to merging `intregation-on-k8s` into `main`.
