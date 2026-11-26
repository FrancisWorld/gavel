defmodule Gavel.Auctions.FormTest do
  use Gavel.DataCase

  alias Gavel.Auctions.Form

  @valid %{
    "title" => "Brass bell",
    "description" => "Loud",
    "starting_price" => "25.50",
    "reserve_price" => "40",
    "min_increment" => "1.25",
    "duration_minutes" => "30",
    "snipe_window_seconds" => "60",
    "extension_seconds" => "90"
  }

  test "valid params translate to cents and seconds" do
    changeset = Form.changeset(@valid)
    assert changeset.valid?

    assert %{
             starting_price: 2_550,
             reserve_price: 4_000,
             min_increment: 125,
             duration_seconds: 1_800,
             snipe_window_seconds: 60,
             extension_seconds: 90
           } = Form.to_attrs(changeset)
  end

  test "an empty reserve means no reserve" do
    changeset = Form.changeset(%{@valid | "reserve_price" => ""})
    assert changeset.valid?
    assert Form.to_attrs(changeset).reserve_price == nil
  end

  test "unparseable amounts are reported on the field, once" do
    changeset = Form.changeset(%{@valid | "starting_price" => "twenty"})
    assert %{starting_price: ["must be an amount like 25.00"]} = errors_on(changeset)
  end

  test "business rules come from the domain and land on the matching field" do
    changeset = Form.changeset(%{@valid | "reserve_price" => "10"})
    assert errors_on(changeset).reserve_price == ["must not be lower than the starting price"]

    changeset = Form.changeset(%{@valid | "duration_minutes" => "999999"})
    assert errors_on(changeset).duration_minutes != []
  end

  test "missing required fields" do
    changeset = Form.changeset(%{})
    errors = errors_on(changeset)
    assert errors.title == ["can't be blank"]
    assert errors.starting_price == ["can't be blank"]
  end

  test "create/2 inserts the auction for the seller" do
    seller = bidder_fixture()
    assert {:ok, auction} = Form.create(seller, @valid)
    assert auction.seller_id == seller.id
    assert auction.starting_price == 2_550
  end

  test "create/2 returns the form changeset with an action on invalid input" do
    seller = bidder_fixture()
    assert {:error, changeset} = Form.create(seller, %{@valid | "title" => "x"})
    assert changeset.action == :insert
    assert errors_on(changeset).title != []
  end
end
