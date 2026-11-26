defmodule GavelWeb.AuctionComponents do
  @moduledoc "Function components shared by the auction screens."
  use Phoenix.Component

  alias Gavel.Auctions.Snapshot
  alias Gavel.Money

  @doc """
  Time remaining. The server renders a correct static value; the `Countdown`
  hook keeps it ticking in the browser and re-syncs whenever `ends_at` changes.
  """
  attr :id, :string, required: true
  attr :ends_at, DateTime, required: true
  attr :now, DateTime, default: nil
  attr :class, :string, default: nil

  def countdown(assigns) do
    assigns = assign_new(assigns, :now, fn -> DateTime.utc_now() end)

    ~H"""
    <time
      id={@id}
      class={["countdown", @class]}
      phx-hook="Countdown"
      datetime={DateTime.to_iso8601(@ends_at)}
      data-ends-at={DateTime.to_iso8601(@ends_at)}
    >
      {format_remaining(@ends_at, @now)}
    </time>
    """
  end

  attr :status, :atom, required: true
  attr :reserve, :atom, default: :none

  def status_badge(assigns) do
    ~H"""
    <span class={["badge", "badge--#{@status}"]}>{status_label(@status)}</span>
    <span :if={@reserve == :met} class="badge badge--met">Reserve met</span>
    <span :if={@reserve == :not_met && @status == :open} class="badge badge--warn">
      Reserve not met
    </span>
    """
  end

  attr :snapshot, Snapshot, required: true

  def price(assigns) do
    ~H"""
    <span class="price">
      <%= if @snapshot.price do %>
        {Money.format(@snapshot.price)}
      <% else %>
        {Money.format(@snapshot.starting_price)}
      <% end %>
    </span>
    """
  end

  @doc "`1d 02:03:04`, `02:03:04`, `03:04`, or `Ended`."
  @spec format_remaining(DateTime.t(), DateTime.t()) :: String.t()
  def format_remaining(ends_at, now) do
    seconds = DateTime.diff(ends_at, now, :second)

    cond do
      seconds <= 0 -> "Ended"
      seconds >= 86_400 -> "#{div(seconds, 86_400)}d #{clock(rem(seconds, 86_400))}"
      seconds >= 3_600 -> clock(seconds)
      true -> clock_minutes(seconds)
    end
  end

  defp clock(seconds) do
    h = div(seconds, 3600)
    "#{pad(h)}:#{clock_minutes(rem(seconds, 3600))}"
  end

  defp clock_minutes(seconds), do: "#{pad(div(seconds, 60))}:#{pad(rem(seconds, 60))}"
  defp pad(n), do: n |> Integer.to_string() |> String.pad_leading(2, "0")

  defp status_label(:open), do: "Open"
  defp status_label(:sold), do: "Sold"
  defp status_label(:unsold), do: "Closed, not sold"
end
