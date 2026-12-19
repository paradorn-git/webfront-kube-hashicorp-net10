# Kubernetes (`kind`) Deployment & Dual-Auth Guide (`Webfront.Net10`)

This guide documents how to run **Webfront.Net10** on a local **Kubernetes-in-Docker (`kind`)** cluster (`webfront-k8s`) integrated with the existing **HashiCorp Vault 1.21.4** container (`webfront-vault`), using **`auth/kubernetes`** alongside the existing Windows/IIS **`auth/cert`** mTLS configuration.

---

## 1. Architecture Overview

Both Windows IIS hosts and Kubernetes Pods authenticate to the same HashiCorp Vault server (`webfront-vault`) and read the shared least-privilege KV v2 secret `secret/data/webfront-net10` via the `webfront-net10-read` policy:

- **Windows IIS (`auth/cert`)**: Uses client mTLS certificate (`webfront-net10.pfx` / Windows Certificate Store) over `https://localhost:8200`.
- **Kubernetes Pods (`auth/kubernetes`)**: Uses Kubernetes ServiceAccount JWTs verified by Vault via Kubernetes `TokenReview` over the shared `kind` Docker network (`https://webfront-vault:8200`).

### Pod Deployment Topologies (`namespace: webfront`)

| # | Deployment | ServiceAccount | NodePort | Vault Mode | Purpose |
|---|---|---|---|---|---|
| **1** | `webfront-k8s-direct-sa` | `webfront-net10-sa` | `30085` | `KubernetesAuth` | App reads mounted SA JWT directly and calls `POST /v1/auth/kubernetes/login` + `GET /v1/secret/data/webfront-net10` over TLS with pinned `root-ca.crt`. Also mounts `unauthorized-sa-token` for negative testing. |
| **2** | `webfront-k8s-vault-agent` | `webfront-net10-sa` | `30086` | `VaultAgent` | Init container (`vault-agent-init`) + sidecar (`vault-agent-sidecar`) authenticate via `auth/kubernetes` and render `/vault/secrets/appsettings.vault.json` into a shared `emptyDir` (`fsGroup: 1654`); .NET app reads the file with zero direct Vault API calls. |
| **3** | `webfront-k8s-unauthorized-sa` | `unauthorized-sa` | `30087` | `KubernetesAuth` | Negative test: Pod runs with `unauthorized-sa` which is not bound to Vault role `webfront-net10-k8s`; Vault rejects login (`HTTP 400/403`), app degrades gracefully (`AuthStatus=Fail`). |

### TLS SAN & Network Topology

- `certs/vault-server.crt` includes SANs:
  `DNS:localhost, DNS:webfront-vault, DNS:host.docker.internal, IP:127.0.0.1`
- `webfront-vault` is attached to both the default Docker Compose network (port `8200` on `localhost` for IIS/host tools) and the `kind` Docker network (DNS name `webfront-vault:8200` for Pods).
- `kind` node maps container ports `30085`, `30086`, and `30087` directly to `localhost:30085`, `localhost:30086`, and `localhost:30087` (defined in `k8s/kind-config.yaml`).

---

## 2. Prerequisites

- **Docker Desktop** (Linux containers running)
- **`kubectl`** (v1.30+ compatible)
- **`openssl`** on `PATH`
- Existing initialized Vault state (`.\scripts\bootstrap-vault.ps1` already run at least once so `vault/init/init-keys.json` and `auth/cert` exist)

---

## 3. Step 1 — Set Up `kind` Cluster, TLS SANs & Base K8s RBAC

Run:

```powershell
.\scripts\setup-k8s-kind.ps1
```

What this idempotent script does:
1. Downloads `kind` `v0.27.0` (`kind-windows-amd64`) to `tools/kind.exe` (git-ignored) if not already present.
2. Creates the single-node `kind` cluster `webfront-k8s` using `k8s/kind-config.yaml` (mapping NodePorts `30085-30087`) and sets `kubectl` context to `kind-webfront-k8s`.
3. Inspects `certs/vault-server.crt` SANs; if `DNS:webfront-vault` is missing, runs `.\scripts\generate-certs.ps1 -ForceServerCert` (preserving `root-ca.crt` and client certs).
4. Recreates/starts `webfront-vault` via `docker compose up -d` if the server cert changed, then runs `.\scripts\unseal-vault.ps1`.
5. Connects `webfront-vault` to the `kind` Docker network.
6. Applies `k8s/00-namespace-rbac.yaml` (creating Namespace `webfront`, ServiceAccounts `vault-auth`, `webfront-net10-sa`, `unauthorized-sa`, `ClusterRoleBinding/vault-auth-tokenreview` to `system:auth-delegator`, and token Secrets `vault-auth-token` and `unauthorized-sa-token`) and creates/updates ConfigMap `vault-root-ca` from `certs/root-ca.crt`.

---

## 4. Step 2 — Configure Vault `auth/kubernetes` & Verify Dual-Auth

Run:

```powershell
.\scripts\bootstrap-vault-k8s.ps1
```

