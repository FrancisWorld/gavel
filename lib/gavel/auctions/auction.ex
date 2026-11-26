defmodule Gavel.Auctions.Auction do
  @moduledoc """
  Auction listing: immutable terms plus a projection of the bid log.

  `original_ends_at` and the pricing terms never change. `ends_at`, `current_price`,
  `leader_id` and `bid_count` are rewritten inside the same transaction that appends
  a bid, so they always agree with the log. `status` moves once, from `:open` to
  `:sold` or `:unsold`.
  """

  use Ecto.Schema
  import Ecto.Changeset

  alias Gavel.Accounts.Bidder
  alias Gavel.Money

  @type t :: %__MODULE__{}

  @primary_key {:id, :binary_id, autogenerate: true}
  @timestamps_opts [type: :utc_datetime_usec]

  schema "auctions" do
    belongs_to :seller, Bidder, type: :binary_id
    belongs_to :leader, Bidder, type: :binary_id
    belongs_to :winner, Bidder, type: :binary_id

    field :title, :string
    field :description, :string, default: ""
    field :starting_price, :integer
    field :reserve_price, :integer
    field :min_increment, :integer
    field :snipe_window_seconds, :integer, default: 120
    field :extension_seconds, :integer, default: 120
    field :original_ends_at, :utc_datetime_usec
    field :ends_at, :utc_datetime_usec
    field :current_price, :integer
    field :bid_count, :integer, default: 0
    field :status, Ecto.Enum, values: [:open, :sold, :unsold], default: :open
    field :final_price, :integer
    field :closed_at, :utc_datetime_usec

    # Input only: converted into `original_ends_at`/`ends_at` when creating.
    field :duration_seconds, :integer, virtual: true

    timestamps()
  end

  @max_duration_seconds 7 * 24 * 3600

  @doc "Longest allowed auction duration, in seconds."
  def max_duration_seconds, do: @max_duration_seconds

  @doc "Builds the changeset used to create an auction owned by `seller_id`."
  def create_changeset(auction, seller_id, attrs, now \\ DateTime.utc_now()) do
    auction
    |> cast(attrs, [
      :title,
      :description,
      :starting_price,
      :reserve_price,
      :min_increment,
      :snipe_window_seconds,
      :extension_seconds,
      :duration_seconds
    ])
    |> put_change(:seller_id, seller_id)
    |> update_change(:title, &String.trim/1)
    |> update_change(:description, &String.trim/1)
    |> validate_required([:title, :starting_price, :min_increment, :duration_seconds])
    |> validate_length(:title, min: 3, max: 120)
    |> validate_length(:description, max: 2000)
    |> validate_number(:starting_price, greater_than: 0, less_than_or_equal_to: Money.max_cents())
    |> validate_number(:reserve_price, greater_than: 0, less_than_or_equal_to: Money.max_cents())
    |> validate_number(:min_increment, greater_than: 0, less_than_or_equal_to: Money.max_cents())
    |> validate_number(:snipe_window_seconds,
      greater_than_or_equal_to: 0,
      less_than_or_equal_to: 3600
    )
    |> validate_number(:extension_seconds,
      greater_than_or_equal_to: 0,
      less_than_or_equal_to: 3600
    )
    |> validate_number(:duration_seconds,
      greater_than_or_equal_to: 1,
      less_than_or_equal_to: @max_duration_seconds
    )
    |> validate_reserve()
    |> put_end_times(now)
    |> foreign_key_constraint(:seller_id)
  end

  defp validate_reserve(changeset) do
    start = get_field(changeset, :starting_price)
    reserve = get_field(changeset, :reserve_price)

    if is_integer(start) and is_integer(reserve) and reserve < start do
      add_error(changeset, :reserve_price, "must not be lower than the starting price")
    else
      changeset
    end
  end

  defp put_end_times(changeset, now) do
    case get_change(changeset, :duration_seconds) do
      seconds when is_integer(seconds) and seconds > 0 ->
        ends_at = DateTime.add(now, seconds, :second)

        changeset
        |> put_change(:original_ends_at, ends_at)
        |> put_change(:ends_at, ends_at)

      _ ->
        changeset
    end
  end
end
