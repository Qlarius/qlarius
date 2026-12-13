defmodule QlariusWeb.BirthdateRulesTest do
  use Qlarius.DataCase, async: true

  alias Qlarius.Timezones
  alias QlariusWeb.BirthdateRules

  test "browser detection keeps Honolulu on Hawaii time and leaves unsupported zones unset" do
    assert is_nil(Timezones.detect_from_browser("Europe/London"))
    assert Timezones.detect_from_browser("America/New_York") == "America/New_York"

    for timezone <- ["Pacific/Honolulu", Timezones.detect_from_browser("Pacific/Honolulu")] do
      assert {:ok, 20, _} =
               BirthdateRules.evaluate("2005", "01", "15",
                 timezone: timezone,
                 utc_now: ~U[2026-01-15 08:05:00Z]
               )
    end
  end

  # Born 2005-01-15. Age 21 on the local birthday, 20 the calendar day before.
  # 2026-01-15 03:00 UTC is still Jan 14 in every US zone. 05:30 UTC is 00:30 EST
  # and 21:30 PST on Jan 14. 08:05 UTC is 00:05 PST and 22:05 HST on Jan 14.

  test "signup age uses the caller's zone, or Pacific when unset, never UTC" do
    assert {:ok, 20, _} =
             BirthdateRules.evaluate("2005", "01", "15", utc_now: ~U[2026-01-15 03:00:00Z])

    assert {:ok, 20, _} =
             BirthdateRules.evaluate("2005", "01", "15",
               timezone: "America/New_York",
               utc_now: ~U[2026-01-15 03:00:00Z]
             )

    assert {:ok, 21, _} =
             BirthdateRules.evaluate("2005", "01", "15",
               timezone: "America/New_York",
               utc_now: ~U[2026-01-15 05:30:00Z]
             )

    assert {:ok, 20, _} =
             BirthdateRules.evaluate("2005", "01", "15", utc_now: ~U[2026-01-15 05:30:00Z])

    assert {:ok, 20, _} =
             BirthdateRules.evaluate("2005", "01", "15",
               timezone: "America/Honolulu",
               utc_now: ~U[2026-01-15 08:05:00Z]
             )

    assert {:ok, 21, _} =
             BirthdateRules.evaluate("2005", "01", "15", utc_now: ~U[2026-01-15 08:05:00Z])

    # An unknown zone must not be honored. London would already be Jan 15.
    assert {:ok, 20, _} =
             BirthdateRules.evaluate("2005", "01", "15",
               timezone: "Europe/London",
               utc_now: ~U[2026-01-15 05:30:00Z]
             )
  end
end
