defmodule GavelWeb.SessionControllerTest do
  use GavelWeb.ConnCase

  alias Gavel.Accounts
  alias GavelWeb.BidderAuth

  test "GET /join renders the form and keeps a safe return path", %{conn: conn} do
    html = conn |> get(~p"/join?return_to=/auctions/abc") |> html_response(200)
    assert html =~ "Pick a name"
    assert html =~ ~s(value="/auctions/abc")
  end

  test "POST /join creates a server-side bidder and signs the session", %{conn: conn} do
    conn = post(conn, ~p"/join", %{"bidder" => %{"name" => " Dana "}, "return_to" => "/"})

    assert redirected_to(conn) == "/"
    id = get_session(conn, "bidder_id")
    assert %{name: "Dana"} = Accounts.get_bidder(id)
    assert conn |> recycle() |> get(~p"/") |> html_response(200) =~ "Dana"
  end

  test "return_to cannot be used as an open redirect", %{conn: conn} do
    for evil <- ["https://evil.example", "//evil.example", "/\\evil.example", "javascript:1"] do
      conn = post(conn, ~p"/join", %{"bidder" => %{"name" => "Dana"}, "return_to" => evil})
      assert redirected_to(conn) == "/"
    end

    assert BidderAuth.safe_return_path("/auctions/1?x=2") == "/auctions/1?x=2"
    assert BidderAuth.safe_return_path(nil) == "/"
    assert BidderAuth.safe_return_path("/a\r\nSet-Cookie: x=1") == "/"
  end

  test "an invalid name re-renders with errors and no session", %{conn: conn} do
    conn = post(conn, ~p"/join", %{"bidder" => %{"name" => "x"}})
    assert html_response(conn, 422) =~ "should be at least 2 character"
    assert get_session(conn, "bidder_id") == nil
  end

  test "a missing form body is treated as an empty name", %{conn: conn} do
    assert conn |> post(~p"/join", %{}) |> html_response(422) =~ "Display name"
  end

  test "DELETE /leave drops the session", %{conn: conn} do
    bidder = bidder_fixture("Dana")
    conn = conn |> log_in(bidder) |> delete(~p"/leave")
    assert redirected_to(conn) == "/"
    refute conn |> recycle() |> get(~p"/") |> html_response(200) =~ "Signed in as"
  end

  describe "identity cannot be spoofed" do
    test "a session naming an id the server never issued is anonymous", %{conn: conn} do
      conn = conn |> init_test_session(%{"bidder_id" => Ecto.UUID.generate()}) |> get(~p"/")
      refute html_response(conn, 200) =~ "Signed in as"
    end

    test "a malformed id in the session is ignored", %{conn: conn} do
      conn = conn |> init_test_session(%{"bidder_id" => "1 OR 1=1"}) |> get(~p"/")
      refute html_response(conn, 200) =~ "Signed in as"
    end

    test "a hand-forged cookie without the server signature grants nothing", %{conn: conn} do
      bidder = bidder_fixture("Victim")
      forged = Base.url_encode64(:erlang.term_to_binary(%{"bidder_id" => bidder.id}))

      conn = conn |> put_req_cookie("_gavel_key", forged) |> get(~p"/")
      refute html_response(conn, 200) =~ "Victim"
    end

    test "a request parameter cannot choose the identity", %{conn: conn} do
      bidder = bidder_fixture("Victim")
      conn = get(conn, ~p"/?bidder_id=#{bidder.id}")
      refute html_response(conn, 200) =~ "Victim"
    end

    test "logging in rotates the session", %{conn: conn} do
      conn = init_test_session(conn, %{"stale" => "value"})
      conn = post(conn, ~p"/join", %{"bidder" => %{"name" => "Dana"}})
      assert get_session(conn, "stale") == nil
    end
  end
end
