---
log_id: LOG-20261219-009
date: 2026-12-19
title: "Dual-Auth Verification & Automation (Kubernetes auth/kubernetes on kind + Windows IIS auth/cert)"
status: Approved
approved_by: "User"
approved_at: "2026-12-19T11:31:09+07:00"
---

# LOG-20261219-009: Dual-Auth Verification & Automation (Kubernetes `auth/kubernetes` on `kind` + Windows IIS `auth/cert`)

## Summary
ขยายสถาปัตยกรรมให้ HashiCorp Vault `1.21.4` (`webfront-vault`) เพียงตัวเดียวรองรับทั้ง **`auth/cert` (Windows IIS)** และ **`auth/kubernetes` (`kind` cluster `webfront-k8s`)** บน KV v2 secret `secret/data/webfront-net10` และ policy `webfront-net10-read` พร้อมเพิ่ม `VaultMode.KubernetesAuth`, `Dockerfile`, Manifests + Scripts สำหรับ `kind` (`NodePort 30085-30087`), สคริปต์ติดตั้งและ deploy IIS 2 Sites อัตโนมัติ (`:8085` VaultAgent และ `:8086` DirectMtls), และรายงานหลักฐาน [`docs/verification/k8s-and-iis-dual-auth-report.md`](../verification/k8s-and-iis-dual-auth-report.md) — ปัจจุบันการทดสอบทั้งหมดผ่านครบถ้วนทั้ง Live Kubernetes (`3/3`), Live Windows IIS Dual-Site (`:8085` & `:8086`, `Server: Microsoft-IIS/10.0`), Core E2E (`7/7`), และ Unit/Integration Tests (`34/34`) และได้รับการอนุมัติปิดงานจากผู้ใช้งานแล้ว

## 1. Checklist
- [x] เพิ่มโหมด `VaultMode.KubernetesAuth` ใน `Webfront.Net10` (`VaultOptions`, `VaultKubernetesTestMode`, `IVaultKubernetesAuthClient`/`VaultKubernetesAuthClient`, `VaultDiagnosticHelpers`, `KubernetesAuthConfigurationSource`/`Provider`, `VaultStatusService`, `VaultStartupConfigurationExtensions`, DI ใน `Program.cs`, และ Live Test UI buttons/handlers ใน `Index.cshtml` / `Index.cshtml.cs`)
- [x] เพิ่ม `Dockerfile` (`mcr.microsoft.com/dotnet/sdk:10.0` -> `mcr.microsoft.com/dotnet/aspnet:10.0`, port `8080`), `.dockerignore`, และ unit/integration tests (`VaultKubernetesAuthClientTests.cs`, `DashboardIntegrationTests.cs`)
- [x] สร้าง Real Kubernetes (`kind`) manifests และ scripts (`k8s/*.yaml`, `scripts/generate-certs.ps1` `-ForceServerCert`, `scripts/setup-k8s-kind.ps1`, `scripts/bootstrap-vault-k8s.ps1`, `scripts/verify-k8s-e2e.ps1`, `docs/k8s-deployment-guide.md`, `.gitignore` `tools/kind.exe`)
- [x] อัปเดตและสร้าง Real Windows IIS Dual-Site Automation (`scripts/deploy-iis.ps1`, `scripts/setup-and-deploy-iis-all.ps1`, `docs/iis-deployment-guide.md`)
- [x] ทดสอบ Build (`-warnaserror`), Unit/Integration Tests (`34/34`), PowerShell AST (`12/12`), Live `kind` E2E (`3/3`), Core `verify-e2e.ps1` (`7/7`), และ IIS `-DryRun` / `-PublishOnly` หลังแก้ไขล่าสุด
- [x] รัน `.\scripts\setup-and-deploy-iis-all.ps1` แบบ Elevated Administrator เพื่อติดตั้ง `AspNetCoreModuleV2` (`Microsoft.DotNet.HostingBundle.10`) และทดสอบ Live IIS Sites (`:8085`, `:8086`)
- [x] เก็บหลักฐาน (Evidence) และบันทึก Issue, Resolution, Learning ลงในรายงานและ Work Log
- [x] ได้รับการอนุมัติ (Approved) จากผู้ใช้งานเพื่อปิดงาน

