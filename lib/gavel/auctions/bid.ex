defmodule Gavel.Auctions.Bid do
  @moduledoc """
  One row of the append-only bid log.

  A row records what a bidder *submitted* (`max_amount`) plus what applying it
  produced (`outcome`, `price_after`, `leader_after_id`, `ends_at_after`). The
  submission fields alone are enough to rebuild an auction by replaying the log;
  the result fields exist for audit and cheap history reads. A database trigger
  rejects any UPDATE or DELETE.
  """

  use Ecto.Schema
  import Ecto.Changeset

  alias Gavel.Accounts.Bidder
  alias Gavel.Auctions.Auction

  @type t :: %__MODULE__{}

  schema "bids" do
    belongs_to :auction, Auction, type: :binary_id
    belongs_to :bidder, Bidder, type: :binary_id
    belongs_to :leader_after, Bidder, type: :binary_id

    field :seq, :integer
    field :max_amount, :integer
    field :idempotency_key, :string
    field :outcome, Ecto.Enum, values: [:leading, :raised, :outbid]
    field :price_after, :integer
    field :ends_at_after, :utc_datetime_usec
    field :extended, :boolean, default: false
    field :placed_at, :utc_datetime_usec
  end

  @fields [
    :auction_id,
    :bidder_id,
    :leader_after_id,
    :seq,
    :max_amount,
    :idempotency_key,
    :outcome,
    :price_after,
    :ends_at_after,
    :extended,
    :placed_at
  ]

  def changeset(bid, attrs) do
    bid
    |> cast(attrs, @fields)
    |> validate_required(@fields -- [:idempotency_key])
    |> foreign_key_constraint(:bidder_id)
    |> foreign_key_constraint(:auction_id)
    |> foreign_key_constraint(:leader_after_id)
    |> unique_constraint([:auction_id, :seq], name: :bids_auction_id_seq_index)
    |> check_constraint(:seq, name: :bids_seq_contiguous)
    |> unique_constraint([:auction_id, :bidder_id, :idempotency_key],
      name: :bids_auction_id_bidder_id_idempotency_key_index
    )
  end
end
