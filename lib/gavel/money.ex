defmodule Gavel.Money do
  @moduledoc """
  Money as integer minor units (cents). Floats never touch an amount.

  `parse/1` accepts what a person types into a form (`"12"`, `"12.5"`, `"1,234.50"`)
  and `format/1` renders cents back for display.
  """

  @max_cents 100_000_000_000

  @doc "Largest amount the platform accepts, in cents."
  @spec max_cents() :: pos_integer()
  def max_cents, do: @max_cents

  @doc """
  Parses a decimal string into cents.

      iex> Gavel.Money.parse("12.5")
      {:ok, 1250}
      iex> Gavel.Money.parse("1,234.05")
      {:ok, 123405}
      iex> Gavel.Money.parse("1.234")
      :error
  """
  @spec parse(term()) :: {:ok, non_neg_integer()} | :error
  def parse(input) when is_binary(input) do
    cleaned = input |> String.trim() |> String.replace(",", "")

    case Regex.run(~r/^(\d{1,12})(?:\.(\d{1,2}))?$/, cleaned) do
      [_, whole] -> within_bounds(String.to_integer(whole) * 100)
      [_, whole, frac] -> within_bounds(String.to_integer(whole) * 100 + fraction(frac))
      nil -> :error
    end
  end

  def parse(_), do: :error

  @doc """
  Formats cents for display.

      iex> Gavel.Money.format(123405)
      "$1,234.05"
      iex> Gavel.Money.format(5)
      "$0.05"
  """
  @spec format(integer()) :: String.t()
  def format(cents) when is_integer(cents) do
    sign = if cents < 0, do: "-", else: ""
    abs_cents = abs(cents)
    whole = abs_cents |> div(100) |> Integer.to_string() |> group_thousands()
    frac = abs_cents |> rem(100) |> Integer.to_string() |> String.pad_leading(2, "0")
    "#{sign}$#{whole}.#{frac}"
  end

  @doc "Renders cents as the plain decimal string used in form inputs (`\"12.50\"`)."
  @spec to_input(integer()) :: String.t()
  def to_input(cents) when is_integer(cents) do
    frac = cents |> rem(100) |> Integer.to_string() |> String.pad_leading(2, "0")
    "#{div(cents, 100)}.#{frac}"
  end

  defp fraction(frac), do: frac |> String.pad_trailing(2, "0") |> String.to_integer()

  defp within_bounds(cents) when cents <= @max_cents, do: {:ok, cents}
  defp within_bounds(_), do: :error

  defp group_thousands(digits) do
    digits
    |> String.reverse()
    |> String.replace(~r/(\d{3})(?=\d)/, "\\1,")
    |> String.reverse()
  end
end
