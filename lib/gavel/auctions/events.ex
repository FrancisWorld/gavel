defmodule Gavel.Auctions.Events do
  @moduledoc """
  PubSub fan-out for auction changes.

  Two kinds of topic: one per auction (`{:bid_placed, snapshot, entry}`,
  `{:auction_closed, snapshot}`) and a lobby for the listing page
  (`{:auction_changed, snapshot}`).
  """

  alias Gavel.Auctions.{Entry, Snapshot}

  @pubsub Gavel.PubSub
  @lobby "auctions"

  @spec topic(Ecto.UUID.t()) :: String.t()
  def topic(auction_id), do: "auction:" <> auction_id

  @spec subscribe(Ecto.UUID.t()) :: :ok | {:error, term()}
  def subscribe(auction_id), do: Phoenix.PubSub.subscribe(@pubsub, topic(auction_id))

  @spec subscribe_lobby() :: :ok | {:error, term()}
  def subscribe_lobby, do: Phoenix.PubSub.subscribe(@pubsub, @lobby)

  @spec bid_placed(Snapshot.t(), Entry.t()) :: :ok
  def bid_placed(%Snapshot{} = snapshot, %Entry{} = entry) do
    broadcast(topic(snapshot.auction_id), {:bid_placed, snapshot, entry})
    broadcast(@lobby, {:auction_changed, snapshot})
  end

  @spec closed(Snapshot.t()) :: :ok
  def closed(%Snapshot{} = snapshot) do
    broadcast(topic(snapshot.auction_id), {:auction_closed, snapshot})
    broadcast(@lobby, {:auction_changed, snapshot})
  end

  @spec created(Snapshot.t()) :: :ok
  def created(%Snapshot{} = snapshot), do: broadcast(@lobby, {:auction_changed, snapshot})

  defp broadcast(topic, message) do
    case Phoenix.PubSub.broadcast(@pubsub, topic, message) do
      :ok -> :ok
      {:error, _reason} -> :ok
    end
  end
end
