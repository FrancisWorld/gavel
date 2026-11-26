defmodule GavelWeb.HealthController do
  use GavelWeb, :controller

  alias Ecto.Adapters.SQL
  alias Gavel.Auctions.Runtime

  @doc "Liveness plus a database round trip; used by the container healthcheck."
  def show(conn, _params) do
    case SQL.query(Gavel.Repo, "SELECT 1", []) do
      {:ok, _} ->
        json(conn, %{status: "ok", running_auctions: Runtime.running_count()})

      {:error, _} ->
        conn |> put_status(:service_unavailable) |> json(%{status: "database_unavailable"})
    end
  end
end
