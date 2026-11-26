defmodule Gavel.Fixtures do
  @moduledoc "Builders for test data."

  alias Gavel.{Accounts, Auctions, Repo}
  alias Gavel.Auctions.Auction

  def bidder_fixture(name \\ "Bidder #{System.unique_integer([:positive])}") do
    {:ok, bidder} = Accounts.register_bidder(%{name: name})
    bidder
  end

  @doc "Creates an auction through the public API (which also starts its process)."
  def auction_fixture(seller, attrs \\ %{}) do
    attrs =
      Map.merge(
        %{
          title: "Brass desk bell",
          description: "Loud.",
          starting_price: 1_000,
          min_increment: 100,
          duration_seconds: 3_600
        },
        Map.new(attrs)
      )

    {:ok, auction} = Auctions.create_auction(seller, attrs)
    auction
  end

  @doc """
  Inserts an auction ending `ends_in_ms` from now *without* starting its process, so
  a test controls exactly when the process boots. Times are millisecond-accurate,
  which the public API (whole seconds) cannot express.
  """
  def stored_auction_fixture(seller, ends_in_ms, attrs \\ %{}) do
    ends_at = DateTime.add(DateTime.utc_now(), ends_in_ms, :millisecond)

    attrs =
      Map.merge(
        %{
          title: "Stored auction",
          starting_price: 1_000,
          min_increment: 100,
          duration_seconds: 3_600,
          snipe_window_seconds: 0,
          extension_seconds: 0
        },
        Map.new(attrs)
      )

    %Auction{}
    |> Auction.create_changeset(seller.id, attrs)
    |> Ecto.Changeset.put_change(:ends_at, ends_at)
    |> Ecto.Changeset.put_change(:original_ends_at, ends_at)
    |> Repo.insert!()
  end

  @doc "Polls `fun` until it returns a truthy value (or raises after `timeout` ms)."
  def eventually(fun, timeout \\ 2_000) do
    deadline = System.monotonic_time(:millisecond) + timeout
    do_eventually(fun, deadline)
  end

  defp do_eventually(fun, deadline) do
    case fun.() do
      result when result not in [nil, false] ->
        result

      _ ->
        if System.monotonic_time(:millisecond) > deadline do
          raise "condition not met in time"
        else
          Process.sleep(10)
          do_eventually(fun, deadline)
        end
    end
  end
end
