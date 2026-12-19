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
  # Keep VerifyClientCertIfGiven so /v1/sys/health and /v1/sys/init respond without
  # presenting a client cert, while auth/cert enforces Root CA + allowed_common_names
  # for Vault Agent PEM mTLS login.
  tls_require_and_verify_client_cert = false
}
