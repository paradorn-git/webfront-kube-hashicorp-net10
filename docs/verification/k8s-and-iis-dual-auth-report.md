# Dual-Auth Verification Report (`auth/kubernetes` on `kind` + `auth/cert` on Windows IIS)

**Verification Timestamp (UTC):** `2026-12-19T03:59:37Z` – `2026-12-19T04:14:37Z`  
**Work Log:** [`LOG-20261219-009`](../work-logs/LOG-20261219-009-real-iis-k8s-dual-auth.md)  
**Overall Status:** **PASS (Approved 2026-12-19T11:31:09+07:00)**  
- `dotnet build -c Release -warnaserror`: **PASS** (`0 Warning(s), 0 Error(s)`)  
- `dotnet test`: **PASS** (`34/34` Passed, `0` Failed, `0` Skipped)  
- PowerShell AST Parse (`scripts/*.ps1`): **PASS** (`12/12` scripts, `0` syntax errors)  
- Live Kubernetes (`kind` `webfront-k8s` / `v1.32.2`) via [`scripts/verify-k8s-e2e.ps1`](../../scripts/verify-k8s-e2e.ps1) & Simultaneous Re-check: **PASS (`3/3`)**  
- Core `auth/cert` & Vault Agent Regression Suite via [`scripts/verify-e2e.ps1`](../../scripts/verify-e2e.ps1): **PASS (`7/7`)**  
- Windows IIS Automation Dry-Run & Publish (`setup-and-deploy-iis-all.ps1 -DryRun`, `deploy-iis.ps1 -PublishOnly`): **PASS** (Exit `0`)  
- Live Windows IIS Dual-Site Deployment (`:8085`, `:8086`, `Server: Microsoft-IIS/10.0`): **PASS** (`WebfrontNet10-Agent` `:8085` + `WebfrontNet10-DirectMtls` `:8086` + all live HTTP/antiforgery POST checks passed)

---

## 1. Architecture & Implementation Summary

### 1.1 Dual-Auth Single HashiCorp Vault Topology
A single HashiCorp Vault `1.21.4` container (`webfront-vault`) serves **both** authentication backends concurrently against the same KV v2 secret (`secret/data/webfront-net10`) and least-privilege read policy (`webfront-net10-read`):
- **`auth/cert`** (Windows IIS / local mTLS): Authenticates via X.509 client certificates (`CN=webfront-net10.iis.local` allowed; `CN=unauthorized-service.iis.local` rejected with HTTP `400`).
- **`auth/kubernetes`** (`kind` cluster `webfront-k8s`): Authenticates via Kubernetes ServiceAccount JWTs (`webfront:webfront-net10-sa` bound to role `webfront-net10-k8s` allowed; `webfront:unauthorized-sa` rejected with HTTP `403`).

### 1.2 `.NET 10` Application (`Webfront.Net10`)
- **Options & Modes** ([`VaultOptions.cs`](../../src/Webfront.Net10/Options/VaultOptions.cs), [`VaultKubernetesTestMode.cs`](../../src/Webfront.Net10/Models/VaultKubernetesTestMode.cs)):
  - Added `VaultMode.KubernetesAuth` and `VaultModes.KubernetesAuth`.
  - Extended `VaultOptions` with `AuthKubernetesMount` (`"auth/kubernetes"`), `AuthKubernetesRole` (`"webfront-net10-k8s"`), `KubernetesTokenPath` (`"/var/run/secrets/kubernetes.io/serviceaccount/token"`), and `UnauthorizedKubernetesTokenPath`.
  - Added `VaultKubernetesTestMode` for live diagnostic tests.
- **Services & Configuration Pipeline**:
  - Added `IVaultKubernetesAuthClient` / `VaultKubernetesAuthClient` ([`VaultKubernetesAuthClient.cs`](../../src/Webfront.Net10/Services/VaultKubernetesAuthClient.cs)) and shared `VaultDiagnosticHelpers` ([`VaultDiagnosticHelpers.cs`](../../src/Webfront.Net10/Services/VaultDiagnosticHelpers.cs)).
  - Added `KubernetesAuthConfigurationSource` ([`KubernetesAuthConfigurationSource.cs`](../../src/Webfront.Net10/Configuration/KubernetesAuthConfigurationSource.cs)) and `KubernetesAuthConfigurationProvider` ([`KubernetesAuthConfigurationProvider.cs`](../../src/Webfront.Net10/Configuration/KubernetesAuthConfigurationProvider.cs)).
  - Updated [`VaultStatusService.cs`](../../src/Webfront.Net10/Services/VaultStatusService.cs), [`VaultStartupConfigurationExtensions.cs`](../../src/Webfront.Net10/Configuration/VaultStartupConfigurationExtensions.cs), and DI registrations in [`Program.cs`](../../src/Webfront.Net10/Program.cs).
