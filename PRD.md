# Webfront (.NET 10 on IIS) Integration with HashiCorp Vault 1.21.4

POC สำหรับเชื่อมต่อและยืนยันตัวตนระหว่าง **Webfront (.NET 10)** ที่ Deploy บน **IIS (Windows)** กับ **HashiCorp Vault 1.21.4** โดยใช้แนวทาง **Production Best Practice สำหรับ Workload นอก Kubernetes** (`auth/cert` แบบ **1 Root CA / 1 Service = 1 Client Cert**) เพื่อไม่ให้เครื่อง IIS ต้องยิงเข้า Kubernetes API และแยกโหมด **Local Dev** ให้พัฒนาได้สะดวก

## Stack
- **HashiCorp Vault `1.21.4`** รันบน **Docker Compose** (Server Mode: File/Raft storage + HTTPS + mTLS)
- **HashiCorp Vault Agent `1.21.4`** (`vault.exe` บน Windows Host / Windows Service สำหรับ Mode 1)
- **Webfront `.NET 10`** (ASP.NET Core Razor Pages — Hybrid: Startup `IConfiguration` + Live Test Dashboard)
- **IIS (Windows)** พร้อม `AspNetCoreModuleV2` (ASP.NET Core Hosting Bundle)
- **Native `.NET 10 HttpClient`** (ไม่พึ่ง Third-Party Vault SDK เพื่อคุม mTLS / CA Pinning และแสดง Diagnostic Trace ได้เต็มที่)

---

## Architecture & Security Principles
- **IIS ไม่ยิงเข้า Kubernetes API:** ตามหลัก Security Best Practice, Kubernetes API (`:6443`) คือ Control Plane ไม่ควรเปิดให้เครื่อง IIS ภายนอกเรียกโดยตรง ดังนั้นฝั่ง IIS ใช้ **Vault TLS Certificate Auth (`auth/cert`)** แทน `auth/kubernetes`
- **1 Root CA / 1 Service = 1 Client Cert:**
  - มี **Root CA 1 ตัว** ออก Server Cert ให้ Vault (`localhost`) และออก Client Cert แยกตามแต่ละ IIS Service (เช่น `CN=webfront-net10.iis.local`)
  - ฝั่ง Vault ไม่ต้องเก็บ Cert ราย App แบบตายตัว แต่ตรวจผ่าน Root CA + `allowed_common_names` และผูก Policy แบบ Least-Privilege เฉพาะ KV Path ของ Service นั้น
  - มี Unauthorized Cert (`CN=unauthorized-service.iis.local`) แยกไว้สำหรับทดสอบเคส **Authen ไม่ผ่าน**
- **Future-ready สำหรับ Kubernetes:** หากอนาคตมีการ Deploy Service เข้าไปรันใน Kubernetes Pod สามารถเปิด `auth/kubernetes` เพิ่มบน Vault ตัวเดิมและใช้ KV v2 Secret + Policy ชุดเดียวกันได้ทันที

---

## Operating Modes (เปรียบเทียบทีละแบบ + รองรับ Local Dev)

### 0. Local Dev Mode (`ASPNETCORE_ENVIRONMENT=Development` / `Vault:Mode=Local`)
- พัฒนาและรัน `dotnet run` ได้ทันทีโดยไม่ต้องเปิด Docker หรือ Vault
- ใช้ค่าจาก `appsettings.Development.json` หรือ `dotnet user-secrets` เพื่อไม่ให้ขั้นตอน Dev ที่เครื่องยุ่งยาก

### 1. Mode 1 — Vault Agent (Recommended Production Pattern สำหรับ IIS)
- ดาวน์โหลดและรัน **`vault.exe` (`1.21.4`)** บน Windows Host / Windows Service
- Vault Agent ถือ Client Cert ของ Service ไป Authen กับ Vault ผ่าน `auth/cert` over HTTPS/mTLS และดึง Secret จาก KV v2
- Vault Agent render ไฟล์ `appsettings.vault.json` ลงโฟลเดอร์ที่กำหนด และแอป `.NET 10` อ่านผ่าน `IConfiguration` (`reloadOnChange: true`)
- **ตัวแอป `.NET 10` ไม่ต้องยิง Vault API เองเลย**
- **Auth Fail / Fallback:** หาก Vault Agent ถูกหยุด, Cert ไม่มีสิทธิ์, หรือไม่มีไฟล์ `appsettings.vault.json` → แอปไม่ crash และ fallback แสดงค่าว่างจาก `appsettings.json`

### 2. Mode 2 — Direct mTLS (`.NET 10` คุยกับ Vault โดยตรง)
- แอป `.NET 10` ใช้ **Native `HttpClient`** ยิง `POST /v1/auth/cert/login` และ `GET /v1/secret/data/...` ไปยัง Vault over HTTPS/mTLS โดยตรง
- รองรับการโหลด Client Cert ผ่าน config ได้ 2 แหล่ง:
  - **File-based (ค่าเริ่มต้น):** ไฟล์ `.pfx` + `.crt` ตาม path ใน `appsettings.json`
  - **Windows Certificate Store:** ค้นหาจาก `LocalMachine\My` ด้วย Thumbprint
