"""The Ring tab says what is needed of the battery and no more (issue 231, "too much info"): the level, the
drain, the time left and "Charge soon". No chart, no list of nights, no drain details."""

from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
APP = ROOT / "ios" / "RingDiary" / "RingDiary"
RING = (APP / "RingScreen.swift").read_text(encoding="utf-8")


def test_the_ring_tab_has_no_battery_history():
    page = RING[RING.index("struct RingScreen: View {"):RING.index("struct RingStatusHeader: View {")]
    assert page.count("Section {") == 2 and page.count("RingStatusHeader(battery: dash.index?.battery)") == 1
    assert "RingSettingsSection()" in page
    every = "".join(p.read_text(encoding="utf-8") for p in sorted(APP.glob("*.swift")))
    for gone in ("BatteryHistory", "BatteryNight", "Battery history", "Drain details", "battery-nights"):
        assert gone not in every, gone


def test_the_header_keeps_the_level_the_drain_and_the_time_left():
    header = RING[RING.index("struct RingStatusHeader: View {"):]
    for kept in ('StatColumn(label: "Level"', 'StatColumn(label: "Drain"', 'StatColumn(label: "Time left"',
                 "BatteryWording.projection(rate: battery.rate", 'Label("Charge soon"'):
        assert header.count(kept) >= 1, kept
    # The newest of the last sync's reading and the log's last one, each with its own time.
    assert "loggedPercent: battery?.latest?.percent," in header and "loggedISO: battery?.latest?.time.iso" in header