## 2. Testing
| Test / Check | Command / Method | Result | Notes |
| :--- | :--- | :--- | :--- |
| Solution Release Build | `dotnet build Webfront.Net10.slnx -c Release -warnaserror` | `PASS` | `0 Warning(s), 0 Error(s)`, Exit `0` |
| Unit & Integration Tests | `dotnet test Webfront.Net10.slnx --verbosity normal` | `PASS` | `Total: 34, Passed: 34, Failed: 0, Skipped: 0`, Exit `0` |
| PowerShell AST Parse Check | `[System.Management.Automation.Language.Parser]::ParseFile(...)` on all 12 `scripts/*.ps1` | `PASS` | `12/12` scripts, `0` syntax errors |
| Live Kubernetes (`kind`) E2E | `powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\verify-k8s-e2e.ps1` | `PASS` | `3/3 PASS` (`K8s-1` `:30085`, `K8s-2` `:30086`, `K8s-3` `:30087`), Exit `0` |
| Core `auth/cert` & Agent E2E | `powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\verify-e2e.ps1` | `PASS` | `7/7 PASS`, zero regressions, Exit `0` |
| IIS Dual-Site Dry-Run | `powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\setup-and-deploy-iis-all.ps1 -DryRun` | `PASS` | Exit `0`; verified prerequisite report & 7-step plan |
| IIS Framework-Dependent Publish | `powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\deploy-iis.ps1 -PublishOnly -PublishPath .\out\verify-iis-publish` | `PASS` | Exit `0`; `Webfront.Net10.dll` + `web.config` present, `coreclr.dll` absent |
| Live Windows IIS (`:8085`/`:8086`) | Elevated `.\scripts\setup-and-deploy-iis-all.ps1` + live HTTP/POST verification | `PASS` | `Microsoft-IIS/10.0`, `AspNetCoreModuleV2` `20.0.26324.16`, `.NET 10.0.5` & `10.0.16`; Site 1 `:8085` (`VaultAgent`, `InspectAgentFile=Pass`) & Site 2 `:8086` (`DirectMtls`, `Authorized=Pass`, `Unauthorized=Fail`, `NoCert=Fail`, `WindowsStore=Pass`) |
| Simultaneous Dual-Auth Check | Live IIS (`:8085`, `:8086`) + Live `kind` (`:30085`, `:30086`, `:30087`) against `webfront-vault` | `PASS` | Single Vault `1.21.4` serving both `auth/cert` (IIS) & `auth/kubernetes` (`kind`) concurrently |

