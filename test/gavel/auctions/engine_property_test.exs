defmodule Gavel.Auctions.EnginePropertyTest do
  @moduledoc """
  Property tests for the proxy-bidding rules. Random sequences of bids, some valid and
  most not, are thrown at the engine and checked against an independent closed-form
  model of who should be winning and at what price.
  """
  use ExUnit.Case, async: true
  use ExUnitProperties

  alias Gavel.Auctions.{Engine, State}

  @t0 ~U[2030-01-01 12:00:00.000000Z]
  @bidders for i <- 1..4, do: %{id: "bidder-#{i}", name: "Bidder #{i}"}

  defp terms do
    gen all(
          increment <- integer(1..400),
          reserve <- one_of([constant(nil), integer(1_000..25_000)]),
          window <- integer(0..600),
          extension <- integer(0..600)
        ) do
      %State{
        auction_id: "auction",
        seller_id: "seller",
        starting_price: 1_000,
        reserve_price: reserve,
        min_increment: increment,
        ends_at: DateTime.add(@t0, 3_600, :second),
        snipe_window_seconds: window,
        extension_seconds: extension
      }
    end
  end

  defp step do
    gen all(
          bidder <- member_of(@bidders),
          amount <- one_of([integer(1..30_000), integer(900..6_000)]),
          gap <- integer(0..400)
        ) do
      {bidder, amount, gap}
    end
  end

  # Runs the steps, returning the final state and every accepted {bidder, max}.
  defp run(state, steps) do
    {final, accepted, _now} =
      Enum.reduce(steps, {state, [], @t0}, fn {bidder, amount, gap}, {s, acc, now} ->
        now = DateTime.add(now, gap, :second)

        case Engine.place_bid(s, bidder, amount, nil, now) do
          {:ok, next, placement} -> {next, [{placement, now} | acc], now}
          {:error, _} -> {s, acc, now}
        end
      end)

    {final, Enum.reverse(accepted)}
  end

  property "the leader is the highest accepted maximum, ties going to the earliest bid" do
    check all(state <- terms(), steps <- list_of(step(), max_length: 40), max_runs: 300) do
      {final, accepted} = run(state, steps)
      bids = Enum.map(accepted, fn {p, _} -> {p.bidder, p.max_amount} end)

      case expected_leader(bids) do
        nil ->
          assert final.leader == nil
          assert final.price == nil

        {leader, max} ->
          assert final.leader == leader
          assert final.leader_max == max
      end
    end
  end

  property "the price equals the closed-form proxy price when nobody raises their own maximum" do
    check all(state <- terms(), steps <- list_of(step(), max_length: 40), max_runs: 300) do
      {final, accepted} = run(state, steps)
      bids = Enum.map(accepted, fn {p, _} -> {p.bidder, p.max_amount} end)

      # Raising your own maximum deliberately leaves the visible price where it was, so
      # the closed form only describes histories without raises.
      if Enum.all?(accepted, fn {p, _} -> p.outcome != :raised end) do
        case expected_leader(bids) do
          nil -> assert final.price == nil
          {leader, max} -> assert final.price == expected_price(state, bids, leader, max)
        end
      end
    end
  end

  property "the price is always between the runner-up's maximum and the closed form" do
    check all(state <- terms(), steps <- list_of(step(), max_length: 40), max_runs: 300) do
      {final, accepted} = run(state, steps)
      bids = Enum.map(accepted, fn {p, _} -> {p.bidder, p.max_amount} end)

      with {leader, max} <- expected_leader(bids) do
        assert final.price <= expected_price(state, bids, leader, max)

        runner_up =
          bids
          |> Enum.reject(fn {bidder, _} -> bidder == leader end)
          |> Enum.map(fn {_, m} -> m end)
          |> Enum.max(fn -> 0 end)

        assert final.price >= min(runner_up, max)
      end
    end
  end

  property "price never decreases and never exceeds the leader's maximum" do
    check all(state <- terms(), steps <- list_of(step(), max_length: 40), max_runs: 300) do
      {_final, accepted} = run(state, steps)
      prices = Enum.map(accepted, fn {p, _} -> p.price_after end)

      assert prices == Enum.sort(prices)
      assert Enum.all?(accepted, fn {p, _} -> p.price_after >= state.starting_price end)
    end
  end

  property "the visible price never exceeds the leader's hidden maximum" do
    check all(state <- terms(), steps <- list_of(step(), max_length: 40), max_runs: 300) do
      {final, _accepted} = run(state, steps)
      if final.leader, do: assert(final.price <= final.leader_max)
    end
  end

  property "the end time only ever moves later and sequence numbers have no gaps" do
    check all(state <- terms(), steps <- list_of(step(), max_length: 40), max_runs: 300) do
      {final, accepted} = run(state, steps)
      ends = Enum.map(accepted, fn {p, _} -> p.ends_at_after end)

      assert ends == Enum.sort(ends, DateTime)
      assert Enum.map(accepted, fn {p, _} -> p.seq end) == Enum.to_list(1..length(accepted)//1)
      assert final.bid_count == length(accepted)
    end
  end

  property "a bid is accepted exactly when it reaches the advertised minimum" do
    check all(state <- terms(), steps <- list_of(step(), max_length: 40), max_runs: 300) do
      Enum.reduce(steps, {state, @t0}, fn {bidder, amount, gap}, {s, now} ->
        now = DateTime.add(now, gap, :second)
        minimum = Engine.minimum_bid(s, bidder.id)
        open? = DateTime.compare(now, s.ends_at) == :lt

        case Engine.place_bid(s, bidder, amount, nil, now) do
          {:ok, next, _} ->
            assert open? and amount >= minimum
            {next, now}

          {:error, {:bid_too_low, ^minimum}} ->
            assert open? and amount < minimum
            {s, now}

          {:error, :auction_closed} ->
            refute open?
            {s, now}
        end
      end)
    end
  end

  property "replaying the accepted submissions rebuilds exactly the live state" do
    check all(state <- terms(), steps <- list_of(step(), max_length: 40), max_runs: 300) do
      {final, accepted} = run(state, steps)
      entries = Enum.map(accepted, fn {p, now} -> {p.seq, p.bidder, p.max_amount, p.key, now} end)

      assert {:ok, ^final} = Engine.replay(state, entries)
    end
  end

  property "the seller can never win, and a sale happens only at the leader's price with the reserve met" do
    check all(state <- terms(), steps <- list_of(step(), max_length: 40), max_runs: 200) do
      {final, _} = run(state, steps)
      far_future = DateTime.add(final.ends_at, 1, :second)

      assert {:closed, closed, result} = Engine.close(final, far_future)
      assert result.winner == nil or result.winner.id != "seller"

      case result do
        %{status: :sold} ->
          assert Engine.reserve_met?(final)
          assert result.final_price == final.price
          assert result.winner == final.leader

        %{status: :unsold} ->
          refute final.leader && Engine.reserve_met?(final)
      end

      assert closed.status == result.status
    end
  end

  # Independent model: best accepted maximum per bidder, remembering when it was
  # first reached. The winner has the highest maximum; earlier wins ties.
  defp expected_leader([]), do: nil

  defp expected_leader(bids) do
    best =
      bids
      |> Enum.with_index()
      |> Enum.reduce(%{}, fn {{bidder, max}, idx}, acc ->
        case acc do
          %{^bidder => {existing, _}} when existing >= max -> acc
          _ -> Map.put(acc, bidder, {max, idx})
        end
      end)

    {bidder, {max, _idx}} = Enum.min_by(best, fn {_b, {max, idx}} -> {-max, idx} end)
    {bidder, max}
  end

  defp expected_price(state, bids, leader, leader_max) do
    runner_up =
      bids
      |> Enum.reject(fn {bidder, _} -> bidder == leader end)
      |> Enum.map(fn {_, max} -> max end)
      |> Enum.max(fn -> nil end)

    base =
      if runner_up,
        do: min(leader_max, runner_up + state.min_increment),
        else: state.starting_price

    if state.reserve_price && leader_max >= state.reserve_price,
      do: max(base, state.reserve_price),
      else: base
  end
end