What this idempotent script does:
1. Ensures `webfront-vault` is unsealed and reads `root_token` from `vault/init/init-keys.json` strictly in memory.
2. Waits for Secret `vault-auth-token` (`webfront` namespace) to populate `data.token` and `data['ca.crt']` and decodes them in memory.
3. Inspects `/etc/kubernetes/pki/apiserver.crt` SANs on `webfront-k8s-control-plane` and verifies TCP reachability on port `6443` from `webfront-vault` to select a valid `kubernetes_host` (`https://webfront-k8s-control-plane:6443` or `https://<control-plane-ip>:6443`).
4. Enables `auth/kubernetes` alongside the existing `auth/cert` mount.
5. Writes `auth/kubernetes/config` (`kubernetes_host`, `kubernetes_ca_cert`, `token_reviewer_jwt`) over TLS without echoing any secrets or tokens.
6. Creates role `auth/kubernetes/role/webfront-net10-k8s`:
   - `bound_service_account_names`: `["webfront-net10-sa"]`
   - `bound_service_account_namespaces`: `["webfront"]`
   - `token_policies`: `["webfront-net10-read"]`
   - `ttl`: `"1h"`
7. Runs live dual-auth verification:
   - Mints short-lived token for `webfront-net10-sa` -> `POST /v1/auth/kubernetes/login` (`200`) -> `GET /v1/secret/data/webfront-net10` (`200`).
   - Mints short-lived token for `unauthorized-sa` -> `POST /v1/auth/kubernetes/login` (`400/403` rejected).
   - Re-verifies `auth/cert` with `webfront-net10.pfx` (`200`) and `unauthorized-service.pfx` (`400/403`).

---

## 5. Step 3 — Deploy Application Workloads

### Build & Load the Local App Image

```powershell
docker build -t webfront-net10:local .
.\tools\kind.exe load docker-image webfront-net10:local --name webfront-k8s
```

### Deployment 1 — Direct Kubernetes SA Auth (`k8s/20-deploy-k8s-direct-sa.yaml`)

```powershell
kubectl --context kind-webfront-k8s apply -f k8s/20-deploy-k8s-direct-sa.yaml
kubectl --context kind-webfront-k8s -n webfront rollout status deployment/webfront-k8s-direct-sa
```

- Exposes `http://localhost:30085` (NodePort `30085`).
- Runs as `webfront-net10-sa`, uses `Vault__Mode=KubernetesAuth`, `Vault__Address=https://webfront-vault:8200`, `Vault__CaCertPath=/vault/certs/root-ca.crt`, and mounts `unauthorized-sa-token` at `/vault/unauth-sa/token` for interactive negative testing.

### Deployment 2 — Vault Agent Init + Sidecar (`k8s/30-deploy-k8s-vault-agent.yaml`)

```powershell
kubectl --context kind-webfront-k8s apply -f k8s/10-vault-agent-config.yaml
kubectl --context kind-webfront-k8s apply -f k8s/30-deploy-k8s-vault-agent.yaml
kubectl --context kind-webfront-k8s -n webfront rollout status deployment/webfront-k8s-vault-agent
```

- Exposes `http://localhost:30086` (NodePort `30086`).
- `vault-agent-init` authenticates once via `auth/kubernetes` (`exit_after_auth = true`) and renders `/vault/secrets/appsettings.vault.json` before `webfront-net10` starts.
- `vault-agent-sidecar` continues renewing tokens and re-rendering on changes (`exit_after_auth = false`).
- `securityContext.fsGroup: 1654` on the Pod plus `perms = "0644"` ensures `.NET` user (`UID 1654`) can read `/vault/secrets/appsettings.vault.json` while Vault Agent containers run as `UID 100`.

### Deployment 3 — Unauthorized SA Negative Test (`k8s/40-deploy-k8s-unauthorized-sa.yaml`)

```powershell
kubectl --context kind-webfront-k8s apply -f k8s/40-deploy-k8s-unauthorized-sa.yaml
kubectl --context kind-webfront-k8s -n webfront rollout status deployment/webfront-k8s-unauthorized-sa
```

- Exposes `http://localhost:30087` (NodePort `30087`).
- Runs as `unauthorized-sa`; Vault denies login (`HTTP 400/403`), and `/api/status` reports `AuthStatus=Fail` without crashing the Pod.

---

## 6. Verification Commands

### Cluster & Namespace Health

```powershell
kubectl --context kind-webfront-k8s get nodes
kubectl --context kind-webfront-k8s -n webfront get sa,secret,cm,pods,svc
```

### Endpoint Checks (After Stage 2 Deployment)

```powershell
Invoke-RestMethod http://localhost:30085/api/status | ConvertTo-Json -Depth 5
Invoke-RestMethod http://localhost:30086/api/status | ConvertTo-Json -Depth 5
Invoke-RestMethod http://localhost:30087/api/status | ConvertTo-Json -Depth 5
```

### Troubleshooting

- **Pod fails TLS verification to `webfront-vault`**:
  Check `openssl x509 -in certs/vault-server.crt -noout -ext subjectAltName` includes `DNS:webfront-vault`, check `webfront-vault` is connected to Docker network `kind` (`docker network inspect kind`), and verify `vault-root-ca` ConfigMap in `webfront` matches `certs/root-ca.crt`.
- **`auth/kubernetes/login` returns `permission denied` (`403`) or `500` TokenReview error**:
  Re-run `.\scripts\bootstrap-vault-k8s.ps1` to refresh `kubernetes_host`, `kubernetes_ca_cert`, and `token_reviewer_jwt`, and verify `ClusterRoleBinding/vault-auth-tokenreview` binds `system:auth-delegator` to `webfront/vault-auth`.
- **`vault-agent-init` exits with permission error on `/vault/secrets`**:
  Ensure `k8s/30-deploy-k8s-vault-agent.yaml` sets `securityContext.fsGroup: 1654` on the Pod and uses `command: ["vault", "agent", "-config=..."]` so `docker-entrypoint.sh` does not attempt `chown` on read-only ConfigMap mounts.
