"""The trend charts' date axis draws only the days it picks.

On an iPhone the 30-day Trends charts drew all 30 dates on top of each other: Swift Charts placed a
label at every day although `AxisMarks(values:)` named only 4. `dayAxis` now checks the picked days
again inside the label, so a day that is not picked has no text wherever Charts puts it.
"""
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
DESIGN = ROOT / "ios" / "RingDiary" / "RingDiary" / "DesignSystem.swift"


def _day_axis() -> str:
    code = DESIGN.read_text()
    start = code.index("func dayAxis(_ labels: [String]) -> some AxisContent {")
    return code[start:code.index("\n}\n", start) + 3]


def test_day_axis_draws_text_only_for_picked_days():
    body = _day_axis()
    assert "let shown = DashboardWording.axisLabels(labels, count: labels.count <= 6 ? labels.count : 4)" in body
    assert "let keep = Set(shown)" in body
    assert "AxisMarks(values: shown)" in body
    assert "if let label = value.as(String.self), keep.contains(label) {" in body
    # One date stays on one line; it never wraps into the next date.
    assert ".lineLimit(1).fixedSize()" in body


def test_every_trend_chart_uses_the_day_axis():
    cards = (ROOT / "ios" / "RingDiary" / "RingDiary" / "DashboardCards.swift").read_text()
    # The score rows, the recovery charts and the steps bars: each sets its x axis with dayAxis.
    assert cards.count(".chartXAxis { dayAxis(days.map(\\.label)) }") == 3


def test_the_30_day_trends_have_a_screenshot():
    shots = (ROOT / "tools" / "ios_screenshots.sh").read_text()
    assert 'shot "08d-trends-30-$look" trends-30 ' in shots
    trends = (ROOT / "ios" / "RingDiary" / "RingDiary" / "TrendsScreen.swift").read_text()
    assert 'if screen == "trends-30" { range = 30 }' in trends
