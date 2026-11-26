defmodule GavelWeb.AuctionLiveTest do
  use GavelWeb.ConnCase

  import Phoenix.LiveViewTest

  alias Gavel.Auctions
  alias Gavel.Auctions.{Auction, Runtime}

  setup %{conn: conn} do
    seller = bidder_fixture("Seller")
    ana = bidder_fixture("Ana")
    ben = bidder_fixture("Ben")
    auction = auction_fixture(seller, title: "Brass desk bell", reserve_price: 3_000)
    %{conn: conn, seller: seller, ana: ana, ben: ben, auction: auction}
  end

  defp bid_form(view, amount), do: form(view, "#bid-form", bid: %{"amount" => amount})

  describe "index" do
    test "lists open auctions with price and bid count", %{conn: conn, auction: auction, ana: ana} do
      {:ok, _} = Auctions.place_bid(auction.id, ana, 2_000)
      {:ok, _view, html} = live(conn, ~p"/")

      assert html =~ "Brass desk bell"
      assert html =~ "$10.00"
      assert html =~ "by Seller"
      assert html =~ ~s(id="auction-#{auction.id}")
    end

    test "shows an empty state", %{conn: conn, auction: auction} do
      Gavel.Repo.delete_all(Gavel.Auctions.Bid)
      Gavel.Repo.update_all(Auction, set: [status: :unsold, closed_at: DateTime.utc_now()])
      {:ok, view, html} = live(conn, ~p"/")
      assert html =~ "Nothing is on the block"

      html = view |> element("a", "Closed") |> render_click()
      assert html =~ "Brass desk bell"
      assert html =~ "Closed, not sold"
      assert auction.id =~ "-"
    end

    test "updates live when someone bids elsewhere", %{conn: conn, auction: auction, ana: ana} do
      {:ok, view, html} = live(conn, ~p"/")
      assert html =~ "Starting at"

      {:ok, _} = Auctions.place_bid(auction.id, ana, 2_000)

      eventually(fn -> render(view) =~ "Current bid" end)
      assert render(view) =~ ~s(id="auction-#{auction.id}")
    end

    test "new auctions appear without a reload", %{conn: conn, seller: seller} do
      {:ok, view, _html} = live(conn, ~p"/")
      auction_fixture(seller, title: "Fresh listing")
      eventually(fn -> render(view) =~ "Fresh listing" end)
    end
  end

  describe "show: anonymous visitor" do
    test "sees the auction and a prompt to pick a name, but no bid form",
         %{conn: conn, auction: auction} do
      {:ok, view, html} = live(conn, ~p"/auctions/#{auction.id}")

      assert html =~ "Brass desk bell"
      assert html =~ "Reserve not met"
      assert has_element?(view, "#join-prompt")
      refute has_element?(view, "#bid-form")
    end

    test "unknown auctions bounce to the list with an error", %{conn: conn} do
      assert {:error, {:live_redirect, %{to: "/", flash: %{"error" => msg}}}} =
               live(conn, ~p"/auctions/#{Ecto.UUID.generate()}")

      assert msg =~ "does not exist"

      assert {:error, {:live_redirect, %{to: "/"}}} = live(conn, ~p"/auctions/garbage")
    end

    test "a forged submit event from an anonymous socket is refused",
         %{conn: conn, auction: auction} do
      {:ok, view, _} = live(conn, ~p"/auctions/#{auction.id}")

      html = render_hook(view, "place_bid", %{"bid" => %{"amount" => "50.00", "key" => "k"}})
      assert html =~ "Pick a name before you bid"
      assert Auctions.list_bids(auction.id) == []
    end
  end

  describe "show: bidding" do
    test "a bidder places a proxy bid and sees the outcome", %{
      conn: conn,
      auction: auction,
      ana: ana
    } do
      {:ok, view, _} = conn |> log_in(ana) |> live(~p"/auctions/#{auction.id}")

      html = view |> bid_form("50.00") |> render_submit()

      # The $30.00 reserve is met by the $50.00 maximum, so the price jumps to the reserve.
      assert html =~ "You are the highest bidder at $30.00"
      assert html =~ "Your highest maximum so far"
      assert html =~ "$50.00"
      assert html =~ "Leading: <strong>Ana</strong>"
      assert html =~ "Reserve met"
      assert has_element?(view, "#bids li", "Ana")
    end

    test "a too-low bid explains the minimum and stores nothing",
         %{conn: conn, auction: auction, ana: ana} do
      {:ok, view, _} = conn |> log_in(ana) |> live(~p"/auctions/#{auction.id}")

      assert view |> bid_form("5.00") |> render_submit() =~ "Bid at least $10.00."
      assert Auctions.list_bids(auction.id) == []
    end

    test "unparseable input is rejected before reaching the auction",
         %{conn: conn, auction: auction, ana: ana} do
      {:ok, view, _} = conn |> log_in(ana) |> live(~p"/auctions/#{auction.id}")

      for bad <- ["", "ten", "-5", "1.999", "1e3"] do
        assert view |> bid_form(bad) |> render_submit() =~ "Enter an amount like 25.00."
      end

      assert Auctions.list_bids(auction.id) == []
    end

    test "the seller sees a note instead of the form", %{
      conn: conn,
      auction: auction,
      seller: seller
    } do
      {:ok, view, _} = conn |> log_in(seller) |> live(~p"/auctions/#{auction.id}")
      assert has_element?(view, "#seller-note")
      refute has_element?(view, "#bid-form")
    end

    test "resubmitting the same form (double click, reconnect) bids only once",
         %{conn: conn, auction: auction, ana: ana} do
      {:ok, view, _} = conn |> log_in(ana) |> live(~p"/auctions/#{auction.id}")
      key = Ecto.UUID.generate()

      params = %{"bid" => %{"amount" => "20.00", "key" => key}}
      render_hook(view, "place_bid", params)
      render_hook(view, "place_bid", params)

      assert [_only_one] = Auctions.list_bids(auction.id)
    end

    test "a forged or malformed idempotency key is refused without harming the auction",
         %{conn: conn, auction: auction, ana: ana} do
      {:ok, view, _} = conn |> log_in(ana) |> live(~p"/auctions/#{auction.id}")
      pid = Runtime.whereis(auction.id)

      for bad <- [["list"], %{"a" => "b"}, String.duplicate("k", 5_000), "a b"] do
        html = render_hook(view, "place_bid", %{"bid" => %{"amount" => "20.00", "key" => bad}})
        assert html =~ "out of date"
      end

      assert Auctions.list_bids(auction.id) == []
      assert Runtime.whereis(auction.id) == pid
    end

    test "a forged amount cannot get around validation", %{conn: conn, auction: auction, ana: ana} do
      {:ok, view, _} = conn |> log_in(ana) |> live(~p"/auctions/#{auction.id}")
      html = render_hook(view, "place_bid", %{"unexpected" => "shape"})
      assert html =~ "Enter an amount like 25.00."
    end
  end

  describe "show: real-time" do
    test "another bidder's bid updates price, history and tells the leader they were outbid",
         %{conn: conn, auction: auction, ana: ana, ben: ben} do
      {:ok, ana_view, _} = conn |> log_in(ana) |> live(~p"/auctions/#{auction.id}")
      ana_view |> bid_form("20.00") |> render_submit()

      {:ok, _} = Auctions.place_bid(auction.id, ben, 3_500)

      html = eventually(fn -> (h = render(ana_view)) =~ "You have been outbid" && h end)
      assert html =~ "$30.00"
      assert has_element?(ana_view, "#bids li", "Ben")
      assert html =~ "Leading: <strong>Ben</strong>"
    end

    test "closing flips the page to the result", %{conn: conn, seller: seller, ana: ana} do
      auction = stored_auction_fixture(seller, 700)
      {:ok, _} = Runtime.ensure_started(auction.id)
      {:ok, view, _} = conn |> log_in(ana) |> live(~p"/auctions/#{auction.id}")
      view |> bid_form("15.00") |> render_submit()

      html = eventually(fn -> (h = render(view)) =~ "Sold to Ana" && h end, 4_000)
      assert html =~ "Sold"
      refute has_element?(view, "#bid-form")
    end

    test "presence counts the people watching", %{conn: conn, auction: auction, ana: ana} do
      {:ok, view, _} = live(conn, ~p"/auctions/#{auction.id}")
      eventually(fn -> render(view) =~ "1 person watching" end)

      {:ok, _other, _} = conn |> log_in(ana) |> live(~p"/auctions/#{auction.id}")
      eventually(fn -> render(view) =~ "2 people watching" end)
    end

    test "an extending bid is flagged in the history", %{conn: conn, seller: seller, ana: ana} do
      auction =
        auction_fixture(seller,
          duration_seconds: 30,
          snipe_window_seconds: 60,
          extension_seconds: 120
        )

      {:ok, view, _} = conn |> log_in(ana) |> live(~p"/auctions/#{auction.id}")
      view |> bid_form("20.00") |> render_submit()
      assert render(view) =~ "Time extended"
    end
  end

  describe "new" do
    test "requires a signed-in bidder", %{conn: conn} do
      assert {:error, {:redirect, %{to: to}}} = live(conn, ~p"/auctions/new")
      assert to =~ "/join?return_to="
    end

    test "validates as you type and lists the item on submit", %{conn: conn, ana: ana} do
      {:ok, view, _} = conn |> log_in(ana) |> live(~p"/auctions/new")

      html =
        view
        |> form("#auction-form", auction: %{title: "x", starting_price: "abc"})
        |> render_change()

      assert html =~ "should be at least 3 character"
      assert html =~ "must be an amount like 25.00"

      html =
        view
        |> form("#auction-form",
          auction: %{title: "Glass tape dispenser", starting_price: "25", reserve_price: "10"}
        )
        |> render_change()

      assert html =~ "must not be lower than the starting price"

      {:ok, show, html} =
        view
        |> form("#auction-form",
          auction: %{
            title: "Glass tape dispenser",
            starting_price: "25",
            reserve_price: "",
            min_increment: "2.50",
            duration_minutes: "45"
          }
        )
        |> render_submit()
        |> follow_redirect(conn |> log_in(ana))

      assert html =~ "Glass tape dispenser"
      assert html =~ "$25.00"
      assert has_element?(show, "#seller-note")
    end

    test "submitting an invalid form keeps the user on the page", %{conn: conn, ana: ana} do
      {:ok, view, _} = conn |> log_in(ana) |> live(~p"/auctions/new")
      html = view |> form("#auction-form", auction: %{title: ""}) |> render_submit()
      assert html =~ "can&#39;t be blank"
    end
  end
end
