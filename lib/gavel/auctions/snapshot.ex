defmodule Gavel.Auctions.Snapshot do
  @moduledoc """
  The public view of an auction: everything a client may see, nothing it may not.

  Notably absent are the leader's maximum bid and the reserve price itself; only
  whether the reserve is met is exposed.
  """

  alias Gavel.Auctions.{Auction, State}

  @enforce_keys [:auction_id, :status, :ends_at]
  defstruct [
    :auction_id,
    :seller_id,
    :status,
    :ends_at,
    :price,
    :leader,
    :min_next_bid,
    :starting_price,
    :min_increment,
    reserve: :none,
    bid_count: 0
  ]

  @type reserve :: :none | :met | :not_met
  @type t :: %__MODULE__{
          auction_id: Ecto.UUID.t(),
          seller_id: Ecto.UUID.t(),
          status: :open | :sold | :unsold,
          ends_at: DateTime.t(),
          price: pos_integer() | nil,
          leader: State.bidder() | nil,
          min_next_bid: pos_integer() | nil,
          starting_price: pos_integer(),
          min_increment: pos_integer(),
          reserve: reserve(),
          bid_count: non_neg_integer()
        }

  @doc "Projects live server state."
  @spec from_state(State.t()) :: t()
  def from_state(%State{} = s) do
    %__MODULE__{
      auction_id: s.auction_id,
      seller_id: s.seller_id,
      status: s.status,
      ends_at: s.ends_at,
      price: s.price,
      leader: s.leader,
      min_next_bid: min_next_bid(s),
      starting_price: s.starting_price,
      min_increment: s.min_increment,
      reserve: reserve(s.reserve_price, s.leader_max),
      bid_count: s.bid_count
    }
  end

  @doc """
  Projects a stored listing (used for closed auctions and for listings, which do
  not need a running process). The reserve is judged by the final outcome.
  """
  @spec from_auction(Auction.t()) :: t()
  def from_auction(%Auction{} = a) do
    leader = leader(a)

    %__MODULE__{
      auction_id: a.id,
      seller_id: a.seller_id,
      status: a.status,
      ends_at: a.ends_at,
      price: a.current_price,
      leader: leader,
      min_next_bid: stored_min_next_bid(a),
      starting_price: a.starting_price,
      min_increment: a.min_increment,
      reserve: stored_reserve(a),
      bid_count: a.bid_count
    }
  end

  @doc "The smallest amount `bidder_id` may submit, or `nil` once closed."
  @spec min_bid_for(t(), Ecto.UUID.t() | nil, non_neg_integer() | nil) :: pos_integer() | nil
  def min_bid_for(%__MODULE__{status: status}, _bidder_id, _own_max) when status != :open, do: nil

  def min_bid_for(%__MODULE__{leader: %{id: id}}, id, own_max) when is_integer(own_max),
    do: own_max + 1

  def min_bid_for(%__MODULE__{min_next_bid: min}, _bidder_id, _own_max), do: min

  defp min_next_bid(%State{status: :open, price: nil, starting_price: start}), do: start
  defp min_next_bid(%State{status: :open, price: price, min_increment: inc}), do: price + inc
  defp min_next_bid(_), do: nil

  defp stored_min_next_bid(%Auction{status: :open, current_price: nil, starting_price: s}), do: s
  defp stored_min_next_bid(%Auction{status: :open, current_price: p, min_increment: i}), do: p + i
  defp stored_min_next_bid(_), do: nil

  defp leader(%Auction{leader: %{id: id, name: name}}), do: %{id: id, name: name}
  defp leader(_), do: nil

  defp reserve(nil, _leader_max), do: :none
  defp reserve(reserve, max) when is_integer(max) and max >= reserve, do: :met
  defp reserve(_, _), do: :not_met

  defp stored_reserve(%Auction{reserve_price: nil}), do: :none
  defp stored_reserve(%Auction{status: :sold}), do: :met

  defp stored_reserve(%Auction{reserve_price: r, current_price: p}) when is_integer(p) and p >= r,
    do: :met

  defp stored_reserve(_), do: :not_met
end
