defmodule GavelWeb.AuctionComponentsTest do
  use ExUnit.Case, async: true

  import GavelWeb.AuctionComponents, only: [format_remaining: 2]

  @now ~U[2030-01-01 00:00:00Z]

  test "formats the time remaining at every scale" do
    assert format_remaining(DateTime.add(@now, 45, :second), @now) == "00:45"
    assert format_remaining(DateTime.add(@now, 125, :second), @now) == "02:05"
    assert format_remaining(DateTime.add(@now, 3_725, :second), @now) == "01:02:05"
    assert format_remaining(DateTime.add(@now, 90_061, :second), @now) == "1d 01:01:01"
  end

  test "reports Ended at or after the end time" do
    assert format_remaining(@now, @now) == "Ended"
    assert format_remaining(DateTime.add(@now, -5, :second), @now) == "Ended"
  end
end