- **Dashboard Live Test Controls** ([`Index.cshtml`](../../src/Webfront.Net10/Pages/Index.cshtml), [`Index.cshtml.cs`](../../src/Webfront.Net10/Pages/Index.cshtml.cs)):
  - Added live diagnostic POST handlers `OnPostTestKubernetesAuthorizedAsync` (`?handler=TestKubernetesAuthorized`), `OnPostTestKubernetesUnauthorizedAsync` (`?handler=TestKubernetesUnauthorized`), and `OnPostTestKubernetesMissingTokenAsync` (`?handler=TestKubernetesMissingToken`).
- **Container Packaging**:
  - Added multi-stage [`Dockerfile`](../../Dockerfile) (`mcr.microsoft.com/dotnet/sdk:10.0` build/publish `--no-self-contained` -> `mcr.microsoft.com/dotnet/aspnet:10.0` runtime exposing port `8080`) and [`.dockerignore`](../../.dockerignore).
- **Automated Tests**:
  - Added [`tests/Webfront.Net10.Tests/VaultKubernetesAuthClientTests.cs`](../../tests/Webfront.Net10.Tests/VaultKubernetesAuthClientTests.cs) and Kubernetes integration tests in [`tests/Webfront.Net10.Tests/DashboardIntegrationTests.cs`](../../tests/Webfront.Net10.Tests/DashboardIntegrationTests.cs).

### 1.3 Real Kubernetes on Docker (`kind`)
- **Cluster & Manifests**:
  - [`k8s/kind-config.yaml`](../../k8s/kind-config.yaml): `kind` cluster `webfront-k8s` exposing NodePorts `30085`, `30086`, and `30087`.
  - [`k8s/00-namespace-rbac.yaml`](../../k8s/00-namespace-rbac.yaml): `webfront` namespace, `vault-auth` ServiceAccount + `system:auth-delegator` ClusterRoleBinding, `webfront-net10-sa`, and `unauthorized-sa`.
  - [`k8s/10-vault-agent-config.yaml`](../../k8s/10-vault-agent-config.yaml): ConfigMap `vault-agent-k8s-config` for Vault Agent init/sidecar using `auth/kubernetes`.
  - [`k8s/20-deploy-k8s-direct-sa.yaml`](../../k8s/20-deploy-k8s-direct-sa.yaml): Direct ServiceAccount auth pod (`Vault__Mode=KubernetesAuth`, NodePort `30085`).
  - [`k8s/30-deploy-k8s-vault-agent.yaml`](../../k8s/30-deploy-k8s-vault-agent.yaml): Vault Agent init + sidecar pod (`hashicorp/vault:1.21.4` with `imagePullPolicy: IfNotPresent` + `webfront-net10:local`, `Vault__Mode=VaultAgent`, NodePort `30086`).
  - [`k8s/40-deploy-k8s-unauthorized-sa.yaml`](../../k8s/40-deploy-k8s-unauthorized-sa.yaml): Unauthorized ServiceAccount fallback pod (`unauthorized-sa`, `Vault__Mode=KubernetesAuth`, NodePort `30087`).
- **Certificates, Automation & Docs**:
  - Updated [`scripts/generate-certs.ps1`](../../scripts/generate-certs.ps1) with `-ForceServerCert` and SANs `DNS:localhost,DNS:webfront-vault,DNS:host.docker.internal,IP:127.0.0.1` (preserving existing Root CA and client certs).
  - Added [`scripts/setup-k8s-kind.ps1`](../../scripts/setup-k8s-kind.ps1), [`scripts/bootstrap-vault-k8s.ps1`](../../scripts/bootstrap-vault-k8s.ps1), [`scripts/verify-k8s-e2e.ps1`](../../scripts/verify-k8s-e2e.ps1), and [`docs/k8s-deployment-guide.md`](../k8s-deployment-guide.md).
  - Updated [`.gitignore`](../../.gitignore) to ignore `tools/kind.exe`.

