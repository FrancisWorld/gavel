defmodule Gavel.Auctions.Telemetry do
  @moduledoc """
  Telemetry events emitted by the auction runtime.

    * `[:gavel, :auction, :bid]` - `%{count: 1, price: cents}`, meta `auction_id`,
      `outcome`, `extended`
    * `[:gavel, :auction, :rejected]` - `%{count: 1}`, meta `auction_id`, `reason`
    * `[:gavel, :auction, :closed]` - `%{count: 1, final_price: cents | nil}`, meta
      `auction_id`, `status`
    * `[:gavel, :auction, :rebuilt]` - `%{duration: native_time, bids: n}`, meta
      `auction_id`; emitted whenever a process rebuilds itself from the log
    * `[:gavel, :auction, :unrecoverable]` - `%{count: 1}`, meta `auction_id`, `reason`
    * `[:gavel, :auctions, :running]` - `%{count: n}`; polled periodically
  """

  alias Gavel.Auctions.{Placement, Runtime}

  @spec bid(Ecto.UUID.t(), Placement.t()) :: :ok
  def bid(auction_id, %Placement{} = p) do
    :telemetry.execute(
      [:gavel, :auction, :bid],
      %{count: 1, price: p.price_after},
      %{auction_id: auction_id, outcome: p.outcome, extended: p.extended}
    )
  end

  @spec rejected(Ecto.UUID.t(), term()) :: :ok
  def rejected(auction_id, reason) do
    :telemetry.execute([:gavel, :auction, :rejected], %{count: 1}, %{
      auction_id: auction_id,
      reason: reason_tag(reason)
    })
  end

  @spec closed(Ecto.UUID.t(), map()) :: :ok
  def closed(auction_id, %{status: status, final_price: price}) do
    :telemetry.execute(
      [:gavel, :auction, :closed],
      %{count: 1, final_price: price},
      %{auction_id: auction_id, status: status}
    )
  end

  @spec rebuilt(Ecto.UUID.t(), non_neg_integer(), integer()) :: :ok
  def rebuilt(auction_id, bids, duration) do
    :telemetry.execute(
      [:gavel, :auction, :rebuilt],
      %{duration: duration, bids: bids},
      %{auction_id: auction_id}
    )
  end

  @spec unrecoverable(Ecto.UUID.t(), term()) :: :ok
  def unrecoverable(auction_id, reason) do
    :telemetry.execute([:gavel, :auction, :unrecoverable], %{count: 1}, %{
      auction_id: auction_id,
      reason: reason
    })
  end

  @doc "Periodic measurement: number of live auction processes."
  @spec dispatch_running() :: :ok
  def dispatch_running do
    :telemetry.execute([:gavel, :auctions, :running], %{count: Runtime.running_count()}, %{})
  end

  defp reason_tag({tag, _detail}) when is_atom(tag), do: tag
  defp reason_tag(reason), do: reason
end
