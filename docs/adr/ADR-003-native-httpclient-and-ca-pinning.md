# ADR-003: Native `.NET 10 HttpClient` with `CustomRootTrust` CA Pinning Instead of Third-Party Vault SDKs

- **Status:** Accepted
- **Date:** 2026-12-19

## Context

In Mode 2 (`DirectMtls`), the `.NET 10` application communicates directly with HashiCorp Vault `1.21.4` over HTTPS/mTLS to call `POST /v1/auth/cert/login` and `GET /v1/secret/data/...`. We needed to choose between integrating a community third-party Vault SDK (such as VaultSharp) or building a focused, native `.NET 10` client on top of `HttpClient` and `SocketsHttpHandler`.

Key requirements from the POC include:
- Validating Vault's self-signed local Root CA explicitly without blindly trusting arbitrary certificates or polluting the Windows machine root store during local/automated runs.
- Using modern `.NET 10` X.509 loading APIs rather than legacy constructors marked obsolete in .NET 9/10.
- Capturing granular, step-by-step HTTP and TLS diagnostic traces (certificate loading, CA chain validation outcome, `auth/cert` login status/token metadata, KV v2 read status, and exact failure reasons) to display on the Razor Pages dashboard.

## Decision

We will implement Mode 2 Vault communication using **native `.NET 10 HttpClient` (`SocketsHttpHandler`)** with **explicit CA pinning via `X509ChainTrustMode.CustomRootTrust`** and **modern `X509CertificateLoader` APIs**, without any third-party Vault SDK:

1. **Native `HttpClient` + `SocketsHttpHandler`:**
   - Directly invokes Vault REST endpoints (`POST /v1/auth/cert/login`, `GET /v1/secret/data/<path>`) using `System.Net.Http.Json` and `System.Text.Json`.
   - Avoids external NuGet abstractions that obscure TLS socket setup, client certificate presentation, or HTTP status/error bodies.
2. **CA Pinning via `X509ChainTrustMode.CustomRootTrust`:**
   - `SslClientAuthenticationOptions` / `RemoteCertificateValidationCallback` builds a custom `X509Chain` configured with `ChainPolicy.TrustMode = X509ChainTrustMode.CustomRootTrust`, adds the pinned Root CA certificate to `ChainPolicy.CustomTrustStore`, and sets `RevocationMode = X509RevocationMode.NoCheck` (appropriate for the local POC Root CA without CRL/OCSP endpoints).
   - Ensures the client accepts only Vault server certificates signed by the expected Root CA (plus valid chain/hostname checks) rather than disabling validation (`DangerousAcceptAnyServerCertificateValidator`).
3. **Modern `.NET 10` `X509CertificateLoader` APIs:**
   - Loads `.pfx` PKCS#12 client certificates and `.crt`/`.pem` Root CA certificates using `X509CertificateLoader.LoadPkcs12FromFile` and `X509CertificateLoader.LoadCertificateFromFile` (avoiding obsolete `new X509Certificate2(...)` constructors that trigger `SYSLIB0057` warnings in .NET 9/10).
   - Supports loading from Windows Certificate Store (`LocalMachine\My`) by thumbprint when `WindowsStore` is configured.
4. **Full Diagnostic Traceability:**
   - Records structured trace steps (mode selection, cert source resolution, CA pinning verification, `/v1/auth/cert/login`, `/v1/secret/data/...`, fallback outcome) for UI inspection and troubleshooting.

## Consequences

### Positive
- Zero third-party Vault SDK dependencies, eliminating supply-chain surface and version-lag risk against Vault `1.21.4`.
- Full control over TLS handshake diagnostics, client certificate selection, and CA pinning behavior.
- Clean `.NET 10` build with zero `SYSLIB0057` obsolete constructor warnings.
- Deterministic, step-by-step HTTP/TLS traces surfaced directly in the Webfront dashboard for both Pass and Fail scenarios.

### Negative / Trade-offs
- Vault API request/response DTOs and retry/error handling must be maintained directly in our codebase (though only two endpoints are needed for this POC).
- `CustomRootTrust` chain validation logic must be carefully tested so hostname and signature mismatches fail cleanly and produce accurate diagnostic messages.

## Alternatives Considered

1. **Third-Party Vault SDK (e.g., VaultSharp):** Rejected because SDK abstractions hide `SocketsHttpHandler`/TLS validation hooks, complicate step-by-step diagnostic trace collection, and add unnecessary dependency weight for two simple REST calls.
2. **Disabling Server Certificate Validation (`return true` in callback):** Rejected outright because skipping TLS trust verification breaks mTLS security guarantees and defeats CA pinning verification.
3. **Requiring Global `LocalMachine\Root` Installation Only:** Rejected as the sole mechanism because explicit `CustomRootTrust` pinning is self-contained, deterministic, and prevents trusting unrelated CAs.

## Alignment with PRD

Directly implements the **Stack** and **Mode 2 — Direct mTLS** requirements in [PRD.md](../../PRD.md):
- Uses Native `.NET 10 HttpClient` without a third-party Vault SDK.
- Preserves full mTLS / CA pinning control and exposes step-by-step HTTP/TLS diagnostic traces in the Hybrid Razor Pages UI.
