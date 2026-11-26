defmodule Gavel.Auctions.Form do
  @moduledoc """
  The "sell something" form. People type decimal amounts and minutes; the domain
  wants integer cents and seconds. This module owns that translation and then
  defers every business rule to `Gavel.Auctions.Auction`, copying its errors back
  onto the form fields so rules live in exactly one place.
  """

  use Ecto.Schema
  import Ecto.Changeset

  alias Gavel.Accounts.Bidder
  alias Gavel.{Auctions, Money}

  @primary_key false
  embedded_schema do
    field :title, :string
    field :description, :string
    field :starting_price, :string
    field :reserve_price, :string
    field :min_increment, :string, default: "1.00"
    field :duration_minutes, :integer, default: 60
    field :snipe_window_seconds, :integer, default: 120
    field :extension_seconds, :integer, default: 120
  end

  @fields [
    :title,
    :description,
    :starting_price,
    :reserve_price,
    :min_increment,
    :duration_minutes,
    :snipe_window_seconds,
    :extension_seconds
  ]
  @money_fields [:starting_price, :reserve_price, :min_increment]
  @field_for_domain_error %{duration_seconds: :duration_minutes}

  @spec changeset(map()) :: Ecto.Changeset.t()
  def changeset(params) do
    base =
      %__MODULE__{}
      |> cast(params, @fields)
      |> validate_required([:title, :starting_price, :min_increment, :duration_minutes])

    base = Enum.reduce(@money_fields, base, &validate_money(&2, &1))

    domain_errors =
      base
      |> to_attrs()
      |> Auctions.change_auction()
      |> Map.fetch!(:errors)

    Enum.reduce(domain_errors, base, &copy_error/2)
  end

  @doc "Creates the auction for `seller` if the form is valid."
  @spec create(Bidder.t(), map()) :: {:ok, Auctions.Auction.t()} | {:error, Ecto.Changeset.t()}
  def create(%Bidder{} = seller, params) do
    changeset = changeset(params)

    if changeset.valid? do
      case Auctions.create_auction(seller, to_attrs(changeset)) do
        {:ok, auction} -> {:ok, auction}
        {:error, _domain_changeset} -> {:error, %{changeset | action: :insert}}
      end
    else
      {:error, %{changeset | action: :insert}}
    end
  end

  @doc "Domain attributes (cents, seconds) for the parts of the form that parse."
  @spec to_attrs(Ecto.Changeset.t()) :: map()
  def to_attrs(%Ecto.Changeset{} = changeset) do
    minutes = get_field(changeset, :duration_minutes)

    %{
      title: get_field(changeset, :title),
      description: get_field(changeset, :description) || "",
      snipe_window_seconds: get_field(changeset, :snipe_window_seconds),
      extension_seconds: get_field(changeset, :extension_seconds),
      duration_seconds: if(is_integer(minutes), do: minutes * 60)
    }
    |> Map.merge(Map.new(@money_fields, &{&1, cents(changeset, &1)}))
  end

  defp cents(changeset, field) do
    case Money.parse(get_field(changeset, field)) do
      {:ok, cents} -> cents
      :error -> nil
    end
  end

  defp validate_money(changeset, field) do
    value = get_field(changeset, field)

    cond do
      value in [nil, ""] -> changeset
      Money.parse(value) == :error -> add_error(changeset, field, "must be an amount like 25.00")
      true -> changeset
    end
  end

  defp copy_error({field, {message, opts}}, changeset) do
    field = Map.get(@field_for_domain_error, field, field)

    if Keyword.has_key?(changeset.errors, field) or field not in @fields do
      changeset
    else
      add_error(changeset, field, message, opts)
    end
  end
end
