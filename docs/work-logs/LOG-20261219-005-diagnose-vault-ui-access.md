---
log_id: LOG-20261219-005
date: 2026-12-19
title: "Diagnose HashiCorp Vault UI Access Failure (HTTP vs HTTPS & Untrusted Local Root CA)"
status: Approved
approved_by: "User"
approved_at: "2026-12-19T10:43:19+07:00"
---

# LOG-20261219-005: Diagnose HashiCorp Vault UI Access Failure (HTTP vs HTTPS & Untrusted Local Root CA)

## Summary
ตรวจสอบสาเหตุที่ผู้ใช้งานไม่สามารถเปิด HashiCorp Vault UI ได้ พบว่า Docker container `webfront-vault` (`hashicorp/vault:1.21.4`) ทำงานปกติ (`Initialized: true`, `Sealed: false`, `ui = true`) แต่ไม่สามารถเข้าผ่าน `http://` ได้เนื่องจาก Vault listener เปิดใช้งาน TLS/HTTPS เท่านั้น อีกทั้ง Local Root CA (`CN=Webfront-Net10 Local Root CA`) ยังไม่ได้ถูกติดตั้งใน Windows Certificate Store ประกอบกับ Vault ส่ง Header `Strict-Transport-Security` (HSTS) จึงทำให้เบราว์เซอร์ปฏิเสธการเชื่อมต่อเมื่อเข้าผ่าน HTTP หรือติดคำเตือนใบรับรองเมื่อเข้าผ่าน HTTPS งานนี้เป็นการตรวจสอบแบบ read-only โดยไม่ได้แก้ไขไฟล์ config หรือ Certificate Store

## 1. Checklist
- [x] เข้าใจ Requirement และขอบเขตงานครบถ้วน (ตรวจสอบสาเหตุที่เปิด HashiCorp Vault ไม่ขึ้นโดยไม่แก้ config/system โดยพลการ)
- [-] ดำเนินการแก้ไข/สร้างไฟล์ตามเป้าหมายแล้ว (N/A — งานตรวจสอบวินิจฉัยแบบ read-only ไม่มีการแก้ไข config, Docker หรือ Windows Certificate Store; สร้าง/อัปเดตเฉพาะไฟล์ Work Log)
- [x] ทดสอบ (Testing) หลังการแก้ไขครั้งสุดท้ายแล้ว
- [x] เก็บหลักฐาน (Evidence) ครบถ้วน
- [x] บันทึก Issue, Resolution และ Learning เรียบร้อย
- [ ] ได้รับการอนุมัติ (Approved) จากผู้ใช้งาน

## 2. Testing
| Test / Check | Command / Method | Result | Notes |
| :--- | :--- | :--- | :--- |
| Container & Port 8200 Status | `docker ps -a` & `Get-NetTCPConnection -LocalPort 8200` | `PASS` | `webfront-vault` (`hashicorp/vault:1.21.4`) สถานะ `Up`, map พอร์ต `0.0.0.0:8200->8200/tcp` และ `[::]:8200->8200/tcp` |
| Vault Seal & Init Status | `docker exec webfront-vault vault status -tls-skip-verify` | `PASS` | `Initialized: true`, `Sealed: false`, `Version: 1.21.4` |
| Vault Server Logs | `docker logs webfront-vault --tail 50` | `PASS (Confirmed Error)` | พบ error `client sent an HTTP request to an HTTPS server` ซ้ำหลายครั้งจาก `172.18.0.1` |
| HTTP vs HTTPS UI Probe | `curl.exe -skI http://127.0.0.1:8200/ui/` vs `https://127.0.0.1:8200/ui/` | `PASS` | HTTP ได้ `HTTP/1.0 400 Bad Request`; HTTPS ได้ `HTTP/1.1 200 OK` พร้อม `Strict-Transport-Security: max-age=31536000; includeSubDomains` |
| Vault Health API | `curl.exe -sk https://127.0.0.1:8200/v1/sys/health` | `PASS` | ตอบ JSON `{"initialized":true,"sealed":false,...,"version":"1.21.4"}` |
| Windows Root CA Trust Check | `Get-ChildItem Cert:\CurrentUser\Root` & `Cert:\LocalMachine\Root` | `PASS (Confirmed Untrusted)` | `certs/root-ca.crt` (`E1EF0A860548F455FBC11A5B8B74874B18318E43`) ยังไม่ถูก trust (`False` ทั้งคู่) |
| Work Log & Index Verification | PowerShell `Test-Path`, `Select-String`, `git status --short` + live `curl.exe -skI https://127.0.0.1:8200/ui/` | `PASS` | ตรวจหลังแก้ไขไฟล์ Work Log ครั้งสุดท้ายเรียบร้อย |

## 3. Evidence
- **Files Changed**:
  - `docs/work-logs/LOG-20261219-005-diagnose-vault-ui-access.md` (created)
  - `docs/work-logs/README.md` (updated index)
