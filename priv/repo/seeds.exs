# Demo data for local development: `mix run priv/repo/seeds.exs`.
alias Gavel.{Accounts, Auctions}

{:ok, seller} = Accounts.register_bidder(%{name: "Marlowe & Daughters"})
{:ok, ana} = Accounts.register_bidder(%{name: "Ana"})
{:ok, ben} = Accounts.register_bidder(%{name: "Ben"})

listings = [
  %{
    title: "1962 brass desk bell",
    description: "Heavy, loud and in working order. Light patina, no dents.",
    starting_price: 2_500,
    min_increment: 250,
    duration_seconds: 3_600
  },
  %{
    title: "Hand-bound field notebook set",
    description: "Three linen-bound notebooks, 96 pages each, dot grid.",
    starting_price: 4_000,
    reserve_price: 9_000,
    min_increment: 500,
    duration_seconds: 2 * 3_600
  },
  %{
    title: "Glass tape dispenser, unused",
    starting_price: 1_000,
    min_increment: 100,
    duration_seconds: 90
  }
]

for attrs <- listings do
  {:ok, auction} = Auctions.create_auction(seller, attrs)
  {:ok, _} = Auctions.place_bid(auction.id, ana, attrs.starting_price + 500)
  {:ok, _} = Auctions.place_bid(auction.id, ben, attrs.starting_price + 1_200)
end
