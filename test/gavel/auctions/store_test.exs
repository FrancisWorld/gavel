defmodule Gavel.Auctions.StoreTest do
  use Gavel.DataCase

  alias Gavel.Auctions
  alias Gavel.Auctions.{Auction, Bid, Runtime, Store}

  setup do
    seller = bidder_fixture("Seller")
    ana = bidder_fixture("Ana")
    auction = auction_fixture(seller)
    {:ok, _} = Auctions.place_bid(auction.id, ana, 5_000)
    %{seller: seller, ana: ana, auction: auction}
  end

  describe "the bid log is append-only" do
    test "UPDATE is rejected by the database", %{auction: auction} do
      assert_raise Postgrex.Error, ~r/append-only/, fn ->
        Repo.update_all(from(b in Bid, where: b.auction_id == ^auction.id), set: [max_amount: 1])
      end
    end

    test "DELETE is rejected by the database", %{auction: auction} do
      assert_raise Postgrex.Error, ~r/append-only/, fn ->
        Repo.delete_all(from b in Bid, where: b.auction_id == ^auction.id)
      end
    end

    test "TRUNCATE is rejected by the database" do
      assert_raise Postgrex.Error, ~r/append-only/, fn ->
        Repo.query!("TRUNCATE bids")
      end
    end

    test "an auction with bids cannot be deleted out from under its log", %{auction: auction} do
      assert_raise Postgrex.Error, ~r/foreign_key|violates/, fn ->
        Repo.delete_all(from a in Auction, where: a.id == ^auction.id)
      end
    end
  end

  describe "constraints" do
    test "a second bid with the same sequence number is refused", %{auction: auction, ana: ana} do
      [row] = Repo.all(from b in Bid, where: b.auction_id == ^auction.id)

      attrs =
        row
        |> Map.take([
          :auction_id,
          :bidder_id,
          :leader_after_id,
          :max_amount,
          :outcome,
          :price_after,
          :ends_at_after,
          :placed_at
        ])
        |> Map.put(:seq, row.seq)

      assert {:error, changeset} = %Bid{} |> Bid.changeset(attrs) |> Repo.insert()
      assert %{auction_id: ["has already been taken"]} = errors_on(changeset)
      assert ana.id == row.bidder_id
    end

    test "the database refuses a sequence gap but reports a stale duplicate separately",
         %{auction: auction, ana: ana} do
      attrs = %{
        auction_id: auction.id,
        bidder_id: ana.id,
        leader_after_id: ana.id,
        max_amount: 6_000,
        outcome: :raised,
        price_after: 1_000,
        ends_at_after: auction.ends_at,
        placed_at: DateTime.utc_now()
      }

      assert {:error, gap} = %Bid{} |> Bid.changeset(Map.put(attrs, :seq, 3)) |> Repo.insert()
      assert %{seq: ["is invalid"]} = errors_on(gap)

      assert {:error, dup} = %Bid{} |> Bid.changeset(Map.put(attrs, :seq, 1)) |> Repo.insert()
      assert %{auction_id: ["has already been taken"]} = errors_on(dup)

      assert {:ok, _} = %Bid{} |> Bid.changeset(Map.put(attrs, :seq, 2)) |> Repo.insert()
    end

    test "the database enforces money rules independently of the application", %{seller: seller} do
      assert_raise Postgrex.Error, ~r/starting_price_positive/, fn ->
        Repo.query!(
          """
          INSERT INTO auctions (id, seller_id, title, description, starting_price, min_increment,
            snipe_window_seconds, extension_seconds, original_ends_at, ends_at, bid_count, status,
            inserted_at, updated_at)
          VALUES (gen_random_uuid(), $1, 'bad', '', 0, 1, 0, 0, now(), now(), 0, 'open', now(), now())
          """,
          [Ecto.UUID.dump!(seller.id)]
        )
      end
    end
  end

  describe "load/1" do
    test "rebuilds the in-memory state from the log", %{auction: auction, ana: ana} do
      assert {:ok, state} = Store.load(auction.id)
      assert state.leader == %{id: ana.id, name: "Ana"}
      assert state.leader_max == 5_000
      assert state.price == 1_000
      assert state.bid_count == 1
      assert state.status == :open
    end

    test "reports unknown auctions" do
      assert {:error, :not_found} = Store.load(Ecto.UUID.generate())
    end

    test "carries the final status of closed auctions", %{auction: auction} do
      Repo.update_all(from(a in Auction, where: a.id == ^auction.id),
        set: [status: :sold, closed_at: DateTime.utc_now()]
      )

      assert {:ok, %{status: :sold}} = Store.load(auction.id)
    end
  end

  describe "open_auction_ids/0" do
    test "lists only auctions that still need a process", %{seller: seller, auction: auction} do
      closed = stored_auction_fixture(seller, 10_000)

      Repo.update_all(from(a in Auction, where: a.id == ^closed.id),
        set: [status: :unsold, closed_at: DateTime.utc_now()]
      )

      assert Store.open_auction_ids() == [auction.id]
    end
  end

  test "runtime registry resolves the process by auction id", %{auction: auction} do
    assert is_pid(Runtime.whereis(auction.id))
    assert Runtime.running_count() >= 1
    assert Runtime.whereis(Ecto.UUID.generate()) == nil
  end
end
