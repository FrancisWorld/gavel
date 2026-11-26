defmodule GavelWeb.SessionController do
  use GavelWeb, :controller

  import Phoenix.Component, only: [to_form: 2]

  alias Gavel.Accounts
  alias GavelWeb.BidderAuth

  def new(conn, params) do
    render(conn, :new,
      page_title: "Pick a name",
      form: to_form(Accounts.change_bidder(), as: :bidder),
      return_to: BidderAuth.safe_return_path(params["return_to"])
    )
  end

  def create(conn, %{"bidder" => attrs} = params) do
    return_to = BidderAuth.safe_return_path(params["return_to"])

    case Accounts.register_bidder(attrs) do
      {:ok, bidder} ->
        conn
        |> BidderAuth.log_in(bidder)
        |> put_flash(:info, "Welcome, #{bidder.name}.")
        |> redirect(to: return_to)

      {:error, changeset} ->
        conn
        |> put_status(:unprocessable_entity)
        |> render(:new,
          page_title: "Pick a name",
          form: to_form(%{changeset | action: :insert}, as: :bidder),
          return_to: return_to
        )
    end
  end

  def create(conn, params), do: create(conn, Map.put(params, "bidder", %{}))

  def delete(conn, _params) do
    conn
    |> BidderAuth.log_out()
    |> redirect(to: ~p"/")
  end
end
