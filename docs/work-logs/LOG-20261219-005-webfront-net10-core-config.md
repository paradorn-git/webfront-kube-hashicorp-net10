---
log_id: LOG-20261219-005
date: 2026-12-19
title: "Webfront .NET 10 Core Configuration, Native mTLS Client & Unit Tests"
status: Approved
approved_by: "User"
approved_at: "2026-12-19T10:43:19+07:00"
---

# LOG-20261219-005: Webfront .NET 10 Core Configuration, Native mTLS Client & Unit Tests

## Summary
สร้าง Solution `.NET 10` (`Webfront.Net10.slnx`) พร้อมโปรเจกต์ `src/Webfront.Net10` และ `tests/Webfront.Net10.Tests` รองรับทั้ง 3 โหมด (`Local`, `VaultAgent` แบบ `reloadOnChange: true`, และ `DirectMtls` ผ่าน Native `.NET 10 HttpClient` + `X509ChainTrustMode.CustomRootTrust` CA pinning + `X509CertificateLoader`) โดยไม่ใช้ Third-Party Vault SDK พร้อมกลไก Fail-Safe Fallback กลับเป็นค่าว่าง `""` และชุด Unit Tests 19 เคส ผ่าน PR #4

## 1. Checklist
- [x] มอบหมายงาน Task 4 ให้ subagent (`feature-engineer`) ทำงานบน branch `feat/webfront-net10-core-config`
- [x] สร้าง `Webfront.Net10.slnx`, `src/Webfront.Net10/Webfront.Net10.csproj`, `appsettings.json` (`VaultSecretMessage = ""`), `appsettings.Development.json` (`Vault:Mode = Local`)
- [x] พัฒนา `ClientCertificateLoader` (`File` `.pfx` และ `WindowsStore` thumbprint ด้วย `X509CertificateLoader`)
- [x] พัฒนา `VaultDirectMtlsClient` (Native `SocketsHttpHandler` + `CustomRootTrust` CA pinning + Step-by-step trace + Token/Password redaction)
- [x] พัฒนา Startup `IConfiguration` pipeline (`Local`, `VaultAgent`, `DirectMtls`) และ `VaultStatusService` + `/api/status`
- [x] พัฒนา Unit Tests (`ClientCertificateLoaderTests`, `VaultDirectMtlsClientTests`, `VaultConfigurationPipelineTests`) ครบทั้ง 19 เคส
- [x] Orchestrator Review ผ่าน (`0 Warning(s), 0 Error(s)`, `19/19 Passed`) และ Squash Merge PR #4 เข้า `main` แล้วลบ branch `feat/webfront-net10-core-config`
- [x] ได้รับการอนุมัติ (Approved) จากผู้ใช้งานสำหรับปิดงาน

## 2. Testing
| Test / Check | Command / Method | Result | Notes |
| :--- | :--- | :--- | :--- |
| Solution Build (Warnings as Errors) | `dotnet build Webfront.Net10.slnx -warnaserror` | `PASS` | `0 Warning(s), 0 Error(s)` (ไม่มี `SYSLIB0057`) |
| Unit & Pipeline Tests | `dotnet test Webfront.Net10.slnx --no-build --verbosity normal` | `PASS` | `19/19 Passed` (`ClientCertificateLoaderTests`, `VaultDirectMtlsClientTests`, `VaultConfigurationPipelineTests`) |
| Dependency Audit | Inspect `src/Webfront.Net10/Webfront.Net10.csproj` | `PASS` | ไม่มี Third-Party Vault SDK |

## 3. Evidence
- **PR URL**: https://github.com/paradorn-git/webfront-kube-hashicorp-net10/pull/4
- **Review Comment**: https://github.com/paradorn-git/webfront-kube-hashicorp-net10/pull/4#issuecomment-7859919055
- **Merge Commit (`main`)**: `c44266f` (`feat(webfront): implement .NET 10 core config, mTLS client, and unit tests (#4)`)
- **Branch Cleanup**: `origin/feat/webfront-net10-core-config` และ local `feat/webfront-net10-core-config` ถูกลบแล้ว
- **Files Created**:
  - `Webfront.Net10.slnx`
  - `src/Webfront.Net10/` (27 files: `Program.cs`, `appsettings*.json`, `Options/*`, `Models/*`, `Services/*`, `Configuration/*`, `Pages/Index*`, `Properties/launchSettings.json`)
  - `tests/Webfront.Net10.Tests/` (4 files: `.csproj`, `ClientCertificateLoaderTests.cs`, `VaultDirectMtlsClientTests.cs`, `VaultConfigurationPipelineTests.cs`)
- **Key Output**:
  ```text
  Build succeeded.
      0 Warning(s)
      0 Error(s)
  Test Run Successful.
  Total tests: 19
       Passed: 19
  ```

## 4. Issues & Resolutions
| Issue ID | Symptom (อาการ/Error) | Root Cause (สาเหตุ) | Resolution (วิธีแก้ไข) |
| :--- | :--- | :--- | :--- |
| `ISS-008` | `AddJsonFile(Action<JsonConfigurationSource>)` ในโหมด `VaultAgent` ไม่โหลดไฟล์เมื่อกำหนด `source.Path` เป็น rooted path ใน lambda | `AddJsonFile(Action<...>)` ไม่ได้เรียก `source.ResolveFileProvider()` อัตโนมัติเหมือน overload ที่รับ `string path` | เรียก `source.ResolveFileProvider()` และตั้ง `source.OnLoadException = ctx => ctx.Ignore = true` ใน `VaultStartupConfigurationExtensions.cs` |
| `ISS-009` | ข้อความ inner TLS `AuthenticationException` ถูกซ่อนเหลือแค่ข้อความชั้นนอก | `FormatExceptionDetail` เดิมไม่ได้ระบุชื่อ type ของแต่ละ exception ใน chain | ปรับให้ format เป็น `$"{current.GetType().Name}: {current.Message}"` ต่อเนื่องทั้ง chain |

## 5. Learning (สำหรับอนาคต)
- **What Worked**: การแยก `IClientCertificateLoader` และ `Func<..., HttpMessageHandler>? handlerFactory` ใน `VaultDirectMtlsClient` ช่วยให้ทดสอบ both unit (mocked HTTP) และ live mTLS (`SocketsHttpHandler`) ได้สะอาดโดยไม่ลดความปลอดภัย
- **Pitfalls / Watch-outs**: เมื่อใช้ `AddJsonFile(source => { ... })` ใน .NET Configuration ต้องเรียก `source.ResolveFileProvider()` เสมอ และมี warning `WebRootPath was not found: .../wwwroot` ซึ่งจะถูกปิดใน Task 5 เมื่อเพิ่ม `wwwroot/css/site.css`
- **Actionable Takeaway**: ใน Task 5 ให้เพิ่ม `[JsonConverter(typeof(JsonStringEnumConverter))]` บน `VaultAuthStatus` เพื่อให้ `/api/status` แสดงสถานะเป็น string (`"LocalDev"`, `"Pass"`, `"Fail"`) อ่านง่ายทั้ง UI และ E2E script

## 6. Approval
- **Status**: `Approved`
- **Reviewer**: User (Orchestrator PR Review: Approved & Merged PR #4)
- **Approved At**: `2026-12-19T10:43:19+07:00`
- **Notes**: รอผู้ใช้งานยืนยัน Approve เพื่อปิดงานภาพรวมหลังจบทุก Task
