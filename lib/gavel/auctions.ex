defmodule Gavel.Auctions do
  @moduledoc """
  Public API of the auction domain.

  Everything the web layer needs goes through here: creating auctions, reading
  snapshots, listing, placing bids and reading history. Callers never see pids,
  registry keys or the engine.
  """

  import Ecto.Query

  alias Gavel.Accounts.Bidder
  alias Gavel.Auctions.{Auction, Bid, Engine, Entry, Events, Runtime, Snapshot}
  alias Gavel.Repo

  require Logger

  @call_timeout 5_000
  @attempts 3

  @type bid_error ::
          :not_found
          | :auction_closed
          | :invalid_amount
          | :seller_cannot_bid
          | :unknown_bidder
          | :invalid_key
          | :unavailable
          | {:bid_too_low, pos_integer()}

  @type bid_result :: %{
          outcome: :leading | :raised | :outbid,
          snapshot: Snapshot.t(),
          duplicate: boolean()
        }

  @doc """
  Creates an auction owned by `seller` and starts its process.

  Money fields are integer cents; `duration_seconds` sets the end time.
  """
  @spec create_auction(Bidder.t(), map()) :: {:ok, Auction.t()} | {:error, Ecto.Changeset.t()}
  def create_auction(%Bidder{id: seller_id}, attrs) do
    changeset = Auction.create_changeset(%Auction{}, seller_id, attrs)

    with {:ok, auction} <- Repo.insert(changeset) do
      {:ok, _pid} = Runtime.ensure_started(auction.id)
      Events.created(Snapshot.from_auction(auction))
      {:ok, auction}
    end
  end

  @doc "Validation-only changeset, used by forms."
  @spec change_auction(map()) :: Ecto.Changeset.t()
  def change_auction(attrs) do
    Auction.create_changeset(%Auction{}, nil, attrs)
  end

  @doc "Fetches an auction listing with seller, leader and winner loaded."
  @spec get_auction(term()) :: Auction.t() | nil
  def get_auction(id) do
    with {:ok, uuid} <- Ecto.UUID.cast(id),
         %Auction{} = auction <- Repo.get(Auction, uuid) do
      Repo.preload(auction, [:seller, :leader, :winner])
    else
      _ -> nil
    end
  end

  @doc """
  Lists auctions, soonest-ending first for open ones and most recently closed
  first for closed ones.
  """
  @spec list_auctions(:open | :closed, pos_integer()) :: [Auction.t()]
  def list_auctions(scope, limit \\ 50)

  def list_auctions(:open, limit) do
    from(a in Auction, where: a.status == :open, order_by: [asc: a.ends_at], limit: ^limit)
    |> preload_people()
  end

  def list_auctions(:closed, limit) do
    from(a in Auction, where: a.status != :open, order_by: [desc: a.closed_at], limit: ^limit)
    |> preload_people()
  end

  defp preload_people(query) do
    query |> Repo.all() |> Repo.preload([:seller, :leader, :winner])
  end

  @doc """
  The current public view of an auction. Open auctions are answered by their live
  process; closed ones from the stored listing.
  """
  @spec snapshot(Ecto.UUID.t()) :: {:ok, Snapshot.t()} | {:error, :not_found}
  def snapshot(auction_id) do
    case get_auction(auction_id) do
      nil -> {:error, :not_found}
      %Auction{status: :open} = auction -> live_snapshot(auction)
      %Auction{} = auction -> {:ok, Snapshot.from_auction(auction)}
    end
  end

  defp live_snapshot(%Auction{id: id} = auction) do
    case call(id, :snapshot) do
      {:ok, %Snapshot{} = snapshot} -> {:ok, snapshot}
      {:error, _} -> {:ok, Snapshot.from_auction(auction)}
    end
  end

  @doc """
  Places a proxy bid of up to `max_amount` cents. `key` makes the call idempotent:
  retrying with the same key after a timeout or reconnect never bids twice.
  """
  @spec place_bid(Ecto.UUID.t(), Bidder.t(), term(), String.t() | nil) ::
          {:ok, bid_result()} | {:error, bid_error()}
  def place_bid(auction_id, %Bidder{id: id, name: name}, max_amount, key \\ nil) do
    bidder = %{id: id, name: name}

    if Engine.valid_key?(key) do
      case call(auction_id, {:place_bid, bidder, max_amount, key}) do
        {:ok, {:ok, result}} -> {:ok, result}
        {:ok, {:error, reason}} -> {:error, reason}
        {:error, :closed_or_missing} -> closed_or_missing(auction_id)
        {:error, :unavailable} -> {:error, :unavailable}
      end
    else
      {:error, :invalid_key}
    end
  end

  @doc "Most recent bids, newest first. Maximums are never included."
  @spec list_bids(Ecto.UUID.t(), pos_integer()) :: [Entry.t()]
  def list_bids(auction_id, limit \\ 50) do
    from(b in Bid,
      where: b.auction_id == ^auction_id,
      order_by: [desc: b.seq],
      limit: ^limit,
      preload: :bidder
    )
    |> Repo.all()
    |> Enum.map(&Entry.from_bid/1)
  end

  @doc "The highest maximum `bidder_id` has submitted on this auction, if any."
  @spec highest_max(Ecto.UUID.t(), Ecto.UUID.t()) :: pos_integer() | nil
  def highest_max(auction_id, bidder_id) do
    Repo.one(
      from b in Bid,
        where: b.auction_id == ^auction_id and b.bidder_id == ^bidder_id,
        select: max(b.max_amount)
    )
  end

  @doc "Whether the auction's process is currently running (for diagnostics)."
  @spec running?(Ecto.UUID.t()) :: boolean()
  def running?(auction_id), do: Runtime.whereis(auction_id) != nil

  # Calls the auction process, starting it if needed. A process that is gone because
  # the auction closed (or never existed) answers `:closed_or_missing`; a process
  # that keeps dying mid-call answers `:unavailable`.
  defp call(auction_id, message, attempt \\ 1)

  defp call(_auction_id, _message, attempt) when attempt > @attempts, do: {:error, :unavailable}

  defp call(auction_id, message, attempt) do
    with {:ok, uuid} <- Ecto.UUID.cast(auction_id),
         {:ok, pid} <- Runtime.ensure_started(uuid) do
      {:ok, GenServer.call(pid, message, @call_timeout)}
    else
      _ -> {:error, :closed_or_missing}
    end
  catch
    :exit, {reason, _} when reason in [:noproc, :normal, :shutdown] ->
      retry_or_stop(auction_id, message, attempt)

    :exit, {{:shutdown, _}, _} ->
      retry_or_stop(auction_id, message, attempt)

    :exit, reason ->
      Logger.warning("auction #{auction_id} call failed: #{inspect(reason)}")
      {:error, :unavailable}
  end

  # The process vanished under us. If the auction is still open it was a crash or
  # restart, so try again; otherwise it closed.
  defp retry_or_stop(auction_id, message, attempt) do
    case Repo.get(Auction, auction_id) do
      %Auction{status: :open} -> call(auction_id, message, attempt + 1)
      _ -> {:error, :closed_or_missing}
    end
  end

  defp closed_or_missing(auction_id) do
    with {:ok, uuid} <- Ecto.UUID.cast(auction_id),
         %Auction{} <- Repo.get(Auction, uuid) do
      {:error, :auction_closed}
    else
      _ -> {:error, :not_found}
    end
  end
end