- **Auth Fail / Fallback:** หากไม่มี Cert, ใช้ Unauthorized Cert, CA ไม่ตรง หรือ Vault ไม่พร้อมใช้งาน → แอปไม่ crash, fallback แสดงค่าว่างจาก `appsettings.json` พร้อมแสดง Step-by-step HTTP/TLS Error Trace

---

## Requirements

### Webfront (.NET 10 Razor Pages — Hybrid)
- สร้างตัวแปรค่าว่างอย่างน้อย 1 ตัวใน `appsettings.json` (เช่น `AppSettings:VaultSecretMessage = ""`)
- **Startup `IConfiguration`:** โหลดค่า Secret เข้า configuration pipeline ตอน boot (ทับค่าว่างเมื่อ Authen ผ่าน / คงค่าว่างเมื่อ Authen ไม่ผ่าน)
- **Dashboard UI:**
  - แสดงค่าดั้งเดิมจาก `appsettings.json` (ค่าว่าง `""`)
  - แสดงค่า Effective Value ที่ใช้งานจริงทั้งกรณี **Authen ผ่าน** (ค่าจาก HashiCorp Vault) และ **Authen ไม่ผ่าน** (ค่าว่างจาก `appsettings.json`)
  - แสดงโหมดที่ใช้งานอยู่ (`Local` / `VaultAgent` / `DirectMtls`), แหล่งโหลด Cert (`File` / `WindowsStore`), สถานะ Auth (`Pass` / `Fail`), และ Step-by-step Diagnostic Trace
  - มีปุ่มทดสอบ Live บนหน้าเว็บ (สลับทดสอบ Pass/Fail ด้วย Cert ที่ถูกต้อง vs Cert ที่ไม่มีสิทธิ์)

### HashiCorp Vault (`1.21.4`) & Scripts
- รัน Vault `1.21.4` ด้วย Docker Compose ใน **Server Mode** (File/Raft storage + HTTPS + mTLS, persist ข้อมูลหลัง restart)
- PowerShell Bootstrap Script อัตโนมัติสำหรับ:
  - สร้าง Local Root CA, Vault Server Cert (`localhost`), Client Cert ของ `webfront-net10.iis.local`, และ Unauthorized Cert (`unauthorized-service.iis.local`)
  - `vault operator init` + `vault operator unseal`
  - เปิด KV v2 และ Initial Secret Key/Value สำหรับ Webfront `.NET 10`
  - เปิด `auth/cert`, ผูก CA + `allowed_common_names`, และสร้าง Least-Privilege Read Policy
- สคริปต์ช่วยดาวน์โหลดและรัน `vault.exe` (`1.21.4`) สำหรับ Mode 1 (Vault Agent)

### IIS Deployment
- Publish แบบ **Framework-dependent**
- PowerShell Deploy Script (`scripts/deploy-iis.ps1`):
  - ตรวจเช็ก IIS และ `AspNetCoreModuleV2`
  - สร้าง AppPool (`No Managed Code`) และ IIS Site
  - ตั้งสิทธิ์ NTFS ให้ IIS AppPool อ่านโฟลเดอร์ `certs` และ `appsettings.vault.json` ได้อัตโนมัติ

---

## Goals & Verification Criteria
1. **Local Dev:** รัน `dotnet run` ได้ทันทีโดยไม่ต้องเปิด Vault/Docker
2. **Vault Bootstrap:** รัน Vault `1.21.4` (HTTPS + mTLS) บน Docker Compose และ initial KV secret + `auth/cert` สำเร็จ
3. **IIS Deployment:** Deploy Webfront `.NET 10` บน IIS สำเร็จ
4. **Mode 1 (Vault Agent) บน IIS:**
   - Auth ผ่าน (`webfront-net10.iis.local` cert) → Vault Agent render `appsettings.vault.json` → หน้าเว็บแสดงค่า Secret จาก Vault โดยแอปไม่ได้ยิง Vault API
   - Auth ไม่ผ่าน (ไม่มีไฟล์/Cert ผิด/Agent หยุด) → หน้าเว็บแสดงค่าว่างจาก `appsettings.json` พร้อมสถานะ Fallback/Fail
5. **Mode 2 (Direct mTLS) บน IIS:**
   - Auth ผ่าน (ทั้ง File-based `.pfx` และรองรับ Windows Cert Store Thumbprint) → หน้าเว็บแสดงค่า Secret จาก Vault
   - Auth ไม่ผ่าน (ใช้ Unauthorized Cert / ไม่มี Cert) → หน้าเว็บแสดงค่าว่างจาก `appsettings.json` พร้อม Error Trace ชัดเจน

---

## Architecture & Data Flow Diagrams
- Architecture Diagram: [docs/diagrams/webfront-vault-architecture.html](docs/diagrams/webfront-vault-architecture.html)
- Data Flow Diagram: [docs/diagrams/webfront-vault-dataflow.html](docs/diagrams/webfront-vault-dataflow.html)
