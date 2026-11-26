defmodule GavelWeb.BidderAuth do
  @moduledoc """
  Session-based identity for bidders.

  Joining creates a `Gavel.Accounts.Bidder` row on the server and stores its UUID
  in the signed session cookie. The cookie is signed with the endpoint secret, so
  a browser can present the identity it was issued but cannot choose or alter one;
  there is no client-supplied "user id" parameter anywhere. LiveViews resolve the
  bidder from the same session on every mount.
  """

  import Plug.Conn
  import Phoenix.Controller, only: [redirect: 2, put_flash: 3]

  alias Gavel.Accounts
  alias Gavel.Accounts.Bidder

  @session_key "bidder_id"

  @doc "Plug: loads `:current_bidder` into the conn assigns (or `nil`)."
  def fetch_current_bidder(conn, _opts) do
    assign(conn, :current_bidder, bidder_from_session(get_session(conn)))
  end

  @doc "Starts a fresh session for `bidder`, defending against session fixation."
  @spec log_in(Plug.Conn.t(), Bidder.t()) :: Plug.Conn.t()
  def log_in(conn, %Bidder{id: id}) do
    conn
    |> configure_session(renew: true)
    |> clear_session()
    |> put_session(@session_key, id)
  end

  @spec log_out(Plug.Conn.t()) :: Plug.Conn.t()
  def log_out(conn), do: configure_session(conn, drop: true)

  @doc """
  Only same-site absolute paths are accepted as a post-login destination, so the
  `return_to` parameter cannot be used as an open redirect.
  """
  @spec safe_return_path(term()) :: String.t()
  def safe_return_path("/" <> rest = path) do
    if String.starts_with?(rest, ["/", "\\"]) or String.contains?(path, ["\r", "\n"]),
      do: "/",
      else: path
  end

  def safe_return_path(_), do: "/"

  @doc "LiveView on_mount hooks: `:mount_bidder` (optional) and `:require_bidder`."
  def on_mount(:mount_bidder, _params, session, socket) do
    {:cont, mount_bidder(socket, session)}
  end

  def on_mount(:require_bidder, _params, session, socket) do
    socket = mount_bidder(socket, session)

    if socket.assigns.current_bidder do
      {:cont, socket}
    else
      socket =
        socket
        |> Phoenix.LiveView.put_flash(:error, "Pick a name first to do that.")
        |> Phoenix.LiveView.redirect(
          to: "/join?return_to=" <> URI.encode_www_form("/auctions/new")
        )

      {:halt, socket}
    end
  end

  @doc "Plug: halts with a redirect to the join page when nobody is signed in."
  def require_bidder(conn, _opts) do
    if conn.assigns[:current_bidder] do
      conn
    else
      conn
      |> put_flash(:error, "Pick a name first to do that.")
      |> redirect(to: "/join")
      |> halt()
    end
  end

  defp mount_bidder(socket, session) do
    Phoenix.Component.assign_new(socket, :current_bidder, fn -> bidder_from_session(session) end)
  end

  defp bidder_from_session(session) do
    case session do
      %{@session_key => id} -> Accounts.get_bidder(id)
      _ -> nil
    end
  end
end
