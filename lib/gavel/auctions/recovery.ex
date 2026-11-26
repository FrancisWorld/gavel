defmodule Gavel.Auctions.Recovery do
  @moduledoc """
  Restarts a process for every open auction after a boot or a deploy, so closing
  timers resume without anyone having to visit the auction first.
  """

  use Task, restart: :temporary

  require Logger

  alias Gavel.Auctions.{Runtime, Store}

  def start_link(_arg), do: Task.start_link(__MODULE__, :run, [])

  @doc "Starts a process for each open auction and returns how many were started."
  @spec run() :: non_neg_integer()
  def run do
    ids = Store.open_auction_ids()
    started = Enum.count(ids, &match?({:ok, _}, Runtime.ensure_started(&1)))
    Logger.info("recovered #{started}/#{length(ids)} open auctions")
    started
  end
end