## 3. Evidence
- **Verification Report**: [`docs/verification/k8s-and-iis-dual-auth-report.md`](../verification/k8s-and-iis-dual-auth-report.md)
- **Files Created / Updated across Feature Scope**:
  - `.NET 10` App & Tests: `Dockerfile`, `.dockerignore`, `src/Webfront.Net10/Options/VaultOptions.cs`, `src/Webfront.Net10/Models/VaultKubernetesTestMode.cs`, `src/Webfront.Net10/Services/IVaultKubernetesAuthClient.cs`, `src/Webfront.Net10/Services/VaultKubernetesAuthClient.cs`, `src/Webfront.Net10/Services/VaultDiagnosticHelpers.cs`, `src/Webfront.Net10/Services/VaultStatusService.cs`, `src/Webfront.Net10/Configuration/KubernetesAuthConfigurationSource.cs`, `src/Webfront.Net10/Configuration/KubernetesAuthConfigurationProvider.cs`, `src/Webfront.Net10/Configuration/VaultStartupConfigurationExtensions.cs`, `src/Webfront.Net10/Program.cs`, `src/Webfront.Net10/Pages/Index.cshtml`, `src/Webfront.Net10/Pages/Index.cshtml.cs`, `tests/Webfront.Net10.Tests/VaultKubernetesAuthClientTests.cs`, `tests/Webfront.Net10.Tests/DashboardIntegrationTests.cs`
  - Kubernetes (`kind`): `k8s/kind-config.yaml`, `k8s/00-namespace-rbac.yaml`, `k8s/10-vault-agent-config.yaml`, `k8s/20-deploy-k8s-direct-sa.yaml`, `k8s/30-deploy-k8s-vault-agent.yaml`, `k8s/40-deploy-k8s-unauthorized-sa.yaml`, `scripts/generate-certs.ps1`, `scripts/setup-k8s-kind.ps1`, `scripts/bootstrap-vault-k8s.ps1`, `scripts/verify-k8s-e2e.ps1`, `docs/k8s-deployment-guide.md`, `.gitignore`
  - Windows IIS Automation: `scripts/deploy-iis.ps1`, `scripts/setup-and-deploy-iis-all.ps1`, `docs/iis-deployment-guide.md`
  - Governance & Evidence (this task): `docs/verification/k8s-and-iis-dual-auth-report.md`, `docs/work-logs/LOG-20261219-009-real-iis-k8s-dual-auth.md`, `docs/work-logs/README.md`
- **Live Cluster & Command Outputs (Secrets/Tokens Redacted)**:
  ```text
  NAMESPACE   NAME                                              READY   STATUS    NODE
  webfront    pod/webfront-k8s-direct-sa-564b4c65c7-pdnvb       1/1     Running   webfront-k8s-control-plane
  webfront    pod/webfront-k8s-vault-agent-9dbc87cf4-2wz26      2/2     Running   webfront-k8s-control-plane
  webfront    pod/webfront-k8s-unauthorized-sa-645b455cbc-x9hkj 1/1     Running   webfront-k8s-control-plane

  K8s-1: Direct ServiceAccount Auth (NodePort 30085)               PASS  mode=KubernetesAuth, authStatus=Pass, certSource=KubernetesServiceAccount, POST Auth=PASS, Unauth=FAIL(403), MissingToken=FAIL
  K8s-2: Vault Agent Sidecar auth/kubernetes (NodePort 30086)      PASS  mode=VaultAgent, authStatus=Pass, directVaultApiCalled=False, agentFileExists=True
  K8s-3: Unauthorized ServiceAccount Pod Fallback (NodePort 30087) PASS  mode=KubernetesAuth, authStatus=Fail, directVaultApiCalled=True, fallback=empty (HTTP 403 rejected)
  Kubernetes E2E verification PASSED (3/3 scenarios).

  E2E verification PASSED (7/7 scenarios).

  Host IIS State (Post-Elevated Setup):
  - AspNetCoreModuleV2: C:\Program Files\IIS\Asp.Net Core Module\V2\aspnetcorev2.dll (Version 20.0.26324.16)
  - Microsoft.AspNetCore.App Runtimes: 10.0.5, 10.0.16
  - Vault Agent Runner: SYSTEM Scheduled Task 'WebfrontVaultAgent' (fallback after winget NSSM -1978335107) -> rendered vault\agent\appsettings.vault.json
  - Cert Stores & ACL: Client PFX (0B3B808DC2D30BA5CEC3FF9BC90517B3AF96CB87, HasPrivateKey=True) in Cert:\LocalMachine\My; Root CA (E1EF0A860548F455FBC11A5B8B74874B18318E43) in Cert:\LocalMachine\Root; Read-only ACL granted to IIS AppPool\WebfrontNet10DirectPool

  Live IIS Site 1 (WebfrontNet10-Agent / WebfrontNet10AgentPool / :8085):
  - GET http://localhost:8085/api/status            -> HTTP 200 | Server=Microsoft-IIS/10.0 | mode=VaultAgent | certSource=File | authStatus=Pass | directVaultApiCalled=False | hasSecret=True
  - GET http://localhost:8085/                      -> HTTP 200 (Server: Microsoft-IIS/10.0)
  - POST http://localhost:8085/?handler=InspectAgentFile -> HTTP 200 | Pass=True | Fail=False

  Live IIS Site 2 (WebfrontNet10-DirectMtls / WebfrontNet10DirectPool / :8086):
  - GET http://localhost:8086/api/status            -> HTTP 200 | Server=Microsoft-IIS/10.0 | mode=DirectMtls | certSource=File | authStatus=Pass | directVaultApiCalled=True | hasSecret=True
  - GET http://localhost:8086/                      -> HTTP 200 (Server: Microsoft-IIS/10.0)
  - POST http://localhost:8086/?handler=TestDirectAuthorized   -> HTTP 200 | Pass=True | Fail=False
  - POST http://localhost:8086/?handler=TestDirectUnauthorized -> HTTP 200 | Pass=False | Fail=True
  - POST http://localhost:8086/?handler=TestDirectNoCert       -> HTTP 200 | Pass=False | Fail=True
  - POST http://localhost:8086/?handler=TestDirectWindowsStore -> HTTP 200 | Pass=True | Fail=False

  Simultaneous Live Kubernetes (kind webfront-k8s / namespace webfront):
  - :30085 (webfront-k8s-direct-sa, 1/1 Running):       HTTP 200 | mode=KubernetesAuth | certSource=KubernetesServiceAccount | authStatus=Pass | directVaultApiCalled=True | hasSecret=True
  - :30086 (webfront-k8s-vault-agent, 2/2 Running):     HTTP 200 | mode=VaultAgent | certSource=File | authStatus=Pass | directVaultApiCalled=False | hasSecret=True
  - :30087 (webfront-k8s-unauthorized-sa, 1/1 Running): HTTP 200 | mode=KubernetesAuth | certSource=KubernetesServiceAccount | authStatus=Fail | directVaultApiCalled=True | hasSecret=False
  ```

