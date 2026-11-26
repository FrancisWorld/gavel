defmodule GavelWeb.Router do
  use GavelWeb, :router

  import GavelWeb.BidderAuth, only: [fetch_current_bidder: 2]

  pipeline :browser do
    plug :accepts, ["html"]
    plug :fetch_session
    plug :fetch_live_flash
    plug :put_root_layout, html: {GavelWeb.Layouts, :root}
    plug :protect_from_forgery
    plug :put_secure_browser_headers
    plug :fetch_current_bidder
  end

  pipeline :api do
    plug :accepts, ["json"]
  end

  scope "/", GavelWeb do
    pipe_through :api

    get "/health", HealthController, :show
  end

  scope "/", GavelWeb do
    pipe_through :browser

    get "/join", SessionController, :new
    post "/join", SessionController, :create
    delete "/leave", SessionController, :delete

    live_session :seller, on_mount: [{GavelWeb.BidderAuth, :require_bidder}] do
      live "/auctions/new", AuctionLive.New
    end

    live_session :public, on_mount: [{GavelWeb.BidderAuth, :mount_bidder}] do
      live "/", AuctionLive.Index
      live "/auctions/:id", AuctionLive.Show
    end
  end

  if Application.compile_env(:gavel, :dev_routes) do
    import Phoenix.LiveDashboard.Router

    scope "/dev" do
      pipe_through :browser

      live_dashboard "/dashboard", metrics: GavelWeb.Telemetry
    end
  end
end
