defmodule Gavel.Auctions.Server do
  @moduledoc """
  The process that owns one open auction.

  Every bid for an auction goes through this process's mailbox, so bids are applied
  one at a time in arrival order with no locks. The rules live in
  `Gavel.Auctions.Engine`; this module adds time (the closing timer), persistence
  and fan-out.

  ## Failure model

  The database is the source of truth. A bid is persisted *before* the in-memory
  state advances and before the caller is answered: if the write fails, nothing
  changed. If the process crashes at any point it is restarted by its supervisor
  and rebuilds itself by replaying the bid log, so the worst case is an unanswered
  call (the client retries with the same idempotency key), never a lost or doubled
  bid. A process whose log cannot be replayed stops instead of crash-looping, so one
  corrupt auction cannot exhaust the supervisor's restart budget.
  """

  use GenServer, restart: :transient

  require Logger

  alias Gavel.Auctions.{Engine, Entry, Events, Runtime, Snapshot, State, Store, Telemetry}

  # Timers longer than this are re-armed in steps; keeps us far from the VM's
  # maximum timer value and cheap to reason about.
  @max_timer_ms :timer.hours(1)

  def start_link(auction_id) do
    GenServer.start_link(__MODULE__, auction_id, name: Runtime.via(auction_id))
  end

  def child_spec(auction_id) do
    %{
      id: {__MODULE__, auction_id},
      start: {__MODULE__, :start_link, [auction_id]},
      restart: :transient
    }
  end

  @impl true
  def init(auction_id) do
    {:ok, %{auction_id: auction_id, state: nil, timer: nil}, {:continue, :load}}
  end

  @impl true
  def handle_continue(:load, %{auction_id: auction_id} = server) do
    started = System.monotonic_time()

    case Store.load(auction_id) do
      {:ok, %State{status: :open} = state} ->
        Telemetry.rebuilt(auction_id, state.bid_count, System.monotonic_time() - started)
        {:noreply, arm_timer(%{server | state: state})}

      {:ok, %State{}} ->
        {:stop, :normal, server}

      {:error, :not_found} ->
        {:stop, :normal, server}

      {:error, reason} ->
        Logger.error("auction #{auction_id} cannot be rebuilt: #{inspect(reason)}")
        Telemetry.unrecoverable(auction_id, reason)
        {:stop, :normal, server}
    end
  end

  @impl true
  def handle_call(:snapshot, _from, %{state: state} = server) do
    {:reply, Snapshot.from_state(state), server}
  end

  def handle_call({:place_bid, bidder, max, key}, _from, %{state: state} = server) do
    now = DateTime.utc_now()

    case Engine.place_bid(state, bidder, max, key, now) do
      {:ok, new_state, placement} ->
        persist_and_publish(server, new_state, placement)

      {:duplicate, outcome} ->
        reply = %{outcome: outcome, snapshot: Snapshot.from_state(state), duplicate: true}
        {:reply, {:ok, reply}, server}

      {:error, reason} = error ->
        Telemetry.rejected(state.auction_id, reason)
        {:reply, error, server}
    end
  end

  @impl true
  def handle_info(:check_close, %{state: state} = server) do
    now = DateTime.utc_now()

    case Engine.close(state, now) do
      :not_due ->
        {:noreply, arm_timer(server)}

      {:closed, closed_state, result} ->
        :ok = Store.close(state.auction_id, result, now)
        Telemetry.closed(state.auction_id, result)
        Events.closed(Snapshot.from_state(closed_state))
        {:stop, :normal, %{server | state: closed_state}}
    end
  end

  def handle_info(_message, server), do: {:noreply, server}

  defp persist_and_publish(%{state: old_state} = server, new_state, placement) do
    case Store.append(old_state.auction_id, placement) do
      :ok ->
        snapshot = Snapshot.from_state(new_state)
        Telemetry.bid(old_state.auction_id, placement)
        Events.bid_placed(snapshot, Entry.from_placement(placement))

        reply = %{outcome: placement.outcome, snapshot: snapshot, duplicate: false}
        {:reply, {:ok, reply}, arm_timer(%{server | state: new_state})}

      {:error, :log_conflict} = error ->
        # Someone else appended to this auction's log; our view is stale. Reply,
        # then stop abnormally so the supervisor rebuilds us from the log.
        Telemetry.rejected(old_state.auction_id, :log_conflict)
        {:stop, :log_diverged, error, server}

      {:error, reason} = error ->
        Telemetry.rejected(old_state.auction_id, reason)
        {:reply, error, server}
    end
  end

  defp arm_timer(%{state: %State{ends_at: ends_at}, timer: timer} = server) do
    if timer, do: Process.cancel_timer(timer)
    remaining = DateTime.diff(ends_at, DateTime.utc_now(), :millisecond)
    delay = remaining |> max(0) |> Kernel.+(1) |> min(@max_timer_ms)
    %{server | timer: Process.send_after(self(), :check_close, delay)}
  end
end
