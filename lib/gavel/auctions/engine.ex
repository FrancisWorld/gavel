defmodule Gavel.Auctions.Engine do
  @moduledoc """
  Pure auction rules. No processes, no database, no clock: every function takes the
  current time as an argument, which is what makes the rules property-testable and
  makes replaying the bid log deterministic.

  ## Proxy bidding

  A bidder submits a *maximum*. The visible price is only as high as needed to stay
  ahead of the runner-up:

    * First bid: price is the starting price.
    * A challenger above the leader's maximum takes the lead at
      `min(challenger_max, leader_max + increment)`.
    * A challenger at or below the leader's maximum is outbid on the spot; the price
      rises to `min(leader_max, challenger_max + increment)`. Equal maximums go to
      whoever bid first.
    * The leader may raise (never lower) their own maximum; the price does not move.
    * If a reserve is set and the leader's maximum reaches it, the price jumps to
      the reserve.

  ## Anti-snipe

  A bid accepted within `snipe_window_seconds` of the end pushes the end time to
  `now + extension_seconds` (never earlier than it already was).
  """

  alias Gavel.Auctions.{Placement, State}
  alias Gavel.Money

  @type reject_reason ::
          :auction_closed
          | :invalid_amount
          | :seller_cannot_bid
          | {:bid_too_low, pos_integer()}

  @type close_result :: %{
          status: :sold | :unsold,
          winner: State.bidder() | nil,
          final_price: pos_integer() | nil
        }

  @doc "The smallest maximum `bidder_id` may currently submit."
  @spec minimum_bid(State.t(), Ecto.UUID.t()) :: pos_integer()
  def minimum_bid(%State{leader: %{id: id}, leader_max: max}, id), do: max + 1
  def minimum_bid(%State{price: nil, starting_price: start}, _bidder_id), do: start
  def minimum_bid(%State{price: price, min_increment: inc}, _bidder_id), do: price + inc

  @doc """
  Applies a bid. `key` is an optional idempotency key: resubmitting a key that was
  already accepted returns `{:duplicate, outcome}` and changes nothing.
  """
  @spec place_bid(State.t(), State.bidder(), term(), String.t() | nil, DateTime.t()) ::
          {:ok, State.t(), Placement.t()}
          | {:duplicate, Placement.outcome()}
          | {:error, reject_reason()}
  def place_bid(%State{status: status}, _bidder, _max, _key, _now) when status != :open,
    do: {:error, :auction_closed}

  def place_bid(%State{} = state, bidder, max, key, now) do
    with :new <- check_duplicate(state, key),
         :ok <- validate_amount(max),
         :ok <- validate_open(state, now),
         :ok <- validate_not_seller(state, bidder),
         :ok <- validate_minimum(state, bidder, max) do
      {new_state, placement} = apply_bid(state, bidder, max, key, now)
      {:ok, new_state, placement}
    end
  end

  @doc "Closes the auction if its end time has passed."
  @spec close(State.t(), DateTime.t()) :: {:closed, State.t(), close_result()} | :not_due
  def close(%State{status: :open} = state, now) do
    if DateTime.compare(now, state.ends_at) == :lt do
      :not_due
    else
      result = outcome(state)
      {:closed, %State{state | status: result.status}, result}
    end
  end

  def close(%State{}, _now), do: :not_due

  @doc "Whether the leader's maximum has reached the reserve (true when no reserve)."
  @spec reserve_met?(State.t()) :: boolean()
  def reserve_met?(%State{reserve_price: nil}), do: true
  def reserve_met?(%State{leader_max: nil}), do: false
  def reserve_met?(%State{reserve_price: reserve, leader_max: max}), do: max >= reserve

  @doc """
  Rebuilds state by replaying stored bids over `initial` state. Each entry is a
  `{bidder, max_amount, idempotency_key, placed_at}` tuple in sequence order.

  Returns an error naming the offending sequence number if the log contains a bid
  the rules would reject, which means the log is corrupt or the rules changed
  incompatibly.
  """
  @spec replay(State.t(), [{State.bidder(), pos_integer(), String.t() | nil, DateTime.t()}]) ::
          {:ok, State.t()} | {:error, {:unreplayable, pos_integer(), term()}}
  def replay(%State{} = initial, entries) do
    Enum.reduce_while(entries, {:ok, initial}, fn {bidder, max, key, placed_at}, {:ok, state} ->
      case place_bid(state, bidder, max, key, placed_at) do
        {:ok, new_state, _placement} -> {:cont, {:ok, new_state}}
        other -> {:halt, {:error, {:unreplayable, state.bid_count + 1, other}}}
      end
    end)
  end

  defp validate_amount(max) when is_integer(max) and max > 0 do
    if max <= Money.max_cents(), do: :ok, else: {:error, :invalid_amount}
  end

  defp validate_amount(_), do: {:error, :invalid_amount}

  defp validate_open(%State{ends_at: ends_at}, now) do
    if DateTime.compare(now, ends_at) == :lt, do: :ok, else: {:error, :auction_closed}
  end

  defp validate_not_seller(%State{seller_id: id}, %{id: id}), do: {:error, :seller_cannot_bid}
  defp validate_not_seller(_state, _bidder), do: :ok

  defp check_duplicate(%State{keys: keys}, key) when is_binary(key) do
    case keys do
      %{^key => outcome} -> {:duplicate, outcome}
      _ -> :new
    end
  end

  defp check_duplicate(_state, _key), do: :new

  defp validate_minimum(state, bidder, max) do
    minimum = minimum_bid(state, bidder.id)
    if max >= minimum, do: :ok, else: {:error, {:bid_too_low, minimum}}
  end

  defp apply_bid(state, bidder, max, key, now) do
    {leader, leader_max, base_price, outcome} = contest(state, bidder, max)
    price = apply_reserve(base_price, state.reserve_price, leader_max)
    {ends_at, extended?} = extend(state, now)
    seq = state.bid_count + 1

    new_state = %State{
      state
      | leader: leader,
        leader_max: leader_max,
        price: price,
        ends_at: ends_at,
        bid_count: seq,
        keys: remember(state.keys, key, outcome)
    }

    placement = %Placement{
      seq: seq,
      bidder: bidder,
      max_amount: max,
      key: key,
      outcome: outcome,
      price_after: price,
      leader_after: leader,
      ends_at_after: ends_at,
      placed_at: now,
      extended: extended?
    }

    {new_state, placement}
  end

  # Decides who leads and at what pre-reserve price after a challenge.
  defp contest(%State{leader: nil, starting_price: start}, bidder, max),
    do: {bidder, max, start, :leading}

  defp contest(%State{leader: %{id: id}} = state, %{id: id}, max),
    do: {state.leader, max, state.price, :raised}

  defp contest(%State{leader_max: leader_max} = state, bidder, max) when max > leader_max,
    do: {bidder, max, min(max, leader_max + state.min_increment), :leading}

  defp contest(%State{leader_max: leader_max} = state, _bidder, max),
    do: {state.leader, leader_max, min(leader_max, max + state.min_increment), :outbid}

  defp apply_reserve(price, reserve, leader_max)
       when is_integer(reserve) and leader_max >= reserve,
       do: max(price, reserve)

  defp apply_reserve(price, _reserve, _leader_max), do: price

  defp extend(%State{snipe_window_seconds: window, extension_seconds: ext} = state, now)
       when window > 0 and ext > 0 do
    remaining = DateTime.diff(state.ends_at, now, :microsecond)
    candidate = DateTime.add(now, ext, :second)

    if remaining <= window * 1_000_000 and DateTime.compare(candidate, state.ends_at) == :gt do
      {candidate, true}
    else
      {state.ends_at, false}
    end
  end

  defp extend(%State{ends_at: ends_at}, _now), do: {ends_at, false}

  defp remember(keys, key, outcome) when is_binary(key), do: Map.put(keys, key, outcome)
  defp remember(keys, _key, _outcome), do: keys

  defp outcome(%State{leader: nil}), do: %{status: :unsold, winner: nil, final_price: nil}

  defp outcome(%State{} = state) do
    if reserve_met?(state) do
      %{status: :sold, winner: state.leader, final_price: state.price}
    else
      %{status: :unsold, winner: nil, final_price: nil}
    end
  end
end
