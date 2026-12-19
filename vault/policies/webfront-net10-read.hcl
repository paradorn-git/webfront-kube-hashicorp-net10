# Least-privilege read policy for Webfront (.NET 10 on IIS) — Mode 1 Vault Agent (auth/cert)
path "secret/data/webfront-net10" {
  capabilities = ["read"]
}
