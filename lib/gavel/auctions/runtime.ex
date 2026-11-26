defmodule Gavel.Auctions.Runtime do
  @moduledoc """
  Process plumbing for auctions: a `Registry` mapping auction id to pid and a
  `DynamicSupervisor` that owns the processes. Processes start lazily (or from
  `Gavel.Auctions.Recovery` at boot) and are found by id, so no caller ever holds
  a pid.
  """

  alias Gavel.Auctions.Server

  @registry Gavel.Auctions.Registry
  @supervisor Gavel.Auctions.DynamicSupervisor

  def registry, do: @registry
  def supervisor, do: @supervisor

  @spec via(Ecto.UUID.t()) :: {:via, Registry, {atom(), Ecto.UUID.t()}}
  def via(auction_id), do: {:via, Registry, {@registry, auction_id}}

  @spec whereis(Ecto.UUID.t()) :: pid() | nil
  def whereis(auction_id) do
    case Registry.lookup(@registry, auction_id) do
      [{pid, _}] -> pid
      [] -> nil
    end
  end

  @doc "Number of live auction processes."
  @spec running_count() :: non_neg_integer()
  def running_count, do: DynamicSupervisor.count_children(@supervisor).active

  @doc "Returns the process for `auction_id`, starting it if it is not running."
  @spec ensure_started(Ecto.UUID.t()) :: {:ok, pid()} | {:error, term()}
  def ensure_started(auction_id) do
    case whereis(auction_id) do
      nil -> start(auction_id)
      pid -> {:ok, pid}
    end
  end

  defp start(auction_id) do
    case DynamicSupervisor.start_child(@supervisor, {Server, auction_id}) do
      {:ok, pid} -> {:ok, pid}
      {:error, {:already_started, pid}} -> {:ok, pid}
      {:error, reason} -> {:error, reason}
    end
  end
end
