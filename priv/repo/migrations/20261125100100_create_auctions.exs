defmodule Gavel.Repo.Migrations.CreateAuctions do
  use Ecto.Migration

  def change do
    create table(:auctions, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :seller_id, references(:bidders, type: :binary_id, on_delete: :restrict), null: false
      add :title, :string, null: false
      add :description, :text, null: false, default: ""

      # All money is stored as integer minor units (cents). No floats anywhere.
      add :starting_price, :bigint, null: false
      add :reserve_price, :bigint
      add :min_increment, :bigint, null: false
      add :snipe_window_seconds, :integer, null: false, default: 120
      add :extension_seconds, :integer, null: false, default: 120

      add :original_ends_at, :utc_datetime_usec, null: false

      # Projection of the bid log, maintained in the same transaction as each bid.
      # The log is the source of truth; these columns make listing cheap.
      add :ends_at, :utc_datetime_usec, null: false
      add :current_price, :bigint
      add :leader_id, references(:bidders, type: :binary_id, on_delete: :restrict)
      add :bid_count, :integer, null: false, default: 0

      add :status, :string, null: false, default: "open"
      add :winner_id, references(:bidders, type: :binary_id, on_delete: :restrict)
      add :final_price, :bigint
      add :closed_at, :utc_datetime_usec

      timestamps(type: :utc_datetime_usec)
    end

    create constraint(:auctions, :starting_price_positive, check: "starting_price > 0")
    create constraint(:auctions, :min_increment_positive, check: "min_increment > 0")

    create constraint(:auctions, :reserve_not_below_start,
             check: "reserve_price IS NULL OR reserve_price >= starting_price"
           )

    create constraint(:auctions, :valid_status, check: "status IN ('open', 'sold', 'unsold')")

    create constraint(:auctions, :closed_has_timestamp,
             check: "(status = 'open') = (closed_at IS NULL)"
           )

    create index(:auctions, [:status, :ends_at])
    create index(:auctions, [:seller_id])
  end
end