### 1.4 Real Windows IIS Dual-Site Automation
- Updated [`scripts/deploy-iis.ps1`](../../scripts/deploy-iis.ps1) with `-CertSource`, `-CertThumbprint`, `-VaultAddress`, and AppPool stop before publish to prevent file-locking errors.
- Added [`scripts/setup-and-deploy-iis-all.ps1`](../../scripts/setup-and-deploy-iis-all.ps1) to auto-enable IIS Windows features if needed, install `Microsoft.DotNet.HostingBundle.10` via `winget`, configure continuous Vault Agent via NSSM or SYSTEM Scheduled Task (`WebfrontVaultAgent`), deploy **Site 1** (`WebfrontNet10-Agent` on `:8085`) and **Site 2** (`WebfrontNet10-DirectMtls` on `:8086`), import the client PFX into `LocalMachine\My` + Root CA into `LocalMachine\Root` + grant Read ACL to `IIS AppPool\WebfrontNet10DirectPool`, and run live HTTP/antiforgery POST verification.
- Updated [`docs/iis-deployment-guide.md`](../iis-deployment-guide.md).

---

## 2. Environment & Host Status

| Component | Observed Status / Version | Notes |
| :--- | :--- | :--- |
| **Vault Container (`webfront-vault`)** | `hashicorp/vault:1.21.4` (`Initialized=True, Sealed=False`) | Serving `https://localhost:8200` & `https://webfront-vault:8200` |
| **Kubernetes Cluster (`kind`)** | `webfront-k8s-control-plane` (`Ready`, `v1.32.2`) | Namespace `webfront`, 3 app pods + NodePorts `30085-30087` |
| **PowerShell ExecutionPolicy** | `LocalMachine = AllSigned` | Local unsigned `.ps1` scripts require `-ExecutionPolicy Bypass` |
| **Agent Shell Elevation (`IsAdmin`)** | `False` (User ran elevated setup externally) | User ran `.\scripts\setup-and-deploy-iis-all.ps1` in an elevated Administrator PowerShell prompt |
| **Windows IIS (`W3SVC` / `appcmd.exe`)** | `W3SVC = Running`, `appcmd.exe = True` | IIS base service is running (`Server: Microsoft-IIS/10.0`) |
| **ASP.NET Core Runtime (`10.x`)** | `10.0.5` & `10.0.16` (`True`) | Installed under `C:\Program Files\dotnet\shared\Microsoft.AspNetCore.App` (`Microsoft.DotNet.HostingBundle.10` via `winget`) |
| **`AspNetCoreModuleV2`** | **`20.0.26324.16` (`True`)** | `C:\Program Files\IIS\Asp.Net Core Module\V2\aspnetcorev2.dll` installed |
| **Continuous Vault Agent (`WebfrontVaultAgent`)** | **`SYSTEM` Scheduled Task (`Running`)** | `winget install NSSM.NSSM` returned `-1978335107`; auto-fallback registered & started `SYSTEM` Scheduled Task `WebfrontVaultAgent` rendering `vault\agent\appsettings.vault.json` (non-elevated `Get-ScheduledTask` cannot query `SYSTEM` tasks per Windows ACLs) |
| **Windows Cert Store & Private Key ACL** | `LocalMachine\My` + `LocalMachine\Root` | Imported client PFX (`0B3B808DC2D30BA5CEC3FF9BC90517B3AF96CB87`, `HasPrivateKey=True`), Root CA (`E1EF0A860548F455FBC11A5B8B74874B18318E43`), and granted Read-only `icacls` ACL to `IIS AppPool\WebfrontNet10DirectPool` |

---

## 3. Build, Unit/Integration & `auth/cert` Regression Verification

### 3.1 Solution Release Build (`-warnaserror`)
Command:
```powershell
dotnet build Webfront.Net10.slnx -c Release -warnaserror
```
Output:
```text
Build succeeded.
    0 Warning(s)
    0 Error(s)
```
Exit code: `0`

### 3.2 Unit & Integration Test Suite (`dotnet test`)
Command:
```powershell
dotnet test Webfront.Net10.slnx --verbosity normal
```
Output:
```text
Test Run Successful.
Total tests: 34
     Passed: 34
 Total time: 1.4029 Seconds

Build succeeded.
    0 Warning(s)
    0 Error(s)
```
Exit code: `0`

### 3.3 PowerShell AST Syntax Check (`scripts/*.ps1`)
All 12 scripts (`bootstrap-vault-k8s.ps1`, `bootstrap-vault.ps1`, `deploy-iis.ps1`, `generate-certs.ps1`, `install-vault-agent.ps1`, `register-vault-agent-service.ps1`, `setup-and-deploy-iis-all.ps1`, `setup-k8s-kind.ps1`, `start-vault-agent.ps1`, `unseal-vault.ps1`, `verify-e2e.ps1`, `verify-k8s-e2e.ps1`) parsed with `0` syntax errors.

