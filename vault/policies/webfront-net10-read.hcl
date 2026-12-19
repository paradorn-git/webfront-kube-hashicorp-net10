# Least-privilege read policy for Webfront (.NET 10 on IIS) — Mode 3 (Direct mTLS + PKCS#12 .pfx)
# Bound to auth/cert role 'webfront-net10' (CN=webfront-net10.iis.local)
path "secret/data/webfront-net10" {
  capabilities = ["read"]
}
