---
log_id: LOG-20261219-003
date: 2026-12-19
title: "Vault 1.21.4 Docker Compose, Local Root CA PKI & mTLS Bootstrap"
status: Approved
approved_by: "User"
approved_at: "2026-12-19T10:43:19+07:00"
---

# LOG-20261219-003: Vault 1.21.4 Docker Compose, Local Root CA PKI & mTLS Bootstrap

## Summary
ติดตั้งและตั้งค่า HashiCorp Vault `1.21.4` ใน Server Mode (File storage + HTTPS + mTLS) บน Docker Compose พร้อมสคริปต์สร้าง Local Root CA, Server Cert (`localhost`), Authorized Client Cert (`CN=webfront-net10.iis.local`), Unauthorized Client Cert (`CN=unauthorized-service.iis.local`), init/unseal, KV v2 secret seeding, และ `auth/cert` + least-privilege read policy ผ่าน PR #2

## 1. Checklist
- [x] มอบหมายงาน Task 2 ให้ subagent (`feature-engineer`) ทำงานบน branch `feat/vault-docker-pki-bootstrap`
- [x] สร้าง `docker-compose.yml` (`hashicorp/vault:1.21.4`), `vault/config/vault.hcl`, `vault/policies/webfront-net10-read.hcl`, `certs/README.md`
- [x] สร้าง `scripts/generate-certs.ps1`, `scripts/unseal-vault.ps1`, `scripts/bootstrap-vault.ps1`
- [x] ทดสอบ Bootstrap Vault + Authorized mTLS Login (HTTP 200) + Unauthorized mTLS Reject (HTTP 400) + Persistence หลัง Restart Container
- [x] ตรวจสอบความเข้ากันได้ของ `.pfx` กับ `.NET 10` (`X509CertificateLoader.LoadPkcs12FromFile`) และตรวจสอบ `.gitignore` ไม่ให้ secret หลุดเข้า Git
- [x] Orchestrator Review ผ่านและ Squash Merge PR #2 เข้า `main` แล้วลบ branch `feat/vault-docker-pki-bootstrap`
- [x] ได้รับการอนุมัติ (Approved) จากผู้ใช้งานสำหรับปิดงาน

## 2. Testing
| Test / Check | Command / Method | Result | Notes |
| :--- | :--- | :--- | :--- |
| PowerShell AST Parse Check | `[System.Management.Automation.Language.Parser]::ParseFile(...)` on `scripts/*.ps1` | `PASS` | 0 parse errors (`bootstrap-vault.ps1`, `generate-certs.ps1`, `unseal-vault.ps1`) |
| Live Vault Bootstrap & Persistence | `powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\bootstrap-vault.ps1 -VerifyPersistence` | `PASS` | Exit code 0; Vault `1.21.4` running, unsealed, KV v2 seeded & persisted across `docker compose restart` |
| Authorized mTLS Auth & KV Read | `POST /v1/auth/cert/login` (`CN=webfront-net10.iis.local`) + `GET /v1/secret/data/webfront-net10` | `PASS` | HTTP 200; policy `webfront-net10-read`; ได้ค่า `Secret from HashiCorp Vault 1.21.4 (mTLS Auth Passed!)` |
| Unauthorized mTLS Rejection | `POST /v1/auth/cert/login` (`CN=unauthorized-service.iis.local`) | `PASS` | Rejected HTTP 400 ตามเงื่อนไข `allowed_common_names` |
| `.NET 10` PKCS#12 Load | `X509CertificateLoader.LoadPkcs12FromFile` | `PASS` | โหลด `webfront-net10.pfx` และ `unauthorized-service.pfx` พร้อม Private Key สำเร็จ |