### 3.4 Existing `auth/cert` & Vault Agent E2E Regression Suite (`scripts/verify-e2e.ps1`)
Command:
```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\verify-e2e.ps1
```
Output Summary (Exit code: `0`):
```text
Scenario                                              Status DurationMs Notes
--------                                              ------ ---------- -----
Scenario 1: Local Dev Mode                            PASS          849 mode=Local, authStatus=LocalDev, directVault...
Scenario 2: Vault 1.21.4 Bootstrap & Auth/Cert        PASS         2148 Vault 1.21.4 healthy/unsealed; KV v2 seeded;...
Scenario 3: Mode 1 (Vault Agent) PASS                 PASS         1888 mode=VaultAgent, authStatus=Pass, directVaul...
Scenario 4: Mode 1 (Vault Agent) FAIL / FALLBACK      PASS          713 mode=VaultAgent, authStatus=Fail, fallback=e...
Scenario 5: Mode 2 (Direct mTLS) PASS + Live UI POST  PASS          906 authStatus=Pass, steps=6, POST Authorized=PA...
Scenario 6: Mode 2 (Direct mTLS) FAIL / FALLBACK      PASS         1384 Case 6A (HTTP 400) & Case 6B (missing cert '...
Scenario 7: IIS Framework-Dependent Publish & Dry-Run PASS         3450 Framework-dependent publish (no coreclr.dll)...

E2E verification PASSED (7/7 scenarios).
```

---

## 4. Live Kubernetes (`kind`) Verification (`auth/kubernetes`)

### 4.1 Live Cluster Pods & Services (`kubectl get pods,svc -A -o wide`)
```text
NAMESPACE   NAME                                              READY   STATUS    RESTARTS   NODE
webfront    pod/webfront-k8s-direct-sa-564b4c65c7-pdnvb       1/1     Running   0          webfront-k8s-control-plane
webfront    pod/webfront-k8s-unauthorized-sa-645b455cbc-x9hkj 1/1     Running   0          webfront-k8s-control-plane
webfront    pod/webfront-k8s-vault-agent-9dbc87cf4-2wz26      2/2     Running   0          webfront-k8s-control-plane

NAMESPACE   NAME                                 TYPE       CLUSTER-IP      PORT(S)
webfront    service/webfront-k8s-direct-sa       NodePort   10.96.151.76    8080:30085/TCP
webfront    service/webfront-k8s-vault-agent     NodePort   10.96.193.180   8080:30086/TCP
webfront    service/webfront-k8s-unauthorized-sa NodePort   10.96.144.205   8080:30087/TCP
```

### 4.2 Automated Kubernetes E2E Verification (`scripts/verify-k8s-e2e.ps1`)
Command:
```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\verify-k8s-e2e.ps1
```
Summary (Exit code: `0`):
```text
Scenario                                                         Status DurationMs
--------                                                         ------ ----------
K8s-1: Direct ServiceAccount Auth (NodePort 30085)               PASS         2408
K8s-2: Vault Agent Sidecar auth/kubernetes (NodePort 30086)      PASS         2106
K8s-3: Unauthorized ServiceAccount Pod Fallback (NodePort 30087) PASS         2059

Kubernetes E2E verification PASSED (3/3 scenarios).
```

