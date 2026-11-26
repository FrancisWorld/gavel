defmodule GavelWeb.AuctionLive.Index do
  use GavelWeb, :live_view

  import GavelWeb.AuctionComponents

  alias Gavel.Auctions
  alias Gavel.Auctions.{Events, Snapshot}

  # Bids can arrive in bursts; coalesce list refreshes into one query per window.
  @refresh_ms 300

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: Events.subscribe_lobby()

    {:ok,
     socket
     |> assign(page_title: "Auctions", tab: :open, refresh_scheduled: false)
     |> load_auctions()}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    tab = if params["tab"] == "closed", do: :closed, else: :open
    {:noreply, socket |> assign(:tab, tab) |> load_auctions()}
  end

  @impl true
  def handle_info({:auction_changed, _snapshot}, %{assigns: %{refresh_scheduled: true}} = socket),
    do: {:noreply, socket}

  def handle_info({:auction_changed, _snapshot}, socket) do
    Process.send_after(self(), :refresh, @refresh_ms)
    {:noreply, assign(socket, :refresh_scheduled, true)}
  end

  def handle_info(:refresh, socket) do
    {:noreply, socket |> assign(:refresh_scheduled, false) |> load_auctions()}
  end

  defp load_auctions(%{assigns: %{tab: tab}} = socket) do
    auctions =
      tab
      |> Auctions.list_auctions()
      |> Enum.map(&{&1, Snapshot.from_auction(&1)})

    assign(socket, auctions: auctions, now: DateTime.utc_now())
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_bidder={@current_bidder}>
      <section class="hero">
        <p class="eyebrow">Live bidding</p>
        <h1 class="display">Every bid, as it happens.</h1>
        <p class="lede">
          Bid with a maximum and let the proxy do the work. Late bids extend the clock, so
          nobody gets sniped in the last second.
        </p>
      </section>

      <div class="tabs" role="tablist" aria-label="Auction status">
        <.link
          patch={~p"/"}
          role="tab"
          aria-selected={to_string(@tab == :open)}
          class={["tab", @tab == :open && "tab--active"]}
        >
          Open
        </.link>
        <.link
          patch={~p"/?tab=closed"}
          role="tab"
          aria-selected={to_string(@tab == :closed)}
          class={["tab", @tab == :closed && "tab--active"]}
        >
          Closed
        </.link>
      </div>

      <ul id="auction-list" class="cards" aria-label={"#{@tab} auctions"}>
        <li :for={{auction, snap} <- @auctions} id={"auction-#{auction.id}"} class="card">
          <div class="card__top">
            <.status_badge status={snap.status} reserve={snap.reserve} />
          </div>
          <h2 class="card__title">
            <.link navigate={~p"/auctions/#{auction.id}"} class="card__link">{auction.title}</.link>
          </h2>
          <p class="card__seller">by {auction.seller.name}</p>
          <dl class="card__stats">
            <div>
              <dt>{if snap.price, do: "Current bid", else: "Starting at"}</dt>
              <dd><.price snapshot={snap} /></dd>
            </div>
            <div>
              <dt>Bids</dt>
              <dd class="num">{snap.bid_count}</dd>
            </div>
            <div :if={snap.status == :open}>
              <dt>Time left</dt>
              <dd><.countdown id={"cd-#{auction.id}"} ends_at={snap.ends_at} now={@now} /></dd>
            </div>
            <div :if={snap.status == :sold}>
              <dt>Won by</dt>
              <dd>{snap.leader && snap.leader.name}</dd>
            </div>
          </dl>
        </li>
      </ul>

      <div :if={@auctions == []} class="empty">
        <p :if={@tab == :open}>
          Nothing is on the block right now.
          <.link navigate={~p"/auctions/new"}>List the first item.</.link>
        </p>
        <p :if={@tab == :closed}>No auction has closed yet.</p>
      </div>
    </Layouts.app>
    """
  end
end
