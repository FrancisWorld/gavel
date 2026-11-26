defmodule GavelWeb.Layouts do
  @moduledoc "Page chrome shared by every screen."
  use GavelWeb, :html

  embed_templates "layouts/*"

  attr :flash, :map, required: true
  attr :current_bidder, :map, default: nil
  slot :inner_block, required: true

  def app(assigns) do
    ~H"""
    <header class="site-header">
      <div class="wrap site-header__inner">
        <.link navigate={~p"/"} class="brand" aria-label="Gavel, home">
          <span class="brand__mark" aria-hidden="true">
            <svg viewBox="0 0 32 32" width="28" height="28" focusable="false">
              <rect x="4" y="21" width="24" height="5" rx="2" fill="currentColor" />
              <path d="M9 6l8-3 6 6-8 3z" fill="currentColor" />
              <path d="M16 14l7 7" stroke="currentColor" stroke-width="3" stroke-linecap="round" />
            </svg>
          </span>
          <span class="brand__name">Gavel</span>
        </.link>
        <nav class="site-nav" aria-label="Main">
          <.link navigate={~p"/"} class="site-nav__link">Auctions</.link>
          <.link navigate={~p"/auctions/new"} class="site-nav__link">Sell</.link>
          <%= if @current_bidder do %>
            <span class="site-nav__who">
              <span class="visually-hidden">Signed in as</span>
              {@current_bidder.name}
            </span>
            <.link href={~p"/leave"} method="delete" class="site-nav__link">Leave</.link>
          <% else %>
            <.link href={~p"/join"} class="btn btn--small">Pick a name</.link>
          <% end %>
        </nav>
      </div>
    </header>

    <main id="main" class="wrap main" tabindex="-1">
      <.flash_group flash={@flash} />
      {render_slot(@inner_block)}
    </main>

    <footer class="site-footer">
      <div class="wrap">
        Gavel is a portfolio project. Bids here are not binding and no money moves.
      </div>
    </footer>
    """
  end
end
