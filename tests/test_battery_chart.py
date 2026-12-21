"""The Ring tab's battery chart breaks across missing days (issue 178, E5). The rule itself is Swift
(`BatteryWording.levelSegments`, tests in DashboardTests); here, that the chart uses it for line and fill."""

from pathlib import Path

APP = Path(__file__).resolve().parents[1] / "ios" / "RingDiary" / "RingDiary"


def test_the_level_line_and_fill_both_use_the_segments():
    cards = (APP / "DashboardCards.swift").read_text(encoding="utf-8")
    chart = cards[cards.index("private var levelChart: some View {"):cards.index("private var drainChart: some View {")]
    assert "segment: $0.segment)" in chart and "segment: 0" not in chart
    area = chart[chart.index("AreaMark("):chart.index(".foregroundStyle(LinearGradient")]
    assert 'series: .value("Segment", p.segment)' in area
    data = (APP / "DashboardData.swift").read_text(encoding="utf-8")
    page = data[data.index("init(_ b: BatteryOverview) {"):]
    assert "BatteryWording.levelSegments(points.map(\\.time))" in page[:page.index("label = b.label")]
