defmodule GavelWeb.AuctionLive.New do
  use GavelWeb, :live_view

  alias Gavel.Auctions.Form

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(:page_title, "Sell an item")
     |> assign(:form, to_form(Form.changeset(%{}), as: :auction))}
  end

  @impl true
  def handle_event("validate", %{"auction" => params}, socket) do
    changeset = %{Form.changeset(params) | action: :validate}
    {:noreply, assign(socket, :form, to_form(changeset, as: :auction))}
  end

  def handle_event("save", %{"auction" => params}, socket) do
    case Form.create(socket.assigns.current_bidder, params) do
      {:ok, auction} ->
        {:noreply,
         socket
         |> put_flash(:info, "Your auction is live.")
         |> push_navigate(to: ~p"/auctions/#{auction.id}")}

      {:error, changeset} ->
        {:noreply, assign(socket, :form, to_form(changeset, as: :auction))}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_bidder={@current_bidder}>
      <section class="narrow">
        <h1 class="display">Sell an item</h1>
        <p class="lede">
          Amounts are in dollars. The reserve is the lowest price you will accept; bidders see
          whether it has been met, never the number.
        </p>

        <.form for={@form} id="auction-form" phx-change="validate" phx-submit="save" class="stack">
          <.input field={@form[:title]} label="Title" maxlength="120" required />
          <.input field={@form[:description]} type="textarea" label="Description" rows="4" />

          <div class="grid-2">
            <.input
              field={@form[:starting_price]}
              label="Starting price"
              prefix="$"
              inputmode="decimal"
              placeholder="25.00"
              required
            />
            <.input
              field={@form[:min_increment]}
              label="Minimum increment"
              prefix="$"
              inputmode="decimal"
              required
            />
            <.input
              field={@form[:reserve_price]}
              label="Reserve price (optional)"
              prefix="$"
              inputmode="decimal"
              hint="Leave empty for no reserve."
            />
            <.input
              field={@form[:duration_minutes]}
              type="number"
              label="Duration (minutes)"
              min="1"
              max="10080"
              required
            />
            <.input
              field={@form[:snipe_window_seconds]}
              type="number"
              label="Anti-snipe window (seconds)"
              min="0"
              hint="A bid this close to the end extends the auction. 0 turns it off."
            />
            <.input
              field={@form[:extension_seconds]}
              type="number"
              label="Extension (seconds)"
              min="0"
              hint="New time left after an extending bid."
            />
          </div>

          <div><.button type="submit" phx-disable-with="Listing...">List item</.button></div>
        </.form>
      </section>
    </Layouts.app>
    """
  end
end
