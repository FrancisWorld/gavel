defmodule GavelWeb.AuctionLive.Show do
  use GavelWeb, :live_view

  import GavelWeb.AuctionComponents

  alias Gavel.Auctions
  alias Gavel.Auctions.{Events, Snapshot}
  alias Gavel.Money
  alias GavelWeb.Presence

  @history_limit 50

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    with %Auctions.Auction{} = auction <- Auctions.get_auction(id),
         {:ok, snapshot} <- Auctions.snapshot(auction.id) do
      {:ok, setup(socket, auction, snapshot)}
    else
      _ ->
        {:ok,
         socket
         |> put_flash(:error, "That auction does not exist.")
         |> push_navigate(to: ~p"/")}
    end
  end

  defp setup(socket, auction, snapshot) do
    bidder = socket.assigns.current_bidder

    if connected?(socket) do
      Events.subscribe(auction.id)
      Presence.watch(auction.id, Ecto.UUID.generate(), %{name: bidder && bidder.name})
    end

    socket
    |> assign(
      page_title: auction.title,
      auction: auction,
      snapshot: snapshot,
      my_max: my_max(auction.id, bidder),
      bid_key: Ecto.UUID.generate(),
      feedback: nil,
      watchers: Presence.watchers(auction.id),
      now: DateTime.utc_now()
    )
    |> assign_bid_form()
    |> stream(:bids, Auctions.list_bids(auction.id, @history_limit), dom_id: &"bid-#{&1.seq}")
  end

  @impl true
  def handle_event("place_bid", %{"bid" => %{"amount" => amount, "key" => key}}, socket) do
    %{current_bidder: bidder, auction: auction} = socket.assigns

    cond do
      is_nil(bidder) ->
        {:noreply, feedback(socket, :error, "Pick a name before you bid.")}

      Money.parse(amount) == :error ->
        {:noreply, feedback(socket, :error, "Enter an amount like 25.00.")}

      true ->
        {:ok, cents} = Money.parse(amount)
        {:noreply, submit_bid(socket, auction.id, bidder, cents, key)}
    end
  end

  def handle_event("place_bid", _params, socket) do
    {:noreply, feedback(socket, :error, "Enter an amount like 25.00.")}
  end

  defp submit_bid(socket, auction_id, bidder, cents, key) do
    case Auctions.place_bid(auction_id, bidder, cents, key) do
      {:ok, %{outcome: outcome, snapshot: snapshot}} ->
        socket
        |> assign(snapshot: snapshot, bid_key: Ecto.UUID.generate())
        |> assign(:my_max, my_max(auction_id, bidder))
        |> assign_bid_form()
        |> feedback(:ok, success_message(outcome, snapshot, cents))

      {:error, reason} ->
        feedback(socket, :error, error_message(reason))
    end
  end

  @impl true
  def handle_info({:bid_placed, snapshot, entry}, socket) do
    me = socket.assigns.current_bidder
    previous = socket.assigns.snapshot

    socket =
      socket
      |> assign(snapshot: snapshot, now: DateTime.utc_now())
      |> stream_insert(:bids, entry, at: 0, limit: @history_limit)
      |> assign(:my_max, my_max(snapshot.auction_id, me))

    {:noreply, maybe_notify_outbid(socket, previous, snapshot, me)}
  end

  def handle_info({:auction_closed, snapshot}, socket) do
    auction = Auctions.get_auction(snapshot.auction_id)

    {:noreply,
     socket
     |> assign(snapshot: snapshot, auction: auction, now: DateTime.utc_now())
     |> feedback(:info, closing_message(snapshot))}
  end

  def handle_info(%Phoenix.Socket.Broadcast{event: "presence_diff"}, socket) do
    {:noreply, assign(socket, :watchers, Presence.watchers(socket.assigns.auction.id))}
  end

  defp maybe_notify_outbid(socket, previous, snapshot, %{id: me}) do
    if leader_id(previous) == me and leader_id(snapshot) != me do
      feedback(
        socket,
        :error,
        "You have been outbid. The price is now #{Money.format(snapshot.price)}."
      )
    else
      socket
    end
  end

  defp maybe_notify_outbid(socket, _previous, _snapshot, nil), do: socket

  defp leader_id(%Snapshot{leader: %{id: id}}), do: id
  defp leader_id(_), do: nil

  defp my_max(_auction_id, nil), do: nil
  defp my_max(auction_id, bidder), do: Auctions.highest_max(auction_id, bidder.id)

  defp assign_bid_form(socket) do
    assign(
      socket,
      :bid_form,
      to_form(%{"amount" => "", "key" => socket.assigns.bid_key}, as: :bid)
    )
  end

  defp feedback(socket, kind, message), do: assign(socket, :feedback, {kind, message})

  defp success_message(:leading, snapshot, cents),
    do:
      "You are the highest bidder at #{Money.format(snapshot.price)}. " <>
        "Your maximum of #{Money.format(cents)} stays hidden and is only used if someone bids against you."

  defp success_message(:raised, snapshot, cents),
    do:
      "Maximum raised to #{Money.format(cents)}. The price stays at #{Money.format(snapshot.price)}."

  defp success_message(:outbid, snapshot, _cents),
    do:
      "Not enough: the leader's hidden maximum is higher. The price is now #{Money.format(snapshot.price)}."

  defp error_message({:bid_too_low, minimum}), do: "Bid at least #{Money.format(minimum)}."
  defp error_message(:auction_closed), do: "This auction has ended."
  defp error_message(:seller_cannot_bid), do: "You cannot bid on your own auction."
  defp error_message(:invalid_key), do: "That form is out of date. Reload the page and try again."
  defp error_message(:invalid_amount), do: "That amount is not accepted."
  defp error_message(:not_found), do: "That auction does not exist."
  defp error_message(_), do: "The bid could not be placed. Please try again."

  defp closing_message(%Snapshot{status: :sold, leader: leader, price: price}),
    do: "Sold to #{leader.name} for #{Money.format(price)}."

  defp closing_message(%Snapshot{}), do: "The auction ended without a sale."

  defp can_bid?(bidder, %Snapshot{status: :open, seller_id: seller_id}),
    do: bidder != nil and bidder.id != seller_id

  defp can_bid?(_bidder, _snapshot), do: false

  defp min_hint(%Snapshot{} = snapshot, bidder, my_max) do
    case Snapshot.min_bid_for(snapshot, bidder && bidder.id, my_max) do
      nil -> nil
      min -> "Minimum #{Money.format(min)}"
    end
  end

  defp outcome_label(:leading), do: "took the lead"
  defp outcome_label(:raised), do: "raised their maximum"
  defp outcome_label(:outbid), do: "bid and was outbid by a proxy"

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_bidder={@current_bidder}>
      <nav aria-label="Breadcrumb" class="crumbs">
        <.link navigate={~p"/"}>&larr; All auctions</.link>
      </nav>

      <div class="show">
        <article class="show__main">
          <div class="show__badges">
            <.status_badge status={@snapshot.status} reserve={@snapshot.reserve} />
          </div>
          <h1 class="display">{@auction.title}</h1>
          <p class="card__seller">Listed by {@auction.seller.name}</p>
          <p :if={@auction.description != ""} class="description">{@auction.description}</p>

          <section class="board" aria-labelledby="board-title">
            <h2 id="board-title" class="visually-hidden">Current status</h2>
            <div id="status" class="board__live" role="status" aria-live="polite" aria-atomic="true">
              <p class="board__label">
                {if @snapshot.price, do: "Current bid", else: "Starting price"}
              </p>
              <p class="board__price"><.price snapshot={@snapshot} /></p>
              <p class="board__meta">
                <span :if={@snapshot.leader}>
                  Leading: <strong>{@snapshot.leader.name}</strong>
                  <span :if={@current_bidder && @snapshot.leader.id == @current_bidder.id}>
                    (you)
                  </span>
                </span>
                <span :if={!@snapshot.leader && @snapshot.status == :open}>No bids yet</span>
                <span class="sep" aria-hidden="true">·</span>
                <span>{@snapshot.bid_count} bids</span>
              </p>
              <p :if={@snapshot.status != :open} class="board__result">
                {closing_message(@snapshot)}
              </p>
            </div>

            <div :if={@snapshot.status == :open} class="board__clock">
              <p class="board__label">Time left</p>
              <p class="board__time">
                <.countdown id="countdown" ends_at={@snapshot.ends_at} now={@now} />
              </p>
              <p class="board__note">
                A bid in the last {@auction.snipe_window_seconds}s extends the auction.
              </p>
            </div>
          </section>

          <section
            :if={can_bid?(@current_bidder, @snapshot)}
            class="bid-box"
            aria-labelledby="bid-title"
          >
            <h2 id="bid-title" class="h3">Place a bid</h2>
            <p :if={@my_max} class="muted">
              Your highest maximum so far: <strong>{Money.format(@my_max)}</strong>
            </p>
            <.form for={@bid_form} id="bid-form" phx-submit="place_bid" class="bid-form">
              <.input field={@bid_form[:key]} type="hidden" />
              <.input
                field={@bid_form[:amount]}
                label="Your maximum bid"
                prefix="$"
                inputmode="decimal"
                autocomplete="off"
                placeholder="0.00"
                hint={min_hint(@snapshot, @current_bidder, @my_max)}
                required
              />
              <.button type="submit" phx-disable-with="Bidding...">Place bid</.button>
            </.form>
          </section>

          <section
            :if={@snapshot.status == :open && !@current_bidder}
            class="bid-box"
            id="join-prompt"
          >
            <h2 class="h3">Want to bid?</h2>
            <p class="muted">Pick a display name first. It takes five seconds.</p>
            <.link href={~p"/join?return_to=#{~p"/auctions/#{@auction.id}"}"} class="btn btn--primary">
              Pick a name
            </.link>
          </section>

          <p
            :if={
              @snapshot.status == :open && @current_bidder &&
                @current_bidder.id == @snapshot.seller_id
            }
            class="muted"
            id="seller-note"
          >
            This is your auction, so you cannot bid on it.
          </p>

          <div id="feedback" class="feedback-slot" role="status" aria-live="polite">
            <p :if={@feedback} class={["feedback", "feedback--#{elem(@feedback, 0)}"]}>
              {elem(@feedback, 1)}
            </p>
          </div>
        </article>

        <aside class="show__side" aria-label="Bid history">
          <p id="watchers" class="watchers">
            <span class="dot" aria-hidden="true"></span>
            {watching_label(@watchers.count)}
          </p>
          <h2 class="h3">Bid history</h2>
          <ol id="bids" phx-update="stream" class="history">
            <li :for={{dom_id, entry} <- @streams.bids} id={dom_id} class="history__row">
              <div>
                <p class="history__who">
                  <strong>{entry.bidder.name}</strong>
                  <span :if={@current_bidder && entry.bidder.id == @current_bidder.id}>(you)</span>
                  {outcome_label(entry.outcome)}
                </p>
                <p :if={entry.extended} class="history__note">Time extended</p>
              </div>
              <p class="history__price">{Money.format(entry.price_after)}</p>
            </li>
          </ol>
          <p :if={@snapshot.bid_count == 0} class="muted">No bids yet. Be the first.</p>
        </aside>
      </div>
    </Layouts.app>
    """
  end

  defp watching_label(1), do: "1 person watching"
  defp watching_label(n), do: "#{n} people watching"
end