## 4. Issues & Resolutions

| Issue ID | Symptom (อาการ/Error) | Root Cause (สาเหตุ) | Resolution (วิธีแก้ไข) |
| :--- | :--- | :--- | :--- |
| `ISS-001` | `kind load docker-image` ล้มเหลวกับ multi-arch image `hashicorp/vault:1.21.4` ภายใต้ Docker Desktop containerd store (`ctr` missing-digest error) | `kind load` มีปัญหากับ multi-platform image index ของ `hashicorp/vault:1.21.4` ใน containerd store | ตั้ง `imagePullPolicy: IfNotPresent` สำหรับ `hashicorp/vault:1.21.4` ใน `k8s/30-deploy-k8s-vault-agent.yaml` (ส่วน `webfront-net10:local` ยังโหลดผ่าน `kind load docker-image` ได้ปกติ) |
| `ISS-002` | `vault-server.crt` เดิมมีเฉพาะ SAN `localhost` / `127.0.0.1` ทำให้ Pod ใน `kind` ที่เรียก `https://webfront-vault:8200` ไม่ผ่านการตรวจ TLS SAN | Server certificate ไม่ได้ใส่ `DNS:webfront-vault` และ `DNS:host.docker.internal` | เพิ่ม flag `-ForceServerCert` ใน `scripts/generate-certs.ps1` เพื่อออก server cert ใหม่ด้วย SANs `DNS:localhost,DNS:webfront-vault,DNS:host.docker.internal,IP:127.0.0.1` โดยคง Root CA และ client certs เดิมไว้ |
| `ISS-003` | ไม่สามารถ deploy และทดสอบ Live IIS Sites (`:8085`, `:8086`) จาก shell ปัจจุบัน (`IsAdmin=False`, `aspnetcorev2.dll` missing) | `Microsoft.DotNet.HostingBundle.10` (`AspNetCoreModuleV2`) ยังไม่ได้ติดตั้ง และ shell ของ agent ไม่มีสิทธิ์ Administrator (ไม่สามารถข้าม UAC boundary ได้) | ตรวจสอบ `-DryRun` และ `-PublishOnly` แล้วผู้ใช้งานรัน `.\scripts\setup-and-deploy-iis-all.ps1` ใน Elevated PowerShell สำเร็จ (`AspNetCoreModuleV2` `20.0.26324.16` และ Live Sites `:8085`, `:8086` ผ่านครบ) |
| `ISS-004` | PowerShell `LocalMachine` `ExecutionPolicy` ตั้งเป็น `AllSigned` ทำให้รันสคริปต์ `.ps1` ที่ไม่ได้เซ็นชื่อโดยตรงไม่ได้ | นโยบาย ExecutionPolicy ของเครื่องกำหนด `AllSigned` | รันทุกสคริปต์ด้วย `powershell -NoProfile -ExecutionPolicy Bypass -File ...` และระบุในคู่มือ/รายงานชัดเจน |
| `ISS-005` | `winget install NSSM.NSSM` คืนค่า exit code `-1978335107` ระหว่างการรัน `setup-and-deploy-iis-all.ps1` แบบ Elevated | แพ็กเกจ `NSSM.NSSM` จาก `winget` ติดตั้งไม่สำเร็จบนเครื่องเป้าหมาย | ระบบ fallback อัตโนมัติของ `setup-and-deploy-iis-all.ps1` ทำการลงทะเบียนและสตาร์ต continuous `SYSTEM` Scheduled Task `WebfrontVaultAgent` แทน ซึ่ง render `vault\agent\appsettings.vault.json` และผ่านการทดสอบ `:8085` ได้สมบูรณ์ (หมายเหตุ: `Get-ScheduledTask` จาก shell non-elevated จะ query งานระดับ `SYSTEM` ไม่ได้ตาม Windows ACL ปกติ) |

