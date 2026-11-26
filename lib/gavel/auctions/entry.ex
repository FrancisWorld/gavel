defmodule Gavel.Auctions.Entry do
  @moduledoc """
  A public line of an auction's bid history. Deliberately omits the submitted
  maximum: proxy bids stay private until they are outbid.
  """

  alias Gavel.Auctions.{Bid, Placement}

  @enforce_keys [:seq, :bidder, :outcome, :price_after, :placed_at]
  defstruct [:seq, :bidder, :outcome, :price_after, :placed_at, extended: false]

  @type t :: %__MODULE__{
          seq: pos_integer(),
          bidder: %{id: Ecto.UUID.t(), name: String.t()},
          outcome: Placement.outcome(),
          price_after: pos_integer(),
          placed_at: DateTime.t(),
          extended: boolean()
        }

  @spec from_placement(Placement.t()) :: t()
  def from_placement(%Placement{} = p) do
    %__MODULE__{
      seq: p.seq,
      bidder: p.bidder,
      outcome: p.outcome,
      price_after: p.price_after,
      placed_at: p.placed_at,
      extended: p.extended
    }
  end

  @doc "Builds an entry from a stored bid whose `:bidder` association is loaded."
  @spec from_bid(Bid.t()) :: t()
  def from_bid(%Bid{bidder: bidder} = b) do
    %__MODULE__{
      seq: b.seq,
      bidder: %{id: bidder.id, name: bidder.name},
      outcome: b.outcome,
      price_after: b.price_after,
      placed_at: b.placed_at,
      extended: b.extended
    }
  end
end
