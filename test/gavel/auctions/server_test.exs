defmodule Gavel.Auctions.ServerTest do
  use Gavel.DataCase

  # Crashes and unreplayable logs are provoked on purpose; keep their error logs quiet.
  @moduletag capture_log: true

  alias Gavel.Auctions
  alias Gavel.Auctions.{Auction, Bid, Events, Recovery, Runtime, State, Store, Telemetry}

  setup do
    seller = bidder_fixture("Seller")
    %{seller: seller, ana: bidder_fixture("Ana"), ben: bidder_fixture("Ben")}
  end

  defp bid_rows(auction_id) do
    Repo.all(from b in Bid, where: b.auction_id == ^auction_id, order_by: b.seq)
  end

  defp wait_for_restart(auction_id, old_pid) do
    eventually(fn ->
      pid = Runtime.whereis(auction_id)
      if pid && pid != old_pid, do: pid
    end)
  end

  defp kill(auction_id) do
    pid = Runtime.whereis(auction_id)
    ref = Process.monitor(pid)
    Process.exit(pid, :kill)
    assert_receive {:DOWN, ^ref, _, _, :killed}
    pid
  end

  describe "placing bids" do
    test "persists each bid, answers with the outcome and keeps the projection in sync", ctx do
      auction = auction_fixture(ctx.seller)

      assert {:ok, %{outcome: :leading, snapshot: snap}} =
               Auctions.place_bid(auction.id, ctx.ana, 5_000)

      assert snap.price == 1_000
      assert snap.leader == %{id: ctx.ana.id, name: "Ana"}

      assert {:ok, %{outcome: :outbid, snapshot: snap}} =
               Auctions.place_bid(auction.id, ctx.ben, 2_000)

      assert snap.price == 2_100
      assert snap.leader.id == ctx.ana.id

      assert [%{seq: 1, max_amount: 5_000}, %{seq: 2, max_amount: 2_000, price_after: 2_100}] =
               bid_rows(auction.id)

      row = Repo.get!(Auction, auction.id)
      assert row.current_price == 2_100
      assert row.leader_id == ctx.ana.id
      assert row.bid_count == 2
    end

    test "rejections carry a reason, are not stored and do not burn a sequence number", ctx do
      auction = auction_fixture(ctx.seller)

      assert {:error, {:bid_too_low, 1_000}} = Auctions.place_bid(auction.id, ctx.ana, 10)
      assert {:error, :invalid_amount} = Auctions.place_bid(auction.id, ctx.ana, -5)
      assert {:error, :seller_cannot_bid} = Auctions.place_bid(auction.id, ctx.seller, 5_000)
      assert bid_rows(auction.id) == []

      assert {:ok, _} = Auctions.place_bid(auction.id, ctx.ana, 1_000)
      assert [%{seq: 1}] = bid_rows(auction.id)
    end

    test "a bid by an unknown bidder fails cleanly and leaves state untouched", ctx do
      auction = auction_fixture(ctx.seller)
      ghost = %Gavel.Accounts.Bidder{id: Ecto.UUID.generate(), name: "Ghost"}

      assert {:error, :unknown_bidder} = Auctions.place_bid(auction.id, ghost, 5_000)

      assert {:ok, snap} = Auctions.snapshot(auction.id)
      assert snap.bid_count == 0
      assert snap.leader == nil
      assert bid_rows(auction.id) == []

      pid = Runtime.whereis(auction.id)
      assert {:ok, %{snapshot: %{bid_count: 1}}} = Auctions.place_bid(auction.id, ctx.ana, 1_500)
      assert Runtime.whereis(auction.id) == pid
      assert [%{seq: 1}] = bid_rows(auction.id)
    end

    test "unknown and malformed auction ids", ctx do
      assert {:error, :not_found} = Auctions.place_bid(Ecto.UUID.generate(), ctx.ana, 1_000)
      assert {:error, :not_found} = Auctions.place_bid("nope", ctx.ana, 1_000)
      assert {:error, :not_found} = Auctions.snapshot(Ecto.UUID.generate())
    end

    test "broadcasts the new snapshot and a public entry without the maximum", ctx do
      auction = auction_fixture(ctx.seller)
      Events.subscribe(auction.id)
      Events.subscribe_lobby()

      {:ok, _} = Auctions.place_bid(auction.id, ctx.ana, 7_777)

      assert_receive {:bid_placed, snapshot, entry}
      assert snapshot.price == 1_000
      assert entry.bidder.name == "Ana"
      assert entry.outcome == :leading
      refute inspect(entry) =~ "7777"
      refute inspect(snapshot) =~ "7777"
      assert_receive {:auction_changed, %{auction_id: id}} when id == auction.id
    end
  end

  describe "idempotency" do
    test "a retried bid with the same key is acknowledged once and stored once", ctx do
      auction = auction_fixture(ctx.seller)

      assert {:ok, %{duplicate: false, outcome: :leading}} =
               Auctions.place_bid(auction.id, ctx.ana, 5_000, "key-1")

      assert {:ok, %{duplicate: true, outcome: :leading}} =
               Auctions.place_bid(auction.id, ctx.ana, 5_000, "key-1")

      assert [_only_one] = bid_rows(auction.id)
    end

    test "the key survives a crash: the retry after a restart is still recognised", ctx do
      auction = auction_fixture(ctx.seller)
      {:ok, _} = Auctions.place_bid(auction.id, ctx.ana, 5_000, "key-1")

      old = kill(auction.id)
      wait_for_restart(auction.id, old)

      assert {:ok, %{duplicate: true}} = Auctions.place_bid(auction.id, ctx.ana, 5_000, "key-1")
      assert [_only_one] = bid_rows(auction.id)
    end

    test "the database itself refuses a second row with the same key", ctx do
      auction = auction_fixture(ctx.seller)
      {:ok, _} = Auctions.place_bid(auction.id, ctx.ana, 5_000, "key-1")
      [row] = bid_rows(auction.id)

      attrs =
        row
        |> Map.take([
          :auction_id,
          :bidder_id,
          :leader_after_id,
          :max_amount,
          :idempotency_key,
          :outcome,
          :price_after,
          :ends_at_after,
          :extended,
          :placed_at
        ])
        |> Map.put(:seq, 2)

      assert {:error, changeset} = %Bid{} |> Bid.changeset(attrs) |> Repo.insert()
      assert %{auction_id: ["has already been taken"]} = errors_on(changeset)
    end
  end

  describe "idempotency key scope and validation" do
    test "another bidder reusing a key cannot suppress a bid", ctx do
      auction = auction_fixture(ctx.seller)

      assert {:ok, %{duplicate: false}} = Auctions.place_bid(auction.id, ctx.ana, 5_000, "shared")

      assert {:ok, %{duplicate: false, outcome: :outbid}} =
               Auctions.place_bid(auction.id, ctx.ben, 2_000, "shared")

      assert [%{bidder_id: a}, %{bidder_id: b}] = bid_rows(auction.id)
      assert {a, b} == {ctx.ana.id, ctx.ben.id}

      # ...and the scoping survives a rebuild from the log.
      old = kill(auction.id)
      wait_for_restart(auction.id, old)
      assert {:ok, %{duplicate: true}} = Auctions.place_bid(auction.id, ctx.ben, 2_000, "shared")
      assert {:ok, %{duplicate: true}} = Auctions.place_bid(auction.id, ctx.ana, 5_000, "shared")
      assert length(bid_rows(auction.id)) == 2
    end

    test "the database scopes the unique index to the bidder", ctx do
      auction = auction_fixture(ctx.seller)
      {:ok, _} = Auctions.place_bid(auction.id, ctx.ana, 5_000, "shared")
      {:ok, _} = Auctions.place_bid(auction.id, ctx.ben, 2_000, "shared")

      assert_raise Ecto.ConstraintError,
                   ~r/bids_auction_id_bidder_id_idempotency_key_index/,
                   fn ->
                     Repo.insert!(%Bid{
                       auction_id: auction.id,
                       bidder_id: ctx.ana.id,
                       leader_after_id: ctx.ana.id,
                       seq: 3,
                       max_amount: 9_000,
                       idempotency_key: "shared",
                       outcome: :raised,
                       price_after: 2_100,
                       ends_at_after: auction.ends_at,
                       placed_at: DateTime.utc_now()
                     })
                   end
    end

    test "malformed keys are refused before reaching the process or the database", ctx do
      auction = auction_fixture(ctx.seller)
      pid = Runtime.whereis(auction.id)

      for bad <- [123, :key, %{"a" => 1}, ["k"], "", String.duplicate("k", 65), "bad key!"] do
        assert {:error, :invalid_key} = Auctions.place_bid(auction.id, ctx.ana, 5_000, bad)
      end

      assert bid_rows(auction.id) == []
      assert Runtime.whereis(auction.id) == pid
      assert Process.alive?(pid)
    end

    test "the process also guards itself when called directly with a bad key", ctx do
      auction = auction_fixture(ctx.seller)
      pid = Runtime.whereis(auction.id)
      bidder = %{id: ctx.ana.id, name: "Ana"}

      for bad <- [123, String.duplicate("k", 10_000)] do
        assert {:error, :invalid_key} = GenServer.call(pid, {:place_bid, bidder, 5_000, bad})
      end

      assert Process.alive?(pid)
      assert Runtime.whereis(auction.id) == pid
      assert {:ok, _} = Auctions.place_bid(auction.id, ctx.ana, 5_000, "fine")
    end
  end

  describe "crash recovery" do
    test "a killed process comes back with the same state, rebuilt from the log", ctx do
      auction = auction_fixture(ctx.seller, reserve_price: 3_000)
      {:ok, _} = Auctions.place_bid(auction.id, ctx.ana, 5_000)
      {:ok, _} = Auctions.place_bid(auction.id, ctx.ben, 4_000)
      {:ok, before} = Auctions.snapshot(auction.id)

      old = kill(auction.id)
      new = wait_for_restart(auction.id, old)
      assert new != old

      assert {:ok, ^before} = Auctions.snapshot(auction.id)

      assert {:ok, %{outcome: :leading, snapshot: snap}} =
               Auctions.place_bid(auction.id, ctx.ben, 6_000)

      assert snap.price == 5_100
      assert [%{seq: 1}, %{seq: 2}, %{seq: 3}] = bid_rows(auction.id)
    end

    test "emits a rebuilt event with the number of replayed bids", ctx do
      auction = auction_fixture(ctx.seller)
      {:ok, _} = Auctions.place_bid(auction.id, ctx.ana, 5_000)
      {:ok, _} = Auctions.place_bid(auction.id, ctx.ben, 2_000)

      ref = :telemetry_test.attach_event_handlers(self(), [[:gavel, :auction, :rebuilt]])
      old = kill(auction.id)
      wait_for_restart(auction.id, old)

      assert_receive {[:gavel, :auction, :rebuilt], ^ref, %{bids: 2, duration: d},
                      %{auction_id: id}}
                     when id == auction.id and d >= 0
    end

    test "a crash in the middle of a stream of concurrent bids loses and duplicates nothing",
         ctx do
      auction = auction_fixture(ctx.seller)
      bidders = for i <- 1..12, do: bidder_fixture("Racer #{i}")

      # Every bidder retries with the same key until acknowledged, as a client would.
      work = fn {bidder, i} ->
        key = "race-#{i}"
        amount = 1_000 + i * 150
        retry_until_acknowledged(auction.id, bidder, amount, key)
      end

      killer =
        Task.async(fn ->
          Process.sleep(15)
          if pid = Runtime.whereis(auction.id), do: Process.exit(pid, :kill)
        end)

      results =
        bidders
        |> Enum.with_index(1)
        |> Task.async_stream(work, max_concurrency: 12, timeout: 15_000)
        |> Enum.map(fn {:ok, result} -> result end)

      Task.await(killer)

      accepted = for {:accepted, key} <- results, do: key
      assert accepted != []

      rows = bid_rows(auction.id)
      assert Enum.map(rows, & &1.seq) == Enum.to_list(1..length(rows)//1)
      assert rows |> Enum.map(& &1.idempotency_key) |> Enum.sort() == Enum.sort(accepted)

      assert_projection_matches_replay(auction.id)
    end

    test "a stale writer is told about the conflict and the process rebuilds itself", ctx do
      auction = auction_fixture(ctx.seller)
      {:ok, _} = Auctions.place_bid(auction.id, ctx.ana, 2_000)
      old = Runtime.whereis(auction.id)

      # Someone else appends seq 2 behind the process's back.
      Repo.insert!(%Bid{
        auction_id: auction.id,
        bidder_id: ctx.ben.id,
        leader_after_id: ctx.ben.id,
        seq: 2,
        max_amount: 3_000,
        outcome: :leading,
        price_after: 2_100,
        ends_at_after: auction.ends_at,
        placed_at: DateTime.utc_now()
      })

      assert {:error, :log_conflict} = Auctions.place_bid(auction.id, ctx.ana, 2_500)

      wait_for_restart(auction.id, old)
      assert {:ok, snap} = Auctions.snapshot(auction.id)
      assert snap.leader.id == ctx.ben.id
      assert snap.bid_count == 2

      assert {:ok, %{outcome: :leading}} = Auctions.place_bid(auction.id, ctx.ana, 4_000)
      assert [1, 2, 3] = Enum.map(bid_rows(auction.id), & &1.seq)
    end

    test "a log with a sequence gap refuses to start and is logged", ctx do
      import ExUnit.CaptureLog

      auction = auction_fixture(ctx.seller)
      {:ok, _} = Auctions.place_bid(auction.id, ctx.ana, 2_000)
      kill_without_restart(auction.id)

      # Corrupt the log the way only a bypassed constraint could: seq 3 after seq 1.
      Repo.query!("ALTER TABLE bids DISABLE TRIGGER bids_contiguous_seq")

      Repo.insert!(%Bid{
        auction_id: auction.id,
        bidder_id: ctx.ben.id,
        leader_after_id: ctx.ben.id,
        seq: 3,
        max_amount: 5_000,
        outcome: :leading,
        price_after: 2_100,
        ends_at_after: auction.ends_at,
        placed_at: DateTime.utc_now()
      })

      ref = :telemetry_test.attach_event_handlers(self(), [[:gavel, :auction, :unrecoverable]])

      log =
        capture_log(fn ->
          assert Recovery.run() == 1
          eventually(fn -> Runtime.whereis(auction.id) == nil end)
        end)

      assert log =~ "cannot be rebuilt"
      assert log =~ "unexpected_seq, 3"

      assert_receive {[:gavel, :auction, :unrecoverable], ^ref, _,
                      %{reason: {:unreplayable, 2, {:unexpected_seq, 3}}}}

      assert {:error, :unavailable} = Auctions.place_bid(auction.id, ctx.ana, 9_000)
    end

    test "a log that cannot be replayed stops the process instead of crash-looping", ctx do
      auction = auction_fixture(ctx.seller)
      Auctions.place_bid(auction.id, ctx.ana, 2_000)
      kill_without_restart(auction.id)

      # A bid below the starting price could never have been accepted.
      Repo.insert!(%Bid{
        auction_id: auction.id,
        bidder_id: ctx.ben.id,
        leader_after_id: ctx.ben.id,
        seq: 2,
        max_amount: 5,
        outcome: :outbid,
        price_after: 1_000,
        ends_at_after: auction.ends_at,
        placed_at: DateTime.utc_now()
      })

      ref = :telemetry_test.attach_event_handlers(self(), [[:gavel, :auction, :unrecoverable]])
      assert {:ok, pid} = Runtime.ensure_started(auction.id)
      mon = Process.monitor(pid)

      assert_receive {:DOWN, ^mon, _, _, :normal}

      assert_receive {[:gavel, :auction, :unrecoverable], ^ref, _, %{auction_id: id}}
                     when id == auction.id

      assert {:error, :unavailable} = Auctions.place_bid(auction.id, ctx.ana, 9_000)
      assert Runtime.whereis(auction.id) == nil
    end
  end

  describe "closing" do
    test "sells to the leader when the clock runs out and then stops the process", ctx do
      auction = stored_auction_fixture(ctx.seller, 900)
      {:ok, _} = Runtime.ensure_started(auction.id)
      Events.subscribe(auction.id)

      {:ok, _} = Auctions.place_bid(auction.id, ctx.ana, 5_000)
      {:ok, _} = Auctions.place_bid(auction.id, ctx.ben, 2_000)
      pid = Runtime.whereis(auction.id)
      mon = Process.monitor(pid)

      assert_receive {:auction_closed, snapshot}, 2_000
      assert snapshot.status == :sold
      assert snapshot.leader.id == ctx.ana.id
      assert_receive {:DOWN, ^mon, _, _, :normal}

      row = Repo.get!(Auction, auction.id)
      assert row.status == :sold
      assert row.winner_id == ctx.ana.id
      assert row.final_price == 2_100
      assert row.closed_at

      assert {:error, :auction_closed} = Auctions.place_bid(auction.id, ctx.ben, 9_000)
      assert {:ok, %{status: :sold, price: 2_100}} = Auctions.snapshot(auction.id)
      refute Auctions.running?(auction.id)
    end

    test "closes unsold when the reserve is not met", ctx do
      auction = stored_auction_fixture(ctx.seller, 900, %{reserve_price: 50_000})
      {:ok, _} = Runtime.ensure_started(auction.id)
      Events.subscribe(auction.id)
      {:ok, _} = Auctions.place_bid(auction.id, ctx.ana, 5_000)

      assert_receive {:auction_closed, %{status: :unsold}}, 2_000
      row = Repo.get!(Auction, auction.id)
      assert row.status == :unsold
      assert row.winner_id == nil
      assert row.final_price == nil
    end

    test "closes unsold when nobody bid", ctx do
      auction = stored_auction_fixture(ctx.seller, 200)
      {:ok, _} = Runtime.ensure_started(auction.id)
      Events.subscribe(auction.id)

      assert_receive {:auction_closed, %{status: :unsold, bid_count: 0}}, 2_000
    end

    test "emits a closed telemetry event", ctx do
      auction = stored_auction_fixture(ctx.seller, 200)
      ref = :telemetry_test.attach_event_handlers(self(), [[:gavel, :auction, :closed]])
      {:ok, _} = Runtime.ensure_started(auction.id)

      assert_receive {[:gavel, :auction, :closed], ^ref, %{count: 1}, %{status: :unsold}}, 2_000
    end

    test "an anti-snipe bid moves the closing time, and the timer follows", ctx do
      auction =
        stored_auction_fixture(ctx.seller, 800, %{snipe_window_seconds: 5, extension_seconds: 2})

      {:ok, _} = Runtime.ensure_started(auction.id)
      Events.subscribe(auction.id)

      {:ok, %{snapshot: snap}} = Auctions.place_bid(auction.id, ctx.ana, 2_000)
      assert DateTime.compare(snap.ends_at, auction.ends_at) == :gt

      # The original end passes; the auction must still be open.
      Process.sleep(1_000)
      refute_received {:auction_closed, _}
      assert {:ok, %{status: :open}} = Auctions.snapshot(auction.id)

      assert_receive {:auction_closed, %{status: :sold}}, 5_000
    end

    test "a bid in the gap between the end time and the close timer is refused", ctx do
      auction = stored_auction_fixture(ctx.seller, 150)
      {:ok, _} = Runtime.ensure_started(auction.id)
      Process.sleep(160)

      result = Auctions.place_bid(auction.id, ctx.ana, 5_000)
      assert result == {:error, :auction_closed}
      assert bid_rows(auction.id) == []
    end
  end

  describe "concurrency" do
    test "many simultaneous bidders are serialised into one gap-free log", ctx do
      auction = auction_fixture(ctx.seller, min_increment: 1, starting_price: 100)
      bidders = for i <- 1..40, do: {bidder_fixture("Bidder #{i}"), 100 + rem(i * 37, 900)}

      results =
        bidders
        |> Task.async_stream(
          fn {bidder, amount} -> Auctions.place_bid(auction.id, bidder, amount) end,
          max_concurrency: 40,
          timeout: 15_000
        )
        |> Enum.map(fn {:ok, r} -> r end)

      accepted = Enum.count(results, &match?({:ok, _}, &1))
      assert accepted > 0

      rows = bid_rows(auction.id)
      assert length(rows) == accepted
      assert Enum.map(rows, & &1.seq) == Enum.to_list(1..accepted)

      {:ok, snap} = Auctions.snapshot(auction.id)
      best = rows |> Enum.map(& &1.max_amount) |> Enum.max()
      assert Repo.get!(Auction, auction.id).bid_count == accepted
      assert snap.bid_count == accepted
      assert snap.price <= best

      assert_projection_matches_replay(auction.id)
    end

    test "two bidders racing with the same maximum: exactly one wins, deterministically", ctx do
      auction = auction_fixture(ctx.seller)

      [a, b] =
        [ctx.ana, ctx.ben]
        |> Task.async_stream(&Auctions.place_bid(auction.id, &1, 5_000), max_concurrency: 2)
        |> Enum.map(fn {:ok, r} -> r end)

      outcomes = Enum.sort([elem(a, 1).outcome, elem(b, 1).outcome])
      assert outcomes == [:leading, :outbid]
      {:ok, snap} = Auctions.snapshot(auction.id)
      first = hd(bid_rows(auction.id))
      assert snap.leader.id == first.bidder_id
    end

    test "the same key sent concurrently is applied exactly once", ctx do
      auction = auction_fixture(ctx.seller)

      results =
        1..10
        |> Task.async_stream(fn _ -> Auctions.place_bid(auction.id, ctx.ana, 5_000, "same") end,
          max_concurrency: 10
        )
        |> Enum.map(fn {:ok, {:ok, r}} -> r.duplicate end)

      assert Enum.count(results, &(&1 == false)) == 1
      assert [_] = bid_rows(auction.id)
    end
  end

  describe "telemetry" do
    test "bids and rejections are counted", ctx do
      auction = auction_fixture(ctx.seller)

      ref =
        :telemetry_test.attach_event_handlers(self(), [
          [:gavel, :auction, :bid],
          [:gavel, :auction, :rejected]
        ])

      {:ok, _} = Auctions.place_bid(auction.id, ctx.ana, 5_000)
      {:error, _} = Auctions.place_bid(auction.id, ctx.ben, 1)

      assert_receive {[:gavel, :auction, :bid], ^ref, %{count: 1, price: 1_000},
                      %{outcome: :leading, extended: false}}

      assert_receive {[:gavel, :auction, :rejected], ^ref, %{count: 1}, %{reason: :bid_too_low}}
    end

    test "the periodic measurement reports running auctions", ctx do
      auction_fixture(ctx.seller)
      ref = :telemetry_test.attach_event_handlers(self(), [[:gavel, :auctions, :running]])
      Telemetry.dispatch_running()
      assert_receive {[:gavel, :auctions, :running], ^ref, %{count: n}, _} when n >= 1
    end
  end

  defp retry_until_acknowledged(auction_id, bidder, amount, key, attempts \\ 50) do
    case Auctions.place_bid(auction_id, bidder, amount, key) do
      {:error, :unavailable} when attempts > 0 ->
        Process.sleep(5)
        retry_until_acknowledged(auction_id, bidder, amount, key, attempts - 1)

      {:ok, _} ->
        {:accepted, key}

      {:error, {:bid_too_low, _}} ->
        # Another bidder's bid raised the price past this one: a legitimate answer.
        {:rejected, key}
    end
  end

  defp kill_without_restart(auction_id) do
    pid = Runtime.whereis(auction_id)
    ref = Process.monitor(pid)
    :ok = DynamicSupervisor.terminate_child(Runtime.supervisor(), pid)
    assert_receive {:DOWN, ^ref, _, _, _}
  end

  # The projection columns on the auction row must equal what replaying the log gives.
  defp assert_projection_matches_replay(auction_id) do
    {:ok, %State{} = replayed} = Store.load(auction_id)
    row = Repo.get!(Auction, auction_id)

    assert row.current_price == replayed.price
    assert row.leader_id == (replayed.leader && replayed.leader.id)
    assert row.bid_count == replayed.bid_count
    assert row.ends_at == replayed.ends_at

    {:ok, live} = Auctions.snapshot(auction_id)
    assert live.price == replayed.price
    assert live.leader == replayed.leader
  end
end
