defmodule Gavel.Auctions.EngineTest do
  use ExUnit.Case, async: true

  alias Gavel.Auctions.{Engine, State}

  @t0 ~U[2030-01-01 12:00:00.000000Z]
  @ends ~U[2030-01-01 13:00:00.000000Z]

  @ana %{id: "ana", name: "Ana"}
  @ben %{id: "ben", name: "Ben"}
  @cy %{id: "cy", name: "Cy"}

  defp state(overrides \\ []) do
    struct!(
      State,
      Keyword.merge(
        [
          auction_id: "auction",
          seller_id: "seller",
          starting_price: 1_000,
          min_increment: 100,
          ends_at: @ends,
          snipe_window_seconds: 120,
          extension_seconds: 120
        ],
        overrides
      )
    )
  end

  defp bid!(state, bidder, amount, now \\ @t0, key \\ nil) do
    {:ok, new_state, placement} = Engine.place_bid(state, bidder, amount, key, now)
    {new_state, placement}
  end

  describe "first bid" do
    test "opens at the starting price whatever the maximum is" do
      {s, p} = bid!(state(), @ana, 5_000)

      assert s.price == 1_000
      assert s.leader == @ana
      assert s.leader_max == 5_000
      assert s.bid_count == 1
      assert p.seq == 1
      assert p.outcome == :leading
    end

    test "must reach the starting price" do
      assert {:error, {:bid_too_low, 1_000}} = Engine.place_bid(state(), @ana, 999, nil, @t0)
      assert {:ok, _, _} = Engine.place_bid(state(), @ana, 1_000, nil, @t0)
    end
  end

  describe "proxy bidding" do
    setup do
      {s, _} = bid!(state(), @ana, 5_000)
      %{s: s}
    end

    test "a lower challenger is outbid immediately and pushes the price up", %{s: s} do
      {s, p} = bid!(s, @ben, 2_000)

      assert p.outcome == :outbid
      assert s.leader == @ana
      assert s.price == 2_100
      assert s.leader_max == 5_000
    end

    test "price is capped at the leader's maximum", %{s: s} do
      {s, _} = bid!(s, @ben, 4_950)
      assert s.price == 5_000
      assert s.leader == @ana
    end

    test "equal maximums go to whoever bid first", %{s: s} do
      {s, p} = bid!(s, @ben, 5_000)
      assert p.outcome == :outbid
      assert s.leader == @ana
      assert s.price == 5_000
    end

    test "a higher challenger takes the lead at one increment over the old maximum", %{s: s} do
      {s, p} = bid!(s, @ben, 6_000)
      assert p.outcome == :leading
      assert s.leader == @ben
      assert s.leader_max == 6_000
      assert s.price == 5_100
    end

    test "the price never exceeds the new leader's own maximum", %{s: s} do
      {s, _} = bid!(s, @ben, 5_050)
      assert s.leader == @ben
      assert s.price == 5_050
    end

    test "the leader can raise but not lower their maximum, and the price stays put", %{s: s} do
      {s, p} = bid!(s, @ana, 8_000)
      assert p.outcome == :raised
      assert s.price == 1_000
      assert s.leader_max == 8_000

      assert {:error, {:bid_too_low, 8_001}} = Engine.place_bid(s, @ana, 8_000, nil, @t0)
      assert {:error, {:bid_too_low, 8_001}} = Engine.place_bid(s, @ana, 2_000, nil, @t0)
    end

    test "a challenger must clear the current price by one increment", %{s: s} do
      assert {:error, {:bid_too_low, 1_100}} = Engine.place_bid(s, @ben, 1_099, nil, @t0)
      assert {:ok, _, _} = Engine.place_bid(s, @ben, 1_100, nil, @t0)
    end

    test "an outbid bidder can come back with a higher maximum", %{s: s} do
      {s, _} = bid!(s, @ben, 6_000)
      {s, _} = bid!(s, @ana, 6_500)
      assert s.leader == @ana
      assert s.price == 6_100
    end

    test "three bidders keep the invariant leader_max >= price", %{s: s} do
      {s, _} = bid!(s, @ben, 3_000)
      {s, _} = bid!(s, @cy, 4_000)
      {s, _} = bid!(s, @ben, 4_500)
      assert s.leader == @ana
      assert s.price == 4_600
      assert s.price <= s.leader_max
    end
  end

  describe "reserve price" do
    test "the price jumps to the reserve once the leader's maximum reaches it" do
      s = state(reserve_price: 3_000)
      {s, _} = bid!(s, @ana, 2_500)
      assert s.price == 1_000
      refute Engine.reserve_met?(s)

      {s, _} = bid!(s, @ben, 3_500)
      assert s.leader == @ben
      assert s.price == 3_000
      assert Engine.reserve_met?(s)
    end

    test "a single bid at or above the reserve opens at the reserve" do
      {s, _} = bid!(state(reserve_price: 3_000), @ana, 3_000)
      assert s.price == 3_000
    end

    test "the reserve does not lower a price that is already higher" do
      {s, _} = bid!(state(reserve_price: 1_500), @ana, 9_000)
      {s, _} = bid!(s, @ben, 8_000)
      assert s.price == 8_100
    end
  end

  describe "validation" do
    test "rejects amounts that are not positive integers within bounds" do
      for bad <- [0, -1, 1.5, "1000", nil, 100_000_000_001] do
        assert {:error, :invalid_amount} = Engine.place_bid(state(), @ana, bad, nil, @t0)
      end
    end

    test "the seller cannot bid on their own auction" do
      seller = %{id: "seller", name: "Seller"}
      assert {:error, :seller_cannot_bid} = Engine.place_bid(state(), seller, 5_000, nil, @t0)
    end

    test "bids at or after the end time are rejected even if the process has not closed yet" do
      assert {:error, :auction_closed} = Engine.place_bid(state(), @ana, 5_000, nil, @ends)

      assert {:error, :auction_closed} =
               Engine.place_bid(state(), @ana, 5_000, nil, DateTime.add(@ends, 1, :second))
    end

    test "rejects bids on an auction that has been closed" do
      assert {:error, :auction_closed} =
               Engine.place_bid(state(status: :sold), @ana, 5_000, nil, @t0)
    end

    test "a rejected bid is an error value and leaves no trace" do
      s = state()
      assert {:error, _} = Engine.place_bid(s, @ana, 1, nil, @t0)
    end
  end

  describe "idempotency keys" do
    test "a repeated key reports the original outcome and changes nothing" do
      {s, _} = bid!(state(), @ana, 5_000, @t0, "k1")
      assert {:duplicate, :leading} = Engine.place_bid(s, @ana, 5_000, "k1", @t0)
      assert {:duplicate, :leading} = Engine.place_bid(s, @ana, 9_999, "k1", @t0)
    end

    test "different keys are independent and nil keys are never deduplicated" do
      {s, _} = bid!(state(), @ana, 5_000, @t0, "k1")
      assert {:ok, _, _} = Engine.place_bid(s, @ana, 6_000, "k2", @t0)
      assert {:ok, s, _} = Engine.place_bid(s, @ana, 6_000, nil, @t0)
      assert {:ok, _, _} = Engine.place_bid(s, @ana, 7_000, nil, @t0)
    end
  end

  describe "anti-snipe" do
    test "a bid inside the window pushes the end to now + extension" do
      now = DateTime.add(@ends, -60, :second)
      {s, p} = bid!(state(), @ana, 5_000, now)

      assert p.extended
      assert s.ends_at == DateTime.add(now, 120, :second)
      assert p.ends_at_after == s.ends_at
    end

    test "a bid outside the window leaves the end alone" do
      now = DateTime.add(@ends, -121, :second)
      {s, p} = bid!(state(), @ana, 5_000, now)

      refute p.extended
      assert s.ends_at == @ends
    end

    test "the window edge is inclusive" do
      now = DateTime.add(@ends, -120, :second)
      {s, _} = bid!(state(), @ana, 5_000, now)
      assert s.ends_at == DateTime.add(now, 120, :second)
    end

    test "an extension never shortens the auction" do
      now = DateTime.add(@ends, -100, :second)
      {s, p} = bid!(state(snipe_window_seconds: 300, extension_seconds: 30), @ana, 5_000, now)

      refute p.extended
      assert s.ends_at == @ends
    end

    test "can be disabled with a zero window or extension" do
      now = DateTime.add(@ends, -10, :second)

      {s, _} = bid!(state(snipe_window_seconds: 0), @ana, 5_000, now)
      assert s.ends_at == @ends

      {s, _} = bid!(state(extension_seconds: 0), @ana, 5_000, now)
      assert s.ends_at == @ends
    end

    test "repeated late bids keep extending, one bidding war at a time" do
      {s, _} = bid!(state(), @ana, 5_000, DateTime.add(@ends, -30, :second))
      first_end = s.ends_at

      {s, _} = bid!(s, @ben, 6_000, DateTime.add(first_end, -30, :second))
      assert DateTime.compare(s.ends_at, first_end) == :gt
    end
  end

  describe "close/2" do
    test "does nothing before the end time" do
      assert Engine.close(state(), DateTime.add(@ends, -1, :second)) == :not_due
    end

    test "an auction with no bids closes unsold" do
      assert {:closed, %State{status: :unsold}, %{winner: nil, final_price: nil}} =
               Engine.close(state(), @ends)
    end

    test "sells to the leader at the current price" do
      {s, _} = bid!(state(), @ana, 5_000)
      {s, _} = bid!(s, @ben, 2_000)

      assert {:closed, %State{status: :sold}, result} = Engine.close(s, @ends)
      assert result == %{status: :sold, winner: @ana, final_price: 2_100}
    end

    test "closes unsold when the reserve was never reached" do
      {s, _} = bid!(state(reserve_price: 9_000), @ana, 5_000)
      assert {:closed, %State{status: :unsold}, %{winner: nil}} = Engine.close(s, @ends)
    end

    test "an already closed auction is not closed again" do
      assert Engine.close(state(status: :sold), @ends) == :not_due
    end
  end

  describe "replay/2" do
    test "reproduces the live state from the stored submissions" do
      {s1, _} = bid!(state(), @ana, 5_000, @t0, "a")
      {s2, _} = bid!(s1, @ben, 2_000, DateTime.add(@t0, 1, :second), "b")
      {live, _} = bid!(s2, @cy, 7_000, DateTime.add(@ends, -30, :second), "c")

      entries = [
        {1, @ana, 5_000, "a", @t0},
        {2, @ben, 2_000, "b", DateTime.add(@t0, 1, :second)},
        {3, @cy, 7_000, "c", DateTime.add(@ends, -30, :second)}
      ]

      assert {:ok, ^live} = Engine.replay(state(), entries)
    end

    test "refuses a log the rules would not have accepted" do
      entries = [{1, @ana, 5_000, nil, @t0}, {2, @ben, 10, nil, @t0}]

      assert {:error, {:unreplayable, 2, {:error, {:bid_too_low, _}}}} =
               Engine.replay(state(), entries)
    end

    test "fails loudly on a gap instead of renumbering the row" do
      entries = [{1, @ana, 5_000, nil, @t0}, {3, @ben, 6_000, nil, @t0}]

      assert {:error, {:unreplayable, 2, {:unexpected_seq, 3}}} =
               Engine.replay(state(), entries)
    end

    test "fails on a repeated or reordered sequence number" do
      assert {:error, {:unreplayable, 2, {:unexpected_seq, 1}}} =
               Engine.replay(state(), [{1, @ana, 5_000, nil, @t0}, {1, @ben, 6_000, nil, @t0}])

      assert {:error, {:unreplayable, 1, {:unexpected_seq, 2}}} =
               Engine.replay(state(), [{2, @ana, 5_000, nil, @t0}])
    end
  end

  describe "idempotency key scope and validation" do
    test "a key only deduplicates the bidder who used it" do
      {s, _} = bid!(state(), @ana, 5_000, @t0, "shared")

      # Ben reusing Ana's key string must not be treated as a retry of Ana's bid.
      assert {:ok, s, %{outcome: :outbid}} = Engine.place_bid(s, @ben, 2_000, "shared", @t0)
      assert s.keys == %{{"ana", "shared"} => :leading, {"ben", "shared"} => :outbid}
      assert {:duplicate, :outbid} = Engine.place_bid(s, @ben, 2_000, "shared", @t0)
      assert {:duplicate, :leading} = Engine.place_bid(s, @ana, 5_000, "shared", @t0)
    end

    test "only short strings of safe characters are accepted" do
      for good <- [nil, "a", "k-1_B", Ecto.UUID.generate(), String.duplicate("x", 64)] do
        assert Engine.valid_key?(good)
      end

      for bad <- [123, :atom, %{}, ["k"], "", String.duplicate("x", 65), "has space", "a/b", "ü"] do
        refute Engine.valid_key?(bad)
        assert {:error, :invalid_key} = Engine.place_bid(state(), @ana, 5_000, bad, @t0)
      end
    end
  end
end
