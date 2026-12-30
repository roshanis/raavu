"""Units start as the phone's own, and the Ring tab's last card clears the floating tab bar (issue 178)."""

import re
from pathlib import Path

APP = Path(__file__).resolve().parents[1] / "ios" / "RingDiary" / "RingDiary"


def test_the_units_are_worked_out_in_one_place_and_no_screen_is_made_again_for_them():
    """A change of the phone's units reaches the screens through the environment. Nothing changes the identity of
    the root view, so the tab, the chosen range, an open sheet and typed text stay (UnitSystem.from: DisplayPolishTests)."""
    texts = {path.name: path.read_text(encoding="utf-8") for path in APP.rglob("*.swift")}
    app = texts["RingDiaryApp.swift"]
    assert ".environment(\\.units, UnitSystem.from(raw: pickedUnits, phone: phoneUnits))" in app
    assert "if phoneUnits != .phoneDefault { phoneUnits = .phoneDefault }" in app
    # Looked at on coming to the front and when the phone says its locale changed, whichever is last.
    assert app.count("followPhoneUnits()") == 3 and "NSLocale.currentLocaleDidChangeNotification)" in app
    told = app[app.index("NSLocale.currentLocaleDidChangeNotification)"):]
    assert (told.index("guard !DeleteAllRun.shared.blocksWork else { return }")
            < told.index("ClockText.followPhone()") < told.index("ring.refreshWidgetClock(foreground: false)")
            < told.index("followPhoneUnits()") < told.index("private func"))
    core = (APP.parents[1] / "RingDiaryCore/Sources/RingDiaryCore/DisplayPolish.swift").read_text(encoding="utf-8")
    assert "phone(Locale.autoupdatingCurrent.measurementSystem)" in core and "Locale.current." not in core
    assert ".id(" not in app
    # An optional: a default kept from the first look would outlive a change on the phone.
    stored = [line.strip() for text in texts.values() for line in text.splitlines() if "AppStorage(UnitSystem.storageKey)" in line]
    assert len(stored) == 2 and all(line.endswith("private var pickedUnits: String?") for line in stored)
    assert sum(text.count("UnitSystem.from(") for text in texts.values()) == 1
    assert sum(text.count("UnitSystem.phoneDefault") for text in texts.values()) == 1
    readers = {name: text.count("@Environment(\\.units)") for name, text in texts.items() if "@Environment(\\.units)" in text}
    assert readers == {"DashboardCards.swift": 4, "MetricExplainers.swift": 1, "SettingsPage.swift": 1, "TrendsScreen.swift": 2}
    coverage = texts["TrendsScreen.swift"]
    coverage = coverage[coverage.index("struct DataCoverageCard"):]
    assert "units: unitSystem)" in coverage and "g.cell(id: selectedID)" in coverage
    # "Yours" on an open card is worded by the card itself.
    assert "vital?.spoken(unitSystem) ?? current" in texts["MetricExplainers.swift"]
    assert texts["DashboardCards.swift"].count("current: r.current, asOf: r.asOf, vital: r.vital)") == 2
    assert texts["DashboardCards.swift"].count(".spoken(unitSystem)") == 1


def test_every_spoken_temperature_is_given_the_units_on_screen():
    for path in APP.rglob("*.swift"):
        text = path.read_text(encoding="utf-8")
        assert "vital.spoken)" not in text and "}?.spoken)" not in text, path.name
    assert "sd: sd, units: units)" in (APP / "DashboardData.swift").read_text(encoding="utf-8")


def test_no_explainer_is_in_celsius_only():
    text = (APP / "MetricExplainers.swift").read_text(encoding="utf-8")
    assert "°C" not in text and "UnitFormatting.differenceInBoth(celsius: 0.2)" in text


def test_the_ring_tab_leaves_the_same_room_as_trends_under_its_last_card():
    room = "Space.xxl + Space.xl"
    assert f".padding(.bottom, {room})" in (APP / "TrendsScreen.swift").read_text(encoding="utf-8")
    assert f".contentMargins(.bottom, {room}, for: .scrollContent)" in (APP / "SettingsPage.swift").read_text(encoding="utf-8")
    for name in ("RingScreen.swift", "SettingsPage.swift"):
        assert ".groupedPage()" in (APP / name).read_text(encoding="utf-8"), name


def test_the_resting_heart_rate_page_names_no_interval():
    """A ring can be on another interval than the app's own choices, so the page names none."""
    page = (APP / "MetricExplainers.swift").read_text(encoding="utf-8")
    resting = page[page.index("static var restingHeartRate"):page.index("static let hrv")]
    assert "reads your heart rate at intervals" in resting
    assert "minutes" not in resting and "the lowest of" not in resting


def test_every_display_switch_changes_a_screen():
    """Each switch in Settings > Display is read by the screen it is about, not only by its own page."""
    core = (APP.parents[1] / "RingDiaryCore/Sources/RingDiaryCore/DisplayPolish.swift").read_text(encoding="utf-8")
    keys = set(re.findall(r"public static let (\w+Key) = ", core[core.index("public enum DisplayPreferences"):]))
    assert keys == {"privacyModeKey", "compactDashboardKey", "hideStressKey", "hideCaloriesKey"}
    readers = {key: {path.name for path in APP.glob("*.swift")
                     if f"DisplayPreferences.{key}" in path.read_text(encoding="utf-8")} for key in keys}
    assert all("SettingsPage.swift" in names for names in readers.values()), readers
    assert "TodayView.swift" in readers["compactDashboardKey"]
    assert readers["hideStressKey"] >= {"DashboardCards.swift", "TrendsScreen.swift"}
    assert "DashboardCards.swift" in readers["hideCaloriesKey"]