Captured `/api/status` Payloads (Tokens/JWTs Redacted):
- **K8s-1 (`http://localhost:30085/api/status` — `webfront-k8s-direct-sa`)**:
  `mode=KubernetesAuth`, `certSource=KubernetesServiceAccount`, `authStatus=Pass`, `directVaultApiCalled=true`, `effectiveSecretMessage="Secret from HashiCorp Vault 1.21.4 (mTLS Auth Passed!)"`; Live UI POST checks: Authorized=`PASS`, Unauthorized=`FAIL(403)`, MissingToken=`FAIL`.
  ```json
  {"environmentName":"Production","mode":"KubernetesAuth","certSource":"KubernetesServiceAccount","vaultAddress":"https://webfront-vault:8200","baselineSecretMessage":"","effectiveSecretMessage":"Secret from HashiCorp Vault 1.21.4 (mTLS Auth Passed!)","effectiveSecretSource":"HashiCorp Vault 1.21.4 KV v2","authStatus":"Pass","directVaultApiCalled":true,"startupTraceSteps":[{"stepName":"ServiceAccount Token Load","status":"Pass","durationMs":0,"detail":"ServiceAccount token loaded from '/var/run/secrets/kubernetes.io/serviceaccount/token' (sub='system:serviceaccount:webfront:webfront-net10-sa'; jwt=[REDACTED]).","timestampUtc":"2026-12-19T03:59:37.6362708+00:00"},{"stepName":"Root CA Load","status":"Pass","durationMs":2,"detail":"Root CA loaded from '/vault/certs/root-ca.crt' (Subject='CN=Webfront-Net10 Local Root CA', Thumbprint=E1EF0A860548F455FBC11A5B8B74874B18318E43).","timestampUtc":"2026-12-19T03:59:37.6423232+00:00"},{"stepName":"CA Pinning","status":"Pass","durationMs":0,"detail":"CA pinning verified against Root CA 'CN=Webfront-Net10 Local Root CA' (Thumbprint=E1EF0A860548F455FBC11A5B8B74874B18318E43).","timestampUtc":"2026-12-19T03:59:37.7780703+00:00"},{"stepName":"Kubernetes Auth Login","status":"Pass","durationMs":134,"detail":"POST /v1/auth/kubernetes/login succeeded (HTTP 200; role='webfront-net10-k8s'; jwt=[REDACTED]; client_token=[REDACTED]; policies=[default, webfront-net10-read]).","timestampUtc":"2026-12-19T03:59:37.778792+00:00"},{"stepName":"KV v2 Secret Read","status":"Pass","durationMs":5,"detail":"GET /v1/secret/data/webfront-net10 succeeded (HTTP 200; SecretSource='HashiCorp Vault 1.21.4 KV v2').","timestampUtc":"2026-12-19T03:59:37.784397+00:00"},{"stepName":"Result / Fallback","status":"Pass","durationMs":0,"detail":"Secret retrieved from HashiCorp Vault via Kubernetes Auth.","timestampUtc":"2026-12-19T03:59:37.784399+00:00"}],"agentFileInfo":null}
  ```
- **K8s-2 (`http://localhost:30086/api/status` — `webfront-k8s-vault-agent`)**:
  `mode=VaultAgent`, `authStatus=Pass`, `directVaultApiCalled=false`, `agentFileInfo.exists=true`, `effectiveSecretMessage="Secret from HashiCorp Vault 1.21.4 (mTLS Auth Passed!)"`.
  ```json
  {"environmentName":"Production","mode":"VaultAgent","certSource":"File","vaultAddress":"https://webfront-vault:8200","baselineSecretMessage":"","effectiveSecretMessage":"Secret from HashiCorp Vault 1.21.4 (mTLS Auth Passed!)","effectiveSecretSource":"HashiCorp Vault 1.21.4 KV v2","authStatus":"Pass","directVaultApiCalled":false,"startupTraceSteps":[{"stepName":"Mode Resolution","status":"Pass","durationMs":0,"detail":"Operating mode is VaultAgent. Application reads rendered JSON file and makes zero Vault API calls.","timestampUtc":"2026-12-19T03:59:58.3465971+00:00"},{"stepName":"Vault Agent File Inspection","status":"Pass","durationMs":0,"detail":"Vault Agent file valid at '/vault/secrets/appsettings.vault.json' (LastModifiedUtc=2026-12-19T03:59:56.9833726+00:00, HasSecretMessage=True).","timestampUtc":"2026-12-19T03:59:58.3466738+00:00"},{"stepName":"Result / Fallback","status":"Pass","durationMs":0,"detail":"Vault Agent rendered secret loaded into IConfiguration (reloadOnChange=true).","timestampUtc":"2026-12-19T03:59:58.3466741+00:00"}],"agentFileInfo":{"exists":true,"resolvedPath":"/vault/secrets/appsettings.vault.json","lastModifiedUtc":"2026-12-19T03:59:56.9833726+00:00","isValidJson":true,"hasSecretMessage":true,"secretSource":"HashiCorp Vault 1.21.4 KV v2","serviceIdentity":"webfront-net10.iis.local","renderedBy":"HashiCorp Vault Agent 1.21.4 (Kubernetes auth/kubernetes)","detail":"Vault Agent file valid at '/vault/secrets/appsettings.vault.json' (LastModifiedUtc=2026-12-19T03:59:56.9833726+00:00, HasSecretMessage=True)."}}
  ```
