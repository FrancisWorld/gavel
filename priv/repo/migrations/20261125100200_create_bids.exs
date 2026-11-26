defmodule Gavel.Repo.Migrations.CreateBids do
  use Ecto.Migration

  def up do
    create table(:bids, primary_key: false) do
      add :id, :bigserial, primary_key: true
      add :auction_id, references(:auctions, type: :binary_id, on_delete: :restrict), null: false
      add :bidder_id, references(:bidders, type: :binary_id, on_delete: :restrict), null: false

      # Position of this bid inside its auction, starting at 1 and gap-free.
      add :seq, :integer, null: false
      add :max_amount, :bigint, null: false
      add :idempotency_key, :string

      # Results of applying the bid, stored for auditing and cheap history reads.
      add :outcome, :string, null: false
      add :price_after, :bigint, null: false

      add :leader_after_id, references(:bidders, type: :binary_id, on_delete: :restrict),
        null: false

      add :ends_at_after, :utc_datetime_usec, null: false
      add :extended, :boolean, null: false, default: false

      add :placed_at, :utc_datetime_usec, null: false
    end

    create constraint(:bids, :max_amount_positive, check: "max_amount > 0")
    create constraint(:bids, :seq_positive, check: "seq > 0")
    create constraint(:bids, :valid_outcome, check: "outcome IN ('leading', 'raised', 'outbid')")

    create unique_index(:bids, [:auction_id, :seq])

    create unique_index(:bids, [:auction_id, :idempotency_key],
             where: "idempotency_key IS NOT NULL",
             name: :bids_auction_id_idempotency_key_index
           )

    create index(:bids, [:bidder_id])

    # The bid log is append-only: rows can be inserted, never changed or removed.
    execute """
    CREATE FUNCTION bids_reject_mutation() RETURNS trigger AS $$
    BEGIN
      RAISE EXCEPTION 'bids is append-only (% attempted)', TG_OP
        USING ERRCODE = 'integrity_constraint_violation';
    END;
    $$ LANGUAGE plpgsql
    """

    execute """
    CREATE TRIGGER bids_append_only
    BEFORE UPDATE OR DELETE ON bids
    FOR EACH ROW EXECUTE FUNCTION bids_reject_mutation()
    """

    execute """
    CREATE TRIGGER bids_no_truncate
    BEFORE TRUNCATE ON bids
    FOR EACH STATEMENT EXECUTE FUNCTION bids_reject_mutation()
    """
  end

  def down do
    execute "DROP TRIGGER bids_no_truncate ON bids"
    execute "DROP TRIGGER bids_append_only ON bids"
    execute "DROP FUNCTION bids_reject_mutation()"
    drop table(:bids)
  end
end
