# Least-privilege read policy for Webfront (.NET 10 on IIS)
# Shared KV v2 path reusable by both auth/cert (IIS) and future auth/kubernetes (Pods)
path "secret/data/webfront-net10" {
  capabilities = ["read"]
}
