ui            = true
disable_mlock = true

storage "file" {
  path = "/vault/data"
}

listener "tcp" {
  address                            = "0.0.0.0:8200"
  tls_cert_file                      = "/vault/certs/vault-server.crt"
  tls_key_file                       = "/vault/certs/vault-server.key"
  tls_client_ca_file                 = "/vault/certs/root-ca.crt"
  # Keep VerifyClientCertIfGiven so /v1/sys/health, /v1/sys/init, and Mode 2
  # no-cert / unauthorized-cert tests receive clean HTTP 400/403 responses
  # while auth/cert enforces Root CA + allowed_common_names.
  tls_require_and_verify_client_cert = false
}
