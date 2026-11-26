defmodule Gavel.Accounts do
  @moduledoc """
  Bidder identities.

  A bidder is created server-side when someone picks a display name. The returned
  UUID is placed in the signed session cookie, so the browser can never choose or
  forge an identity: it can only present the one the server issued.
  """

  alias Gavel.Accounts.Bidder
  alias Gavel.Repo

  @spec register_bidder(map()) :: {:ok, Bidder.t()} | {:error, Ecto.Changeset.t()}
  def register_bidder(attrs) do
    %Bidder{}
    |> Bidder.changeset(attrs)
    |> Repo.insert()
  end

  @spec change_bidder(Bidder.t(), map()) :: Ecto.Changeset.t()
  def change_bidder(%Bidder{} = bidder \\ %Bidder{}, attrs \\ %{}) do
    Bidder.changeset(bidder, attrs)
  end

  @doc "Fetches a bidder by id, returning `nil` for unknown or malformed ids."
  @spec get_bidder(term()) :: Bidder.t() | nil
  def get_bidder(id) when is_binary(id) do
    case Ecto.UUID.cast(id) do
      {:ok, uuid} -> Repo.get(Bidder, uuid)
      :error -> nil
    end
  end

  def get_bidder(_), do: nil
end
