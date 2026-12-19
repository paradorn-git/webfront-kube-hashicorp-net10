# Architecture Decision Records (ADRs)

This directory captures the core architectural decisions for the **Webfront (.NET 10 on IIS) Integration with HashiCorp Vault 1.21.4** POC. Each record documents the context, decision, trade-offs, alternatives evaluated, and alignment with [PRD.md](../../PRD.md).

## ADR Index

| ID | Title | Status | Date | Summary |
| :--- | :--- | :--- | :--- | :--- |
| [ADR-001](./ADR-001-vault-auth-cert-over-k8s-api.md) | Vault TLS Certificate Auth (`auth/cert`) for IIS Workloads Instead of Kubernetes API | Accepted | 2026-12-19 | Authenticate IIS workloads using Vault `auth/cert` (`1 Root CA / 1 Service = 1 Client Cert`), never exposing the Kubernetes API (`:6443`), while keeping KV v2 secrets and policies ready for future `auth/kubernetes` workloads. |
| [ADR-002](./ADR-002-operating-modes-local-agent-direct.md) | Hybrid Operating Modes: Local Dev, Vault Agent (`appsettings.vault.json`), Direct mTLS, and Fail-Safe Fallback | Accepted | 2026-12-19 | Support `Local` dev mode without Vault/Docker, Mode 1 (`VaultAgent` rendering `appsettings.vault.json` with `reloadOnChange`), Mode 2 (`DirectMtls` via File `.pfx` or Windows Cert Store), and non-crashing fail-safe fallback to `""`. |
| [ADR-003](./ADR-003-native-httpclient-and-ca-pinning.md) | Native `.NET 10 HttpClient` with `CustomRootTrust` CA Pinning Instead of Third-Party Vault SDKs | Accepted | 2026-12-19 | Use native `.NET 10` `HttpClient` + `SocketsHttpHandler`, `X509ChainTrustMode.CustomRootTrust` CA pinning, and `X509CertificateLoader` instead of third-party SDKs to expose full step-by-step HTTP/TLS diagnostics. |
| [ADR-004](./ADR-004-iis-framework-dependent-deployment.md) | IIS Framework-Dependent Deployment with `AspNetCoreModuleV2` and Least-Privilege NTFS ACLs | Accepted | 2026-12-19 | Publish `.NET 10` as framework-dependent for IIS (`AspNetCoreModuleV2`, `No Managed Code` AppPool) and automate deployment with least-privilege read-only NTFS ACLs on `certs` and `appsettings.vault.json`. |
