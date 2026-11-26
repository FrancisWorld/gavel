defmodule Gavel.MoneyTest do
  use ExUnit.Case, async: true

  alias Gavel.Money

  doctest Gavel.Money

  describe "parse/1" do
    test "reads whole and fractional amounts into cents" do
      assert Money.parse("12") == {:ok, 1200}
      assert Money.parse("12.5") == {:ok, 1250}
      assert Money.parse("12.05") == {:ok, 1205}
      assert Money.parse(" 0.99 ") == {:ok, 99}
      assert Money.parse("1,234,567.89") == {:ok, 123_456_789}
    end

    test "rejects anything that is not a plain decimal amount" do
      for bad <- ["", "abc", "-5", "1.234", "1e3", "$5", "5.", ".5", "1 000", nil, 5, 5.5] do
        assert Money.parse(bad) == :error, "expected #{inspect(bad)} to be rejected"
      end
    end

    test "rejects amounts above the platform maximum" do
      assert Money.parse("1000000000.00") == {:ok, Money.max_cents()}
      assert Money.parse("1000000000.01") == :error
      assert Money.parse("999999999999") == :error
    end
  end

  describe "format/1 and to_input/1" do
    test "round trips through parse" do
      for cents <- [0, 1, 99, 100, 101, 123_405, 100_000_000_000] do
        assert {:ok, ^cents} = cents |> Money.to_input() |> Money.parse()
      end
    end

    test "groups thousands and pads cents" do
      assert Money.format(0) == "$0.00"
      assert Money.format(100_000) == "$1,000.00"
      assert Money.format(123_456_789) == "$1,234,567.89"
      assert Money.format(-250) == "-$2.50"
    end
  end
end
