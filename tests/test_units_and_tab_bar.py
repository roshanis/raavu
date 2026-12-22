"""Units start as the phone's own, and the Ring tab's last card clears the floating tab bar (issue 178)."""

from pathlib import Path

APP = Path(__file__).resolve().parents[1] / "ios" / "RingDiary" / "RingDiary"


def test_every_stored_unit_choice_starts_as_the_phones():
    found = 0
    for path in APP.rglob("*.swift"):
        for line in path.read_text(encoding="utf-8").splitlines():
            if "@AppStorage(UnitSystem.storageKey)" in line:
                found += 1
                assert line.rstrip().endswith("= UnitSystem.phoneDefault.rawValue"), f"{path.name}: {line.strip()}"
    assert found == 9
    coverage = (APP / "TrendsScreen.swift").read_text(encoding="utf-8")
    coverage = coverage[coverage.index("struct DataCoverageCard"):]
    assert "units: UnitSystem.from(raw: unitSystemRaw))" in coverage and "g.cell(id: selectedID)" in coverage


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
