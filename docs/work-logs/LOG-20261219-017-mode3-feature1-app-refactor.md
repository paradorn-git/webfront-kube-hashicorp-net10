---
log_id: LOG-20261219-017
date: 2026-12-19
title: "Mode 3 Feature 1: Refactor .NET 10 App & Tests to Direct mTLS + PKCS#12 .pfx File (PR #14, #15)"
status: Approved
approved_by: "User"
approved_at: "2026-12-19"
---

# LOG-20261219-017: Mode 3 Feature 1 — Refactor .NET 10 App & Tests to Direct mTLS + PKCS#12 `.pfx` File (`PR #14`, `PR #15`)

## Summary
ดำเนินการ **Mode 3 (`mode2-direct-mtls-pfx`) Feature 1 (`feat/mode2-pfx-app-refactor`)** โดยแตก branch จาก `main` (`ad42f91`) และมอบหมายให้ Subagent (`Mode 3 PFX App Refactor Engineer`, `Workspace: "branch"`) ตัดโค้ด Mode 1 (`VaultAgent`), Windows Certificate Store (`LoadFromWindowsStore`, `CertThumbprint`, `CertStoreLocation`, `CertStoreName`, `WindowsStore` enum), และ `KubernetesAuth` ออกจาก `src/Webfront.Net10/` และ `tests/Webfront.Net10.Tests/` คงเฉพาะ **Direct mTLS + PKCS#12 `.pfx` file (`X509CertificateLoader.LoadPkcs12FromFile`)** + `CustomRootTrust` CA pinning + negative test modes (`Authorized`, `Unauthorized`, `NoCert`) + `Local` Dev fail-safe fallback (`""`)

หลัง Merge PR #14 (`743fd3c`) การรัน `dotnet test` อิสระบน repo หลัก `D:\Github\Webfront-Net10` ตรวจพบปัญหา test isolation 1 รายการ (`ISS-001`) จึงส่งกลับให้ Subagent เปิด follow-up PR #15 (`0461d17`) เพื่อแยกการทดสอบออกจาก live Vault และ `certs/` ของ host จริงตาม Zero Self-Edit Policy และตรวจสอบอิสระจนผ่าน `0W/0E`, `36/36 Passed`

## 1. Checklist
- [x] Verify `git status` / `git branch -vv` และแตก branch `mode2-direct-mtls-pfx` จาก `main` (`ad42f91`) พร้อม push ขึ้น `origin`
- [x] Delegate Feature 1 (`feat/mode2-pfx-app-refactor`) ให้ Subagent (`Workspace: "branch"`) ตาม Zero Self-Edit Policy
- [x] ลบไฟล์ที่ไม่ใช้ 9 ไฟล์ (`KubernetesAuth*`, `VaultAgentFile*`, `VaultKubernetes*`)
- [x] คงเฉพาะ Direct mTLS + `X509CertificateLoader.LoadPkcs12FromFile` + `CustomRootTrust` CA pinning + `Authorized`/`Unauthorized`/`NoCert` + `Local` Dev fail-safe fallback (`""`)
- [x] Hardening: `Enum.IsDefined` guard ใน `VaultOptions.TryParseMode`, explicit invalid-mode guard ใน `VaultStatusService.GetSnapshot()`, และ redact `clientToken` + PFX passwords ในทุก error/exception path ของ `VaultDirectMtlsClient`
- [x] Review PR #14 และ PR #15 (0 defects, strict scope isolation เฉพาะ `src/Webfront.Net10/` และ `tests/Webfront.Net10.Tests/`)
- [x] แก้ไข test isolation bug (`ISS-001`) ผ่าน follow-up PR #15 (ไม่แก้โค้ดเอง)
- [x] ทดสอบอิสระหลัง merge ครั้งสุดท้ายบน `D:\Github\Webfront-Net10`: legacy ref scan (`0` hits in `src/`), `dotnet build Webfront.Net10.slnx -warnaserror` (`0W/0E`), `dotnet test Webfront.Net10.slnx --no-build` (`36/36 Passed`)
- [x] เก็บหลักฐาน (Evidence) และบันทึก Issue, Resolution และ Learning เรียบร้อย
- [x] ได้รับการอนุมัติ (Approved) จากผู้ใช้งาน