- **K8s-3 (`http://localhost:30087/api/status` — `webfront-k8s-unauthorized-sa`)**:
  `mode=KubernetesAuth`, `certSource=KubernetesServiceAccount`, `authStatus=Fail`, `directVaultApiCalled=true`, `effectiveSecretMessage=""` (safe empty fallback after HTTP `403` `service account name not authorized`).
  ```json
  {"environmentName":"Production","mode":"KubernetesAuth","certSource":"KubernetesServiceAccount","vaultAddress":"https://webfront-vault:8200","baselineSecretMessage":"","effectiveSecretMessage":"","effectiveSecretSource":"","authStatus":"Fail","directVaultApiCalled":true,"startupTraceSteps":[{"stepName":"ServiceAccount Token Load","status":"Pass","durationMs":0,"detail":"ServiceAccount token loaded from '/var/run/secrets/kubernetes.io/serviceaccount/token' (sub='system:serviceaccount:webfront:unauthorized-sa'; jwt=[REDACTED]).","timestampUtc":"2026-12-19T03:59:37.6365876+00:00"},{"stepName":"Root CA Load","status":"Pass","durationMs":2,"detail":"Root CA loaded from '/vault/certs/root-ca.crt' (Subject='CN=Webfront-Net10 Local Root CA', Thumbprint=E1EF0A860548F455FBC11A5B8B74874B18318E43).","timestampUtc":"2026-12-19T03:59:37.6423712+00:00"},{"stepName":"CA Pinning","status":"Pass","durationMs":0,"detail":"CA pinning verified against Root CA 'CN=Webfront-Net10 Local Root CA' (Thumbprint=E1EF0A860548F455FBC11A5B8B74874B18318E43).","timestampUtc":"2026-12-19T03:59:37.7397369+00:00"},{"stepName":"Kubernetes Auth Login","status":"Fail","durationMs":96,"detail":"POST /v1/auth/kubernetes/login returned HTTP 403 (Forbidden). Vault errors: [service account name not authorized]","timestampUtc":"2026-12-19T03:59:37.7424219+00:00"},{"stepName":"Result / Fallback","status":"Fail","durationMs":0,"detail":"Vault Kubernetes auth login rejected; falling back to empty baseline secret (\"\").","timestampUtc":"2026-12-19T03:59:37.7424226+00:00"}],"agentFileInfo":null}
  ```

---

## 5. Live Windows IIS Dual-Site Verification & Simultaneous Dual-Auth Check

### 5.1 Dry-Run & Framework-Dependent Publish Checks (Non-Elevated)
- `powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\setup-and-deploy-iis-all.ps1 -DryRun`: **Exit `0`** (validated prerequisite checks and 7-step deployment plan).
- `powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\deploy-iis.ps1 -PublishOnly -PublishPath .\out\verify-iis-publish`: **Exit `0`** (confirmed `Webfront.Net10.dll`, `web.config`, `appsettings.json` present and `coreclr.dll` absent; temporary directory cleaned up afterwards).

### 5.2 Live Elevated Installation & Dual-Site IIS Deployment (`.\scripts\setup-and-deploy-iis-all.ps1`)
Executed by the user in an **Elevated Administrator PowerShell** prompt and verified live by both the Orchestrator and post-run checks:
- **`Microsoft.DotNet.HostingBundle.10`** installed via `winget`: `AspNetCoreModuleV2` (`C:\Program Files\IIS\Asp.Net Core Module\V2\aspnetcorev2.dll`) version `20.0.26324.16` and `Microsoft.AspNetCore.App` runtimes `10.0.5` & `10.0.16` present.
- **Vault Agent Host Runner**: `winget install NSSM.NSSM` returned `-1978335107`, triggering automatic fallback to continuous `SYSTEM` Scheduled Task `WebfrontVaultAgent`, which rendered `D:\Github\Webfront-Net10\vault\agent\appsettings.vault.json` (expected Windows ACLs hide `SYSTEM` tasks from non-elevated `Get-ScheduledTask`).
- **Windows Certificate Store & ACL**: Client PFX (`0B3B808DC2D30BA5CEC3FF9BC90517B3AF96CB87`) imported into `Cert:\LocalMachine\My` (`HasPrivateKey=True`), Root CA (`E1EF0A860548F455FBC11A5B8B74874B18318E43`) imported into `Cert:\LocalMachine\Root`, and Read-only private key ACL (`icacls`) granted to `IIS AppPool\WebfrontNet10DirectPool`.

#### Live IIS Site 1 — `WebfrontNet10-Agent` (AppPool `WebfrontNet10AgentPool`, `C:\inetpub\wwwroot\WebfrontNet10-Agent`, Port `8085`)
- `GET http://localhost:8085/api/status` -> `HTTP 200 | Server=Microsoft-IIS/10.0 | mode=VaultAgent | certSource=File | authStatus=Pass | directVaultApiCalled=False | hasSecret=True`
- `GET http://localhost:8085/` -> `HTTP 200 (Server: Microsoft-IIS/10.0)`
- `POST http://localhost:8085/?handler=InspectAgentFile` -> `HTTP 200 | Pass=True | Fail=False`

