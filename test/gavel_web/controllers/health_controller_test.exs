defmodule GavelWeb.HealthControllerTest do
  use GavelWeb.ConnCase

  test "reports ok with the number of running auctions", %{conn: conn} do
    auction_fixture(bidder_fixture())
    body = conn |> get(~p"/health") |> json_response(200)
    assert %{"status" => "ok", "running_auctions" => 1} = body
  end
end
