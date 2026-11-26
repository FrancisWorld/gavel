defmodule Gavel.Auctions.Store do
  @moduledoc """
  Persistence for auctions: appending to the bid log, closing, and rebuilding
  in-memory state from the log.
  """

  import Ecto.Query

  alias Gavel.Auctions.{Auction, Bid, Engine, Placement, State}
  alias Gavel.Repo

  @type append_error :: :unknown_bidder | :log_conflict

  @doc """
  Rebuilds the live state of an auction by replaying its bid log. Closed auctions
  come back with their final status so callers can tell they need no process.
  """
  @spec load(Ecto.UUID.t()) ::
          {:ok, State.t()} | {:error, :not_found | {:unreplayable, pos_integer(), term()}}
  def load(auction_id) do
    case Repo.get(Auction, auction_id) do
      nil ->
        {:error, :not_found}

      %Auction{status: status} = auction ->
        with {:ok, %State{} = state} <-
               Engine.replay(State.initial(auction), log_entries(auction.id)) do
          {:ok, %State{state | status: status}}
        end
    end
  end

  @doc "Ids of auctions that still need a running process."
  @spec open_auction_ids() :: [Ecto.UUID.t()]
  def open_auction_ids do
    Repo.all(from a in Auction, where: a.status == :open, select: a.id)
  end

  @doc """
  Appends `placement` to the log and updates the auction projection, atomically.
  """
  @spec append(Ecto.UUID.t(), Placement.t()) :: :ok | {:error, append_error()}
  def append(auction_id, %Placement{} = p) do
    attrs = %{
      auction_id: auction_id,
      bidder_id: p.bidder.id,
      leader_after_id: p.leader_after.id,
      seq: p.seq,
      max_amount: p.max_amount,
      idempotency_key: p.key,
      outcome: p.outcome,
      price_after: p.price_after,
      ends_at_after: p.ends_at_after,
      extended: p.extended,
      placed_at: p.placed_at
    }

    result =
      Repo.transaction(fn ->
        case %Bid{} |> Bid.changeset(attrs) |> Repo.insert() do
          {:ok, _bid} -> :ok
          {:error, changeset} -> Repo.rollback(classify(changeset))
        end

        {1, _} =
          Repo.update_all(
            from(a in Auction, where: a.id == ^auction_id),
            set: [
              current_price: p.price_after,
              leader_id: p.leader_after.id,
              ends_at: p.ends_at_after,
              bid_count: p.seq,
              updated_at: p.placed_at
            ]
          )

        :ok
      end)

    case result do
      {:ok, :ok} -> :ok
      {:error, reason} -> {:error, reason}
    end
  end

  @doc "Marks the auction as sold or unsold."
  @spec close(Ecto.UUID.t(), Engine.close_result(), DateTime.t()) :: :ok
  def close(auction_id, %{status: status, winner: winner, final_price: price}, now) do
    {1, _} =
      Repo.update_all(
        from(a in Auction, where: a.id == ^auction_id and a.status == :open),
        set: [
          status: status,
          winner_id: winner && winner.id,
          final_price: price,
          closed_at: now,
          updated_at: now
        ]
      )

    :ok
  end

  defp log_entries(auction_id) do
    from(b in Bid,
      join: bidder in assoc(b, :bidder),
      where: b.auction_id == ^auction_id,
      order_by: b.seq,
      select:
        {b.seq, %{id: bidder.id, name: bidder.name}, b.max_amount, b.idempotency_key, b.placed_at}
    )
    |> Repo.all()
  end

  defp classify(%Ecto.Changeset{errors: errors}) do
    if Keyword.has_key?(errors, :bidder_id) or Keyword.has_key?(errors, :leader_after_id) do
      :unknown_bidder
    else
      :log_conflict
    end
  end
end
