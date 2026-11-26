defmodule Gavel.Auctions.Placement do
  @moduledoc "The result of applying one accepted bid to an auction."

  @enforce_keys [:seq, :bidder, :max_amount, :outcome, :price_after, :leader_after, :placed_at]
  defstruct [
    :seq,
    :bidder,
    :max_amount,
    :key,
    :outcome,
    :price_after,
    :leader_after,
    :ends_at_after,
    :placed_at,
    extended: false
  ]

  @type outcome :: :leading | :raised | :outbid
  @type t :: %__MODULE__{
          seq: pos_integer(),
          bidder: Gavel.Auctions.State.bidder(),
          max_amount: pos_integer(),
          key: String.t() | nil,
          outcome: outcome(),
          price_after: pos_integer(),
          leader_after: Gavel.Auctions.State.bidder(),
          ends_at_after: DateTime.t(),
          placed_at: DateTime.t(),
          extended: boolean()
        }
end
