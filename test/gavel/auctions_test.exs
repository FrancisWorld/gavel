defmodule Gavel.AuctionsTest do
  use Gavel.DataCase

  alias Gavel.Auctions
  alias Gavel.Auctions.{Auction, Events, Runtime, Snapshot}

  setup do
    %{seller: bidder_fixture("Seller"), ana: bidder_fixture("Ana"), ben: bidder_fixture("Ben")}
  end

  describe "create_auction/2" do
    test "stores the listing, starts its process and announces it", %{seller: seller} do
      Events.subscribe_lobby()

      assert {:ok, auction} =
               Auctions.create_auction(seller, %{
                 title: "  Lamp  ",
                 starting_price: 2_500,
                 min_increment: 100,
                 reserve_price: 4_000,
                 duration_seconds: 600
               })

      assert auction.title == "Lamp"
      assert auction.status == :open
      assert auction.original_ends_at == auction.ends_at
      assert DateTime.diff(auction.ends_at, DateTime.utc_now()) in 595..600
      assert Auctions.running?(auction.id)
      assert_receive {:auction_changed, %Snapshot{status: :open}}
    end

    test "validates every rule and reports field errors", %{seller: seller} do
      assert {:error, cs} = Auctions.create_auction(seller, %{})

      assert %{
               title: ["can't be blank"],
               starting_price: ["can't be blank"],
               min_increment: ["can't be blank"],
               duration_seconds: ["can't be blank"]
             } = errors_on(cs)

      assert {:error, cs} =
               Auctions.create_auction(seller, %{
                 title: "ok title",
                 starting_price: 5_000,
                 reserve_price: 4_000,
                 min_increment: 0,
                 duration_seconds: 99_999_999,
                 snipe_window_seconds: -1
               })

      errors = errors_on(cs)
      assert errors.reserve_price == ["must not be lower than the starting price"]
      assert errors.min_increment != []
      assert errors.duration_seconds != []
      assert errors.snipe_window_seconds != []
    end

    test "rejects floats-as-money and oversized amounts", %{seller: seller} do
      assert {:error, cs} =
               Auctions.create_auction(seller, %{
                 title: "float",
                 starting_price: 10.5,
                 min_increment: 1,
                 duration_seconds: 60
               })

      assert errors_on(cs).starting_price != []

      assert {:error, cs} =
               Auctions.create_auction(seller, %{
                 title: "huge",
                 starting_price: 100_000_000_001,
                 min_increment: 1,
                 duration_seconds: 60
               })

      assert errors_on(cs).starting_price != []
    end
  end

  describe "reading" do
    test "get_auction/1 tolerates garbage ids", %{seller: seller} do
      auction = auction_fixture(seller)
      assert %Auction{seller: %{name: "Seller"}} = Auctions.get_auction(auction.id)
      assert Auctions.get_auction("not-a-uuid") == nil
      assert Auctions.get_auction(Ecto.UUID.generate()) == nil
      assert Auctions.get_auction(nil) == nil
    end

    test "snapshot exposes reserve status but never the reserve or the maximum",
         %{seller: seller, ana: ana} do
      auction = auction_fixture(seller, reserve_price: 20_000)
      assert {:ok, %Snapshot{reserve: :not_met}} = Auctions.snapshot(auction.id)

      {:ok, _} = Auctions.place_bid(auction.id, ana, 31_337)
      {:ok, snap} = Auctions.snapshot(auction.id)

      assert snap.reserve == :met
      assert snap.price == 20_000
      refute Map.has_key?(snap, :leader_max)
      refute Map.has_key?(snap, :reserve_price)
      refute inspect(snap) =~ "31337"
    end

    test "list_auctions/2 orders open auctions by closing time", %{seller: seller} do
      late = auction_fixture(seller, title: "late", duration_seconds: 7_200)
      soon = auction_fixture(seller, title: "soon", duration_seconds: 60)

      assert [%{id: first}, %{id: second}] = Auctions.list_auctions(:open)
      assert {first, second} == {soon.id, late.id}
      assert Auctions.list_auctions(:closed) == []
    end

    test "list_auctions(:closed) lists finished auctions", %{seller: seller} do
      done = stored_auction_fixture(seller, 10_000)

      Repo.update_all(from(a in Auction, where: a.id == ^done.id),
        set: [status: :sold, closed_at: DateTime.utc_now()]
      )

      assert [%{id: id}] = Auctions.list_auctions(:closed)
      assert id == done.id
    end

    test "list_bids/2 is newest first, bounded, and never exposes maximums",
         %{seller: seller, ana: ana, ben: ben} do
      auction = auction_fixture(seller)
      {:ok, _} = Auctions.place_bid(auction.id, ana, 5_000)
      {:ok, _} = Auctions.place_bid(auction.id, ben, 2_000)
      {:ok, _} = Auctions.place_bid(auction.id, ana, 6_000)

      assert [%{seq: 3, outcome: :raised}, %{seq: 2, outcome: :outbid}] =
               Auctions.list_bids(auction.id, 2)

      refute Enum.any?(Auctions.list_bids(auction.id), &Map.has_key?(&1, :max_amount))
    end

    test "highest_max/2 is private to the bidder who placed it",
         %{seller: seller, ana: ana, ben: ben} do
      auction = auction_fixture(seller)
      {:ok, _} = Auctions.place_bid(auction.id, ana, 5_000)
      {:ok, _} = Auctions.place_bid(auction.id, ana, 7_000)

      assert Auctions.highest_max(auction.id, ana.id) == 7_000
      assert Auctions.highest_max(auction.id, ben.id) == nil
    end
  end

  describe "Snapshot.min_bid_for/3" do
    test "challengers need the price plus an increment, the leader just needs to raise",
         %{seller: seller, ana: ana, ben: ben} do
      auction = auction_fixture(seller)
      {:ok, snap} = Auctions.snapshot(auction.id)
      assert Snapshot.min_bid_for(snap, ana.id, nil) == 1_000

      {:ok, %{snapshot: snap}} = Auctions.place_bid(auction.id, ana, 5_000)
      assert Snapshot.min_bid_for(snap, ben.id, nil) == 1_100
      assert Snapshot.min_bid_for(snap, ana.id, 5_000) == 5_001
      assert Snapshot.min_bid_for(%{snap | status: :sold}, ben.id, nil) == nil
    end
  end

  describe "closed auctions" do
    test "snapshot of a closed auction is read from storage", %{seller: seller, ana: ana} do
      auction = stored_auction_fixture(seller, 10_000, %{reserve_price: 1_000})
      {:ok, _} = Runtime.ensure_started(auction.id)
      {:ok, _} = Auctions.place_bid(auction.id, ana, 1_500)

      DynamicSupervisor.terminate_child(
        Runtime.supervisor(),
        Runtime.whereis(auction.id)
      )

      Repo.update_all(from(a in Auction, where: a.id == ^auction.id),
        set: [status: :sold, winner_id: ana.id, final_price: 1_000, closed_at: DateTime.utc_now()]
      )

      assert {:ok, snap} = Auctions.snapshot(auction.id)
      assert %{status: :sold, reserve: :met, price: 1_000, min_next_bid: nil} = snap
      assert snap.leader.name == "Ana"
      refute Auctions.running?(auction.id)
    end
  end
end
