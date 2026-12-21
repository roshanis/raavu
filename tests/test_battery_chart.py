"""The Ring tab's battery chart breaks across missing days (issue 178, E5). The points, their segments and the
words are Swift (`BatteryWording.levelPoints`, tests in DashboardTests; the "charge soon" rule in RingKit's
RingScoresModuleTests); here, that the app draws those points and nothing in between changes them."""

import re
from pathlib import Path

APP = Path(__file__).resolve().parents[1] / "ios" / "RingDiary" / "RingDiary"


def _part(name: str, start: str, end: str) -> str:
    text = (APP / name).read_text(encoding="utf-8")
    text = text[text.index(start):]
    text = text[:text.index(end)]
    return " ".join(re.sub(r"//.*", "", text).split())


def test_the_page_keeps_the_points_segments():
    page = _part("DashboardData.swift", "init(_ b: BatteryOverview) {", "label = b.label")
    assert "BatteryWording.levelPoints(dated.map { (time: $0.time, value: $0.value) })" in page
    assert "ChartPoint(id: $0, time: $1.1.time, value: $1.1.value, iso: $1.0.iso, segment: $1.1.segment)" in page
    assert page.count("segment") == 2 and "levels = points" in page


def test_the_line_and_the_fill_draw_the_same_segments():
    chart = _part("DashboardCards.swift", "private var levelChart: some View {", "private var drainChart: some View {")
    assert "let points = battery.levels.map { LinePoint(id: $0.id, x: $0.time, y: $0.value, segment: $0.segment) }" in chart
    assert "DashLine(points: points, color: Metric.battery, interpolation: .linear)" in chart
    assert "ForEach(battery.levels) { p in AreaMark(" in chart
    assert 'series: .value("Segment", p.segment))' in chart
    # The shared line: one series per segment, and a dot for a reading alone in its segment.
    line = _part("DesignSystem.swift", "struct DashLine<", "/// Where a chart's selection crosshair is")
    assert 'LineMark(x: .value("X", p.x), y: .value("Value", p.y), series: .value("Segment", p.segment))' in line
    assert "return points.filter { counts[$0.segment] == 1 }" in line and "ForEach(lonely) { p in PointMark(" in line


def test_the_title_and_voiceover_share_one_hint():
    cards = _part("DashboardCards.swift", "struct BatteryHistory: View {", "private var drainChart: some View {")
    assert "BatteryWording.latestLevel($0.value, chargeSoon: battery.chargeSoonAtLastLevel)" in cards
    assert "BatteryWording.levelValueSpoken(battery.levels.map(\\.value), chargeSoon: battery.chargeSoonAtLastLevel)" in cards
    assert "battery.warn" not in cards
