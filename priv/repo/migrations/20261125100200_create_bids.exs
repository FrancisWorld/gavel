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

    # Keys are scoped to the bidder: one bidder reusing another's key must not
    # be able to suppress that bidder's bid.
    create unique_index(:bids, [:auction_id, :bidder_id, :idempotency_key],
             where: "idempotency_key IS NOT NULL",
             name: :bids_auction_id_bidder_id_idempotency_key_index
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

    # Sequence numbers must be contiguous per auction: the next row is max(seq) + 1.
    # A duplicate reports the unique index it would have hit, so callers can tell a
    # stale writer apart from a gap.
    execute """
    CREATE FUNCTION bids_require_contiguous_seq() RETURNS trigger AS $$
    DECLARE
      last_seq integer;
    BEGIN
      SELECT coalesce(max(seq), 0) INTO last_seq FROM bids WHERE auction_id = NEW.auction_id;

      IF NEW.seq <= last_seq THEN
        RAISE EXCEPTION 'bid seq % already taken for auction %', NEW.seq, NEW.auction_id
          USING ERRCODE = 'unique_violation', CONSTRAINT = 'bids_auction_id_seq_index';
      ELSIF NEW.seq <> last_seq + 1 THEN
        RAISE EXCEPTION 'bid seq % leaves a gap after % for auction %',
          NEW.seq, last_seq, NEW.auction_id
          USING ERRCODE = 'check_violation', CONSTRAINT = 'bids_seq_contiguous';
      END IF;

      RETURN NEW;
    END;
    $$ LANGUAGE plpgsql
    """

    execute """
    CREATE TRIGGER bids_contiguous_seq
    BEFORE INSERT ON bids
    FOR EACH ROW EXECUTE FUNCTION bids_require_contiguous_seq()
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
    execute "DROP TRIGGER bids_contiguous_seq ON bids"
    execute "DROP FUNCTION bids_require_contiguous_seq()"
    execute "DROP TRIGGER bids_no_truncate ON bids"
    execute "DROP TRIGGER bids_append_only ON bids"
    execute "DROP FUNCTION bids_reject_mutation()"
    drop table(:bids)
  end
end
