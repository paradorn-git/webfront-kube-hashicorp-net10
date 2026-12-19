exit_after_auth = __EXIT_AFTER_AUTH__

vault {
  address     = "https://localhost:8200"
  ca_cert     = "__CA_CERT__"
  client_cert = "__CLIENT_CERT__"
  client_key  = "__CLIENT_KEY__"
}

auto_auth {
  method "cert" {
    mount_path = "auth/cert"
    config = {
      name = "webfront-net10"
    }
  }

  sink "file" {
    config = {
      path = "__TOKEN_SINK__"
    }
  }
}

template_config {
  exit_on_retry_failure = __EXIT_ON_RETRY_FAILURE__
}

template {
  source               = "__TEMPLATE_SOURCE__"
  destination          = "__TEMPLATE_DEST__"
  error_on_missing_key = true
}