- **Command Outputs / Logs**:
  ```text
  $ docker logs webfront-vault --tail 50
  2026-12-19T02:58:08.188Z [INFO]  core: vault is unsealed
  2026-12-19T03:10:18.157Z [INFO]  http: TLS handshake error from 172.18.0.1:41990: client sent an HTTP request to an HTTPS server
  ...
  2026-12-19T03:14:05.215Z [INFO]  http: TLS handshake error from 172.18.0.1:50530: client sent an HTTP request to an HTTPS server

  $ docker exec webfront-vault vault status -tls-skip-verify
  Initialized     true
  Sealed          false
  Version         1.21.4

  $ curl.exe -skI http://127.0.0.1:8200/ui/
  HTTP/1.0 400 Bad Request

  $ curl.exe -skI https://127.0.0.1:8200/ui/
  HTTP/1.1 200 OK
  Content-Type: text/html; charset=utf-8
  Strict-Transport-Security: max-age=31536000; includeSubDomains

  $ curl.exe -sk https://127.0.0.1:8200/v1/sys/health
  {"initialized":true,"sealed":false,"standby":false,"performance_standby":false,"replication_performance_mode":"disabled","replication_dr_mode":"disabled","server_time_utc":1797650053,"version":"1.21.4","enterprise":false,"cluster_name":"vault-cluster-f83d1fe0","cluster_id":"a027fea1-cf5d-3164-f1be-bce4066927b3","echo_duration_ms":0,"clock_skew_ms":0,"replication_primary_canary_age_ms":0}

  $ Cert check (certs/vault-server.crt & certs/root-ca.crt)
  Subject: CN=localhost | Issuer: CN=Webfront-Net10 Local Root CA
  SAN: DNS Name=localhost, IP Address=127.0.0.1
  RootCA Thumbprint: E1EF0A860548F455FBC11A5B8B74874B18318E43
  Trusted in CurrentUser\Root: False
  Trusted in LocalMachine\Root: False
  ```

## 4. Issues & Resolutions
| Issue ID | Symptom (อาการ/Error) | Root Cause (สาเหตุ) | Resolution (วิธีแก้ไข) |
| :--- | :--- | :--- | :--- |
| `ISS-001` | เปิด Vault UI ไม่ขึ้น (`400 Bad Request` / connection error) เมื่อเข้า URL แบบ `http://` | `vault/config/vault.hcl` กำหนด `listener "tcp"` ให้เปิดใช้ TLS (`tls_cert_file` / `tls_key_file`) จึงไม่รับ plaintext HTTP และ log `client sent an HTTP request to an HTTPS server` | เปลี่ยนไปเข้าผ่าน HTTPS ที่ `https://localhost:8200/ui/` (หรือ `https://127.0.0.1:8200/ui/`) |
| `ISS-002` | เบราว์เซอร์แจ้งเตือนใบรับรองไม่น่าเชื่อถือ / ปิดกั้นไม่ให้กด Proceed เมื่อเข้า `https://localhost:8200/ui/` | `certs/root-ca.crt` (`CN=Webfront-Net10 Local Root CA`) ยังไม่ถูกติดตั้งใน Windows Root Store (`CurrentUser\Root` / `LocalMachine\Root`) และ Vault ส่ง Header `Strict-Transport-Security: max-age=31536000; includeSubDomains` | แนะนำให้ติดตั้ง Root CA ด้วยคำสั่ง `Import-Certificate -FilePath "d:\Github\Webfront-Net10\certs\root-ca.crt" -CertStoreLocation Cert:\CurrentUser\Root` (หรือพิมพ์ `thisisunsafe` บนหน้าเตือนของ Chrome/Edge เพื่อทดสอบชั่วคราว) และหากเบราว์เซอร์เด้งถาม client certificate ให้กด **Cancel** |

## 5. Learning (สำหรับอนาคต)
- **What Worked**: การตรวจ `docker logs webfront-vault` ควบคู่กับ `curl.exe -skI` ทั้ง HTTP และ HTTPS และตรวจ Windows Certificate Store ช่วยชี้ขาดได้ทันทีว่า Vault ทำงานปกติและปัญหาอยู่ที่ protocol + local CA trust
- **Pitfalls / Watch-outs**:
  1. Vault listener ที่เปิด TLS จะส่ง `Strict-Transport-Security` header กลับมาด้วย ทำให้ Chrome/Edge บล็อกปุ่ม "Proceed to localhost (unsafe)" หาก Root CA ยังไม่ถูก trust
  2. การตั้งค่า `tls_client_ca_file` ร่วมกับ `tls_require_and_verify_client_cert = false` ทำให้เบราว์เซอร์อาจแสดงหน้าต่างเลือก client certificate (ผู้ใช้สามารถกด Cancel เพื่อเข้าหน้า Token login ได้)
- **Actionable Takeaway**: ในคู่มือหรือสคริปต์ bootstrap ควรระบุ URL ของ Vault UI ให้ชัดเจนว่าเป็น `https://localhost:8200/ui/` พร้อมขั้นตอนเสริมในการ trust `certs/root-ca.crt` ใน `Cert:\CurrentUser\Root` สำหรับการเปิดดูผ่านเบราว์เซอร์บนเครื่องพัฒนา

## 6. Approval
- **Status**: `Approved`
- **Reviewer**: `User`
- **Approved At**: `2026-12-19T10:43:19+07:00`
- **Notes**: `-`
