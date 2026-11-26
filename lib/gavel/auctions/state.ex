defmodule Gavel.Auctions.State do
  @moduledoc """
  In-memory state of one auction, owned by its `Gavel.Auctions.Server`.

  Holds secrets (`leader_max`) and so is never sent to clients; see
  `Gavel.Auctions.Snapshot` for the public projection.
  """

  alias Gavel.Auctions.Auction

  @enforce_keys [:auction_id, :seller_id, :starting_price, :min_increment, :ends_at]
  defstruct [
    :auction_id,
    :seller_id,
    :starting_price,
    :reserve_price,
    :min_increment,
    :ends_at,
    :leader,
    :leader_max,
    :price,
    snipe_window_seconds: 0,
    extension_seconds: 0,
    status: :open,
    bid_count: 0,
    keys: %{}
  ]

  @type bidder :: %{id: Ecto.UUID.t(), name: String.t()}
  @type t :: %__MODULE__{
          auction_id: Ecto.UUID.t(),
          seller_id: Ecto.UUID.t(),
          starting_price: pos_integer(),
          reserve_price: pos_integer() | nil,
          min_increment: pos_integer(),
          ends_at: DateTime.t(),
          leader: bidder() | nil,
          leader_max: pos_integer() | nil,
          price: pos_integer() | nil,
          snipe_window_seconds: non_neg_integer(),
          extension_seconds: non_neg_integer(),
          status: :open | :sold | :unsold,
          bid_count: non_neg_integer(),
          keys: %{optional({Ecto.UUID.t(), String.t()}) => atom()}
        }

  @doc """
  The state of an auction before any bid: the terms from the listing and its
  *original* end time. Replaying the bid log on top of this yields the live state.
  """
  @spec initial(Auction.t()) :: t()
  def initial(%Auction{} = auction) do
    %__MODULE__{
      auction_id: auction.id,
      seller_id: auction.seller_id,
      starting_price: auction.starting_price,
      reserve_price: auction.reserve_price,
      min_increment: auction.min_increment,
      ends_at: auction.original_ends_at,
      snipe_window_seconds: auction.snipe_window_seconds,
      extension_seconds: auction.extension_seconds
    }
  end
end