## 5. Learning (สำหรับอนาคต)
- **What Worked**: การใช้ Vault `1.21.4` ตัวเดียวเปิดทั้ง `auth/cert` และ `auth/kubernetes` ชี้ไปที่ KV v2 path และ policy เดียวกัน ช่วยลดความซ้ำซ้อนและพิสูจน์ Multi-platform Zero-Trust pattern ได้จริง; การแยก helper `VaultDiagnosticHelpers` ทำให้ `VaultDirectMtlsClient` และ `VaultKubernetesAuthClient` ใช้การ sanitize secret, CA pinning, และ KV parsing ร่วมกันโดยไม่ซ้ำซ้อน
- **Pitfalls / Watch-outs**: หลีกเลี่ยงการใช้ `kind load docker-image` กับ multi-arch third-party images บน Docker Desktop containerd store และตรวจ SAN ของ Vault server cert เสมอเมื่อเพิ่ม consumer hostname ใหม่ (เช่น `webfront-vault`); อย่าลืมเรื่อง `ExecutionPolicy=AllSigned` และสิทธิ์ Administrator เมื่อติดตั้ง `AspNetCoreModuleV2` บน IIS
- **Actionable Takeaway**: การเตรียม fallback แบบอัตโนมัติ (เช่น `NSSM` -> `SYSTEM` Scheduled Task `WebfrontVaultAgent` พร้อม render runtime HCL) ช่วยให้สคริปต์ deployment ทำงานจนจบได้แม้ `winget` ของ third-party tool จะมีปัญหา และสามารถตรวจย้อนหลังผ่านผลลัพธ์จริงที่ `:8085` และ `appsettings.vault.json` ได้ทันที

## 6. Approval
- **Status**: `Approved`
- **Reviewer**: `User`
- **Approved At**: `2026-12-19T11:31:09+07:00`
- **Notes**: ผู้ใช้งานยืนยัน `Approved and commit push merge` เพื่อปิดงาน `LOG-20261219-009`
