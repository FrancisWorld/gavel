import Config

# Runtime configuration, evaluated on every boot (including releases).

if System.get_env("PHX_SERVER") do
  config :gavel, GavelWeb.Endpoint, server: true
end

config :gavel, GavelWeb.Endpoint, http: [port: String.to_integer(System.get_env("PORT", "4000"))]

if config_env() == :dev do
  config :gavel, GavelWeb.Endpoint,
    live_reload: [
      web_console_logger: true,
      patterns: [
        ~r"priv/static/(?!uploads/).*\.(js|css|png|jpeg|jpg|gif|svg)$"E,
        ~r"lib/gavel_web/router\.ex$"E,
        ~r"lib/gavel_web/(controllers|live|components)/.*\.(ex|heex)$"E
      ]
    ]
end

if config_env() == :prod do
  database_url =
    System.get_env("DATABASE_URL") ||
      raise "environment variable DATABASE_URL is missing, e.g. ecto://USER:PASS@HOST/DATABASE"

  secret_key_base =
    System.get_env("SECRET_KEY_BASE") ||
      raise "environment variable SECRET_KEY_BASE is missing; generate one with `mix phx.gen.secret`"

  host = System.get_env("PHX_HOST", "localhost")
  url_port = String.to_integer(System.get_env("PHX_URL_PORT", "443"))
  scheme = System.get_env("PHX_URL_SCHEME", "https")

  config :gavel, Gavel.Repo,
    url: database_url,
    pool_size: String.to_integer(System.get_env("POOL_SIZE", "10")),
    socket_options: if(System.get_env("ECTO_IPV6") in ~w(true 1), do: [:inet6], else: [])

  config :gavel, :dns_cluster_query, System.get_env("DNS_CLUSTER_QUERY")

  config :gavel, GavelWeb.Endpoint,
    url: [host: host, port: url_port, scheme: scheme],
    http: [ip: {0, 0, 0, 0, 0, 0, 0, 0}],
    secret_key_base: secret_key_base
end