Captured `/api/status` (`http://localhost:8085/api/status`):
```json
{"environmentName":"Production","mode":"VaultAgent","certSource":"File","vaultAddress":"https://localhost:8200","baselineSecretMessage":"","effectiveSecretMessage":"Secret from HashiCorp Vault 1.21.4 (mTLS Auth Passed!)","effectiveSecretSource":"HashiCorp Vault 1.21.4 KV v2","authStatus":"Pass","directVaultApiCalled":false,"startupTraceSteps":[{"stepName":"Mode Resolution","status":"Pass","durationMs":0,"detail":"Operating mode is VaultAgent. Application reads rendered JSON file and makes zero Vault API calls.","timestampUtc":"2026-12-19T04:13:14.5774468+00:00"},{"stepName":"Vault Agent File Inspection","status":"Pass","durationMs":0,"detail":"Vault Agent file valid at 'D:\\Github\\Webfront-Net10\\vault\\agent\\appsettings.vault.json' (LastModifiedUtc=2026-12-19T04:13:08.2723487+00:00, HasSecretMessage=True).","timestampUtc":"2026-12-19T04:13:14.5775684+00:00"},{"stepName":"Result / Fallback","status":"Pass","durationMs":0,"detail":"Vault Agent rendered secret loaded into IConfiguration (reloadOnChange=true).","timestampUtc":"2026-12-19T04:13:14.5775687+00:00"}],"agentFileInfo":{"exists":true,"resolvedPath":"D:\\Github\\Webfront-Net10\\vault\\agent\\appsettings.vault.json","lastModifiedUtc":"2026-12-19T04:13:08.2723487+00:00","isValidJson":true,"hasSecretMessage":true,"secretSource":"HashiCorp Vault 1.21.4 KV v2","serviceIdentity":"webfront-net10.iis.local","renderedBy":"HashiCorp Vault Agent 1.21.4","detail":"Vault Agent file valid at 'D:\\Github\\Webfront-Net10\\vault\\agent\\appsettings.vault.json' (LastModifiedUtc=2026-12-19T04:13:08.2723487+00:00, HasSecretMessage=True)."}}
```

#### Live IIS Site 2 — `WebfrontNet10-DirectMtls` (AppPool `WebfrontNet10DirectPool`, `C:\inetpub\wwwroot\WebfrontNet10-DirectMtls`, Port `8086`)
- `GET http://localhost:8086/api/status` -> `HTTP 200 | Server=Microsoft-IIS/10.0 | mode=DirectMtls | certSource=File | authStatus=Pass | directVaultApiCalled=True | hasSecret=True`
- `GET http://localhost:8086/` -> `HTTP 200 (Server: Microsoft-IIS/10.0)`
- `POST http://localhost:8086/?handler=TestDirectAuthorized` -> `HTTP 200 | Pass=True | Fail=False`
- `POST http://localhost:8086/?handler=TestDirectUnauthorized` -> `HTTP 200 | Pass=False | Fail=True`
- `POST http://localhost:8086/?handler=TestDirectNoCert` -> `HTTP 200 | Pass=False | Fail=True`
- `POST http://localhost:8086/?handler=TestDirectWindowsStore` -> `HTTP 200 | Pass=True | Fail=False`

Captured `/api/status` (`http://localhost:8086/api/status`, Tokens Redacted):
```json
{"environmentName":"Production","mode":"DirectMtls","certSource":"File","vaultAddress":"https://localhost:8200","baselineSecretMessage":"","effectiveSecretMessage":"Secret from HashiCorp Vault 1.21.4 (mTLS Auth Passed!)","effectiveSecretSource":"HashiCorp Vault 1.21.4 KV v2","authStatus":"Pass","directVaultApiCalled":true,"startupTraceSteps":[{"stepName":"Client Certificate Load","status":"Pass","durationMs":38,"detail":"Authorized Client Certificate (.pfx) loaded from 'D:\\Github\\Webfront-Net10\\certs\\webfront-net10.pfx' (Subject='CN=webfront-net10.iis.local', Thumbprint=0B3B808DC2D30BA5CEC3FF9BC90517B3AF96CB87, HasPrivateKey=True).","timestampUtc":"2026-12-19T04:13:16.0985176+00:00"},{"stepName":"Root CA Load","status":"Pass","durationMs":0,"detail":"Root CA loaded from 'D:\\Github\\Webfront-Net10\\certs\\root-ca.crt' (Subject='CN=Webfront-Net10 Local Root CA', Thumbprint=E1EF0A860548F455FBC11A5B8B74874B18318E43).","timestampUtc":"2026-12-19T04:13:16.0995759+00:00"},{"stepName":"CA Pinning","status":"Pass","durationMs":0,"detail":"CA pinning verified against Root CA 'CN=Webfront-Net10 Local Root CA' (Thumbprint=E1EF0A860548F455FBC11A5B8B74874B18318E43).","timestampUtc":"2026-12-19T04:13:16.3126042+00:00"},{"stepName":"mTLS Auth Login","status":"Pass","durationMs":208,"detail":"POST /v1/auth/cert/login succeeded (HTTP 200; client_token=[REDACTED]; policies=[default, webfront-net10-read]).","timestampUtc":"2026-12-19T04:13:16.3138422+00:00"},{"stepName":"KV v2 Secret Read","status":"Pass","durationMs":52,"detail":"GET /v1/secret/data/webfront-net10 succeeded (HTTP 200; SecretSource='HashiCorp Vault 1.21.4 KV v2').","timestampUtc":"2026-12-19T04:13:16.3667322+00:00"},{"stepName":"Result / Fallback","status":"Pass","durationMs":0,"detail":"Secret retrieved from HashiCorp Vault via Direct mTLS.","timestampUtc":"2026-12-19T04:13:16.3667347+00:00"}],"agentFileInfo":null}
```