## 3. Evidence
- **PR URL**: https://github.com/paradorn-git/webfront-kube-hashicorp-net10/pull/2
- **Review Comment**: https://github.com/paradorn-git/webfront-kube-hashicorp-net10/pull/2#issuecomment-7859749192
- **Merge Commit (`main`)**: `8e59f6b` (`feat(vault): add Docker Compose Vault 1.21.4, PKI generator, and mTLS bootstrap scripts (#2)`)
- **Branch Cleanup**: `origin/feat/vault-docker-pki-bootstrap` และ local `feat/vault-docker-pki-bootstrap` ถูกลบแล้ว
- **Files Created**:
  - `docker-compose.yml`
  - `vault/config/vault.hcl`
  - `vault/policies/webfront-net10-read.hcl`
  - `certs/README.md`
  - `scripts/generate-certs.ps1`
  - `scripts/unseal-vault.ps1`
  - `scripts/bootstrap-vault.ps1`
- **Key Output**:
  ```text
  [Bootstrap Check] Authorized mTLS login PASSED (HTTP 200; policies: [default, webfront-net10-read]; token redacted).
  [Bootstrap Check] KV v2 read PASSED (VaultSecretMessage='Secret from HashiCorp Vault 1.21.4 (mTLS Auth Passed!)', SecretSource='HashiCorp Vault 1.21.4 KV v2', ServiceIdentity='webfront-net10.iis.local').
  [Negative Test] Unauthorized mTLS login REJECTED as expected (HTTP 400).
  [Persistence Check] Restarting Vault container via 'docker compose restart'...
  Vault unsealed successfully (applied 1 key(s), version: 1.21.4).
  [Persistence Check] KV v2 read PASSED (VaultSecretMessage='Secret from HashiCorp Vault 1.21.4 (mTLS Auth Passed!)').
  ```

## 4. Issues & Resolutions
| Issue ID | Symptom (อาการ/Error) | Root Cause (สาเหตุ) | Resolution (วิธีแก้ไข) |
| :--- | :--- | :--- | :--- |
| `ISS-003` | Vault container fail ด้วย `bind: address already in use` ตอนใช้ `command: server -config=/vault/config/vault.hcl` | `docker-entrypoint.sh` ของ `hashicorp/vault:1.21.4` ขยาย subcommand `server` โดยเติม `-config=/vault/config` ซ้ำอีกรอบ | เปลี่ยนใน `docker-compose.yml` เป็น `command: vault server -config=/vault/config/vault.hcl` |
| `ISS-004` | `openssl req -new` error หา `psqlODBC\etc\openssl.cnf` ไม่เจอ | `OPENSSL_CONF` ในเครื่องชี้ไปยัง path ของ PostgreSQL ที่ไม่มีไฟล์อยู่จริง | สร้างไฟล์ `-config` ชั่วคราวแบบ UTF-8 no-BOM ใน `scripts/generate-certs.ps1` |
| `ISS-005` | PowerShell `HttpWebRequest` ส่ง `PUT` + `Expect: 100-continue` ร่วมกับ TLS client cert | พฤติกรรม default `Expect100Continue` ของ .NET Framework บน PS 5.1 | ปิด `Expect100Continue = false` และส่ง policy ผ่าน `docker exec -i ... vault policy write ... -` |

## 5. Learning (สำหรับอนาคต)
- **What Worked**: การตั้ง `tls_require_and_verify_client_cert = false` (`VerifyClientCertIfGiven`) ช่วยให้ `/v1/sys/health` และ negative test (`unauthorized-service`) ได้รับ HTTP status code ที่ชัดเจนโดยไม่โดน reset TLS socket
- **Pitfalls / Watch-outs**: Image `hashicorp/vault:1.21.4` จะ auto-inject `-config=/vault/config` เมื่อใช้ `command: server ...` จึงควรขึ้นต้นด้วย `command: vault server -config=...`
- **Actionable Takeaway**: ตรวจสอบ `OPENSSL_CONF` เสมอบน Windows และหลีกเลี่ยง default config โดยส่ง `-config` file เฉพาะกิจทุกครั้ง

## 6. Approval
- **Status**: `Approved`
- **Reviewer**: User (Orchestrator PR Review: Approved & Merged PR #2)
- **Approved At**: `2026-12-19T10:43:19+07:00`
- **Notes**: รอผู้ใช้งานยืนยัน Approve เพื่อปิดงานภาพรวมหลังจบทุก Task
