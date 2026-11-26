defmodule Gavel.Application do
  @moduledoc false

  use Application

  @impl true
  def start(_type, _args) do
    children = [
      Gavel.Repo,
      {DNSCluster, query: Application.get_env(:gavel, :dns_cluster_query) || :ignore},
      {Phoenix.PubSub, name: Gavel.PubSub},
      GavelWeb.Presence,
      {Gavel.Auctions.Supervisor, recover: Application.get_env(:gavel, :recover_on_boot, true)},
      GavelWeb.Telemetry,
      GavelWeb.Endpoint
    ]

    opts = [strategy: :one_for_one, name: Gavel.Supervisor]
    Supervisor.start_link(children, opts)
  end

  # Tell Phoenix to update the endpoint configuration
  # whenever the application is updated.
  @impl true
  def config_change(changed, _new, removed) do
    GavelWeb.Endpoint.config_change(changed, removed)
    :ok
  end
end
