defmodule Gavel.Auctions.RecoveryTest do
  use Gavel.DataCase

  alias Gavel.Auctions
  alias Gavel.Auctions.{Auction, Events, Recovery, Runtime}

  @moduletag capture_log: true

  setup do
    %{seller: bidder_fixture("Seller"), ana: bidder_fixture("Ana")}
  end

  test "restarts a process for every open auction and none for closed ones", %{seller: seller} do
    open_a = stored_auction_fixture(seller, 60_000)
    open_b = stored_auction_fixture(seller, 60_000)
    closed = stored_auction_fixture(seller, 60_000)

    Repo.update_all(from(a in Auction, where: a.id == ^closed.id),
      set: [status: :unsold, closed_at: DateTime.utc_now()]
    )

    assert Recovery.run() == 2

    assert Auctions.running?(open_a.id)
    assert Auctions.running?(open_b.id)
    refute Auctions.running?(closed.id)
  end

  test "is idempotent when processes are already running", %{seller: seller} do
    stored_auction_fixture(seller, 60_000)
    assert Recovery.run() == 1
    assert Recovery.run() == 1
    assert Runtime.running_count() == 1
  end

  test "an auction whose end passed while the node was down is closed on recovery",
       %{seller: seller, ana: ana} do
    auction = stored_auction_fixture(seller, 600)
    {:ok, _} = Runtime.ensure_started(auction.id)
    {:ok, _} = Auctions.place_bid(auction.id, ana, 3_000)

    # Simulate a node going away: stop the process without letting it close the auction.
    DynamicSupervisor.terminate_child(Runtime.supervisor(), Runtime.whereis(auction.id))
    Process.sleep(700)
    assert Repo.get!(Auction, auction.id).status == :open

    Events.subscribe(auction.id)
    assert Recovery.run() == 1

    assert_receive {:auction_closed, %{status: :sold, price: 1_000}}, 2_000
    assert %Auction{status: :sold, winner_id: winner} = Repo.get!(Auction, auction.id)
    assert winner == ana.id
  end

  test "the supervised task runs on start", %{seller: seller} do
    stored_auction_fixture(seller, 60_000)
    assert {:ok, pid} = Recovery.start_link([])
    ref = Process.monitor(pid)
    assert_receive {:DOWN, ^ref, _, _, :normal}
    assert Runtime.running_count() == 1
  end
end
