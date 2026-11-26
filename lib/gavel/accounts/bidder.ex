defmodule Gavel.Accounts.Bidder do
  @moduledoc "A participant who can sell and bid. Identified by a server-issued UUID."

  use Ecto.Schema
  import Ecto.Changeset

  @primary_key {:id, :binary_id, autogenerate: true}
  @type t :: %__MODULE__{id: Ecto.UUID.t() | nil, name: String.t() | nil}

  schema "bidders" do
    field :name, :string
    timestamps(type: :utc_datetime_usec, updated_at: false)
  end

  def changeset(bidder, attrs) do
    bidder
    |> cast(attrs, [:name])
    |> update_change(:name, &String.trim/1)
    |> validate_required([:name])
    |> validate_length(:name, min: 2, max: 40)
    |> check_constraint(:name, name: :name_length)
  end
end
