# Least-privilege read policy for Webfront (.NET 10 on IIS — Mode 2 Direct mTLS)
# Grants read-only access to the service KV v2 secret path via auth/cert.
path "secret/data/webfront-net10" {
  capabilities = ["read"]
}
