defmodule GavelWeb.Presence do
  @moduledoc """
  Who is looking at an auction right now. Each LiveView connection tracks itself on
  the auction's presence topic; the count is shown live on the auction page.
  """

  use Phoenix.Presence, otp_app: :gavel, pubsub_server: Gavel.PubSub

  @spec topic(Ecto.UUID.t()) :: String.t()
  def topic(auction_id), do: "presence:auction:" <> auction_id

  @doc "Registers the calling process as a watcher of `auction_id`."
  @spec watch(Ecto.UUID.t(), String.t(), map()) :: :ok
  def watch(auction_id, key, meta) do
    {:ok, _} = track(self(), topic(auction_id), key, meta)
    Phoenix.PubSub.subscribe(Gavel.PubSub, topic(auction_id))
  end

  @doc "Distinct connections currently watching, and the names of signed-in bidders."
  @spec watchers(Ecto.UUID.t()) :: %{count: non_neg_integer(), names: [String.t()]}
  def watchers(auction_id) do
    presences = list(topic(auction_id))

    names =
      presences
      |> Enum.flat_map(fn {_key, %{metas: metas}} -> Enum.map(metas, & &1[:name]) end)
      |> Enum.reject(&is_nil/1)
      |> Enum.uniq()
      |> Enum.sort()

    %{count: map_size(presences), names: names}
  end
end