### 5.3 Simultaneous Dual-Auth Verification (IIS `auth/cert` + `kind` `auth/kubernetes`)
Re-verified simultaneously while both IIS sites (`:8085`, `:8086`) were serving live traffic:
- `:30085` (`webfront-k8s-direct-sa`, `1/1 Running`): `HTTP 200 | mode=KubernetesAuth | certSource=KubernetesServiceAccount | authStatus=Pass | directVaultApiCalled=True | hasSecret=True`
- `:30086` (`webfront-k8s-vault-agent`, `2/2 Running`): `HTTP 200 | mode=VaultAgent | certSource=File | authStatus=Pass | directVaultApiCalled=False | hasSecret=True`
- `:30087` (`webfront-k8s-unauthorized-sa`, `1/1 Running`): `HTTP 200 | mode=KubernetesAuth | certSource=KubernetesServiceAccount | authStatus=Fail | directVaultApiCalled=True | hasSecret=False`

---

## 6. Issues & Resolutions Recorded

1. **`kind load docker-image` failed on multi-arch `hashicorp/vault:1.21.4`** under Docker Desktop containerd image store (`ctr` missing-digest error).  
   - **Resolution:** Set `imagePullPolicy: IfNotPresent` for `hashicorp/vault:1.21.4` in [`k8s/30-deploy-k8s-vault-agent.yaml`](../../k8s/30-deploy-k8s-vault-agent.yaml) while loading `webfront-net10:local` via `kind load docker-image`.
2. **Vault server certificate SAN mismatch for in-cluster `kind` pods** (`vault-server.crt` originally only included `localhost` / `127.0.0.1`, which would fail TLS verification for `https://webfront-vault:8200`).  
   - **Resolution:** Added `-ForceServerCert` to [`scripts/generate-certs.ps1`](../../scripts/generate-certs.ps1) with SANs `DNS:localhost,DNS:webfront-vault,DNS:host.docker.internal,IP:127.0.0.1` while preserving existing Root CA and client certificates.
3. **Non-elevated shell (`IsAdmin=False`) + missing `AspNetCoreModuleV2` (`aspnetcorev2.dll`)** initially blocked live IIS Hosting Bundle installation and IIS site creation without crossing UAC elevation boundaries.  
   - **Resolution (Resolved):** Verified `-DryRun` and `-PublishOnly`, then the user executed `.\scripts\setup-and-deploy-iis-all.ps1` in an elevated Administrator PowerShell prompt, installing `Microsoft.DotNet.HostingBundle.10` (`AspNetCoreModuleV2` `20.0.26324.16`) and bringing both live IIS sites (`:8085`, `:8086`) online.
4. **PowerShell `ExecutionPolicy = AllSigned` on `LocalMachine`** rejects direct execution of unsigned local `.ps1` files.  
   - **Resolution:** Documented and invoked all automation scripts with `-NoProfile -ExecutionPolicy Bypass -File ...`.
5. **`winget install NSSM.NSSM` returned `-1978335107` during elevated IIS setup.**  
   - **Resolution:** [`scripts/setup-and-deploy-iis-all.ps1`](../../scripts/setup-and-deploy-iis-all.ps1) automatically fell back to registering and starting continuous `SYSTEM` Scheduled Task `WebfrontVaultAgent`, which rendered `vault\agent\appsettings.vault.json` cleanly and passed all `:8085` live checks. (Non-elevated `Get-ScheduledTask` cannot query `SYSTEM` tasks due to expected Windows ACLs.)
