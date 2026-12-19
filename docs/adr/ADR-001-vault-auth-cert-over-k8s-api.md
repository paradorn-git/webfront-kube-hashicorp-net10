# ADR-001: Vault TLS Certificate Auth (`auth/cert`) for IIS Workloads Instead of Kubernetes API

- **Status:** Accepted
- **Date:** 2026-12-19

## Context

The `Webfront.Net10` application is hosted on Windows IIS outside of a Kubernetes cluster, while secrets are centrally managed by HashiCorp Vault `1.21.4`. When integrating external (non-Kubernetes) workloads with Vault, teams sometimes attempt to reuse `auth/kubernetes` by exposing the Kubernetes API server (`:6443`) and distributing static ServiceAccount tokens to external hosts.

Exposing the Kubernetes control plane (`:6443`) to external IIS servers violates network segmentation and zero-trust principles, widens the control-plane attack surface, and introduces fragile static token lifecycle management outside Pod projection. Furthermore, the POC must clearly verify both authorized authentication and explicit authorization failure using distinct client identities, while remaining compatible with workloads that may later be migrated into Kubernetes Pods.

## Decision

We will authenticate Windows IIS workloads to HashiCorp Vault using **Vault TLS Certificate Authentication (`auth/cert`)** over HTTPS/mTLS following a **1 Root CA / 1 Service = 1 Client Cert** model:

1. **Single Local Root CA Trust Anchor:** One dedicated Root CA issues:
   - The Vault Server certificate (SAN/CN `localhost` for Docker Compose local mTLS).
   - A per-service authorized client certificate (`CN=webfront-net10.iis.local`).
   - An unauthorized client certificate (`CN=unauthorized-service.iis.local`) for negative-path verification.
2. **Dynamic Policy Binding via CA + `allowed_common_names`:** Vault does not hardcode individual leaf certificates in static lists for every secret. Instead, the `auth/cert` role trusts the Root CA, enforces `allowed_common_names` (e.g., `webfront-net10.iis.local`), and maps authenticated entities to a least-privilege read policy scoped solely to the service's KV v2 path.
3. **Zero Kubernetes API Exposure:** IIS hosts communicate exclusively with Vault's HTTPS listener (`:8200`) and never call or require network reachability to Kubernetes API `:6443`.
4. **Shared Secret & Policy Surface for Future Kubernetes Pods:** Secrets live in KV v2 under service-scoped paths with reusable read policies. When a service later runs inside Kubernetes, `auth/kubernetes` can be enabled alongside `auth/cert` on the same Vault instance and bound to the exact same KV v2 paths and policies.

## Consequences

### Positive
- Eliminates exposure of the Kubernetes control plane (`:6443`) to external IIS hosts.
- Enforces strong cryptographic workload identity at the TLS handshake layer (mTLS) rather than bearer tokens stored in configuration files.
- Scales cleanly across multiple IIS services under one Root CA using `allowed_common_names` and per-service policies.
- Enables deterministic pass/fail testing (`webfront-net10.iis.local` vs. `unauthorized-service.iis.local`).
- Preserves full forward compatibility with Kubernetes workloads via shared KV v2 paths and Vault policies.

### Negative / Trade-offs
- Requires PKI lifecycle management (issuing, renewing, and revoking client certificates and protecting private keys on Windows hosts).
- Requires Vault to be configured with TLS listener client certificate verification (`tls_require_and_verify_client_cert` / `tls_client_ca_file`) and `auth/cert` role mappings during bootstrap.

## Alternatives Considered

1. **Vault `auth/kubernetes` from IIS Hosts:** Rejected because it requires exposing Kubernetes API `:6443` to non-cluster IIS servers and managing long-lived ServiceAccount tokens outside Kubernetes.
2. **Vault `auth/approle`:** Considered viable for non-K8s workloads, but rejected for this POC because static `role_id` + `secret_id` distribution introduces secret-zero bootstrap problems and lacks the transport-level mTLS identity verification required by the architecture.
3. **Static Root / Service Tokens in `appsettings.json`:** Rejected due to severe security risk (unbounded or long-lived static secrets on disk and no per-workload cryptographic identity).

## Alignment with PRD

Directly implements the **Architecture & Security Principles** section of [PRD.md](../../PRD.md):
- Keeps Kubernetes API (`:6443`) unexposed to IIS workloads.
- Implements `auth/cert` with **1 Root CA / 1 Service = 1 Client Cert** (`CN=webfront-net10.iis.local` and `CN=unauthorized-service.iis.local`).
- Binds least-privilege KV v2 read policies that remain reusable when `auth/kubernetes` is enabled in the future.