## 2. Testing
| Test / Check | Command / Method | Result | Notes |
| :--- | :--- | :--- | :--- |
| Legacy Reference Scan | `git grep -n -i -E "VaultAgent\|KubernetesAuth\|LoadFromWindowsStore\|CertThumbprint\|CertStoreLocation\|CertStoreName\|WindowsStore\|AgentRenderedFilePath\|IVaultAgentFileInspector\|IVaultKubernetesAuthClient" origin/feat/mode2-pfx-app-refactor -- src/ tests/` | `PASS` | `0` hits in `src/`; เฉพาะ negative assertions และ rejected `InlineData` ใน `tests/` |
| Build (after PR #14) | `dotnet build Webfront.Net10.slnx -warnaserror` | `PASS` | Exit `0`, `0 Warning(s)`, `0 Error(s)` (5.61s) |
| Tests (after PR #14, main workspace) | `dotnet test Webfront.Net10.slnx --no-build --verbosity minimal` | `FAIL` | Exit `1`, `35/36 Passed`, `1 Failed` (`ISS-001`: live `certs/` + Vault overwrote `AppSettings:VaultSecretMessage`) |
| Build (after PR #15, final) | `dotnet build Webfront.Net10.slnx -warnaserror` | `PASS` | Exit `0`, `0 Warning(s)`, `0 Error(s)` (5.63s) |
| Automated Tests (after PR #15, final) | `dotnet test Webfront.Net10.slnx --no-build --verbosity minimal` | `PASS` | Exit `0`, `Passed: 36, Failed: 0, Skipped: 0` (1 s) |
| PR Merge Verification | `gh pr view 14` & `gh pr view 15` | `PASS` | Both `state: MERGED` (`743fd3c`, `0461d17`) |

## 3. Evidence
- **Pull Requests**:
  - [PR #14](https://github.com/paradorn-git/webfront-kube-hashicorp-net10/pull/14) (`feat/mode2-pfx-app-refactor` → `mode2-direct-mtls-pfx`)
    - Feature commit: `9c1c75d46992fa4e45ab37f660588b33ac4a3378`
    - Merge commit: `743fd3c6e8346efe7276ca804a19ed0fa5425819`
    - Diff stats: `28 files changed, 553 insertions(+), 2272 deletions(-)` (9 deleted, 19 modified)
  - [PR #15](https://github.com/paradorn-git/webfront-kube-hashicorp-net10/pull/15) (`fix/mode2-pfx-dashboard-test-isolation` → `mode2-direct-mtls-pfx`)
    - Fix commit: `0fa5099241dfc8bd52c03d7409ea96ad06b48385`
    - Merge commit: `0461d17eabdd759d0765df87fb5d857ca38ef927`
    - Diff stats: `1 file changed, 3 insertions(+)` (`tests/Webfront.Net10.Tests/DashboardIntegrationTests.cs`)
- **Final Verification Output (on `D:\Github\Webfront-Net10` at `0461d17`)**:
  ```text
  Build succeeded.
      0 Warning(s)
      0 Error(s)

  Time Elapsed 00:00:05.63
  Passed!  - Failed:     0, Passed:    36, Skipped:     0, Total:    36, Duration: 1 s - Webfront.Net10.Tests.dll (net10.0)
  ```
- **Protected Resources**: Live `webfront-vault`, `certs/`, `vault/init/`, `Cert:\LocalMachine\My`, และ live IIS sites (`:8085`, `:8086`) ไม่ถูกแก้ไข/หยุด/reset

## 4. Issues & Resolutions
| Issue ID | Symptom (อาการ/Error) | Root Cause (สาเหตุ) | Resolution (วิธีแก้ไข) |
| :--- | :--- | :--- | :--- |
| `ISS-001` | หลัง merge PR #14 รัน `dotnet test` บน `D:\Github\Webfront-Net10` แล้ว `DashboardIntegrationTests.DirectMtlsMode_WhenStartupSucceeds_ReturnsPassSnapshot` FAIL (`Not found: "Direct mTLS Startup Pass Secret"`) แม้ใน subagent worktree จะผ่าน `36/36` | Test ตั้ง `Vault:Mode=DirectMtls` และ override `StartupVaultDiagnosticStore` แต่ไม่ได้ isolate `Vault:Address`, `Vault:ClientPfxPath`, `Vault:CaCertPath` ใน worktree แยกไม่มี `certs/` (gitignored) จึง fail fast แต่บน repo หลักมีไฟล์จริงใน `certs/` และ live `webfront-vault` ทำงานอยู่ ทำให้ `DirectMtlsConfigurationProvider` เรียก Vault สำเร็จแล้วเขียนทับ `AppSettings:VaultSecretMessage` | ส่งกลับให้ Subagent เปิด PR #15 (`0461d17`) เพิ่ม `Vault:Address="https://127.0.0.1:59999"`, `Vault:ClientPfxPath=missing.pfx`, `Vault:CaCertPath=missing-ca.crt` ใน test ดังกล่าว จากนั้น re-run บน repo หลักผ่าน `36/36` |
| `ISS-002` | Initial push ของ subagent ถูก GitHub Push Protection block จาก dummy token pattern (`hvs.CAESI...` + suffix) ใน `VaultDirectMtlsClientTests.cs` | Prefix ของ dummy token ตรงกับ pattern ของ HashiCorp Vault token secret scanner | Subagent เปลี่ยนชื่อ dummy test token เป็น `mock-vault-client-token-kv-err-999` และ `mock-vault-client-token-kv-ex-777` แล้ว re-verify และ push ผ่าน |

## 5. Learning (สำหรับอนาคต)
- **What Worked**: การรัน verification อิสระบน repo หลัก (`D:\Github\Webfront-Net10`) หลัง merge PR ช่วยจับปัญหา test isolation ที่ไม่ปรากฏใน isolated git worktree ได้ทันที
- **Pitfalls / Watch-outs**: (1) `WebApplicationFactory` tests ที่ใช้ `Vault:Mode=DirectMtls` ต้อง override `Vault:Address`, `Vault:ClientPfxPath`, และ `Vault:CaCertPath` เสมอเพื่อไม่ให้โดนไฟล์ `certs/` (gitignored) และ live Vault บน host จริง; (2) อย่าใช้ prefix `hvs.CAESI...` สำหรับ mock token ใน unit tests เพื่อหลีกเลี่ยง GitHub Push Protection
- **Actionable Takeaway**: ใช้ `VaultDirectMtlsClient.Pkcs12FileCertSource` เป็น single source of truth, คง `Enum.IsDefined` guard กับ enum จาก config string, และ sanitize ทั้ง `clientToken` และ PFX passwords ในทุก error/exception path

## 6. Review
- **Reviewer**: Coordinator (Zero Self-Edit Policy)
- **Result**: `Approved (Merged)` — PR #14 & PR #15 verified with 0 defects, 0 warnings, 36/36 tests passing on `D:\Github\Webfront-Net10`.

## 7. Approval
- **Status**: `Approved`
- **Reviewer**: `User`
- **Approved At**: `2026-12-19`
- **Notes**: Approved by user. Proceeding to Feature 2 (`feat/mode2-pfx-scripts-docs-e2e`, `LOG-20261219-018`).
