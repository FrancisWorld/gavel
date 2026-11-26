import Config

# Digested static assets (written by `mix assets.deploy`).
config :gavel, GavelWeb.Endpoint, cache_static_manifest: "priv/static/cache_manifest.json"

# Redirect to HTTPS behind a TLS-terminating proxy; localhost is exempt so the
# container healthcheck and a local compose demo work over plain HTTP.
config :gavel, GavelWeb.Endpoint,
  force_ssl: [
    rewrite_on: [:x_forwarded_proto],
    exclude: [hosts: ["localhost", "127.0.0.1"]]
  ]

config :logger, level: :info
