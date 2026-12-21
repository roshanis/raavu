"""Issue 182: chart numbers and title values are not cut at the largest text sizes.

The y axis label column grows with the text size to fit the usual widest labels in the app's chart number
format (`AxisColumn` in RingDiaryCore, with Swift tests), one width for every chart so stacked plots still
line up; the plot gives up the extra. A chart title's value moves under the title when the two don't fit
on one line. The column and the date axes are measured at each chart view's own text size and Bold Text
(`AxisText`, from the view's environment), never from app-wide UIKit state.
"""

import re
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
APP = ROOT / "ios" / "RingDiary" / "RingDiary"
CORE = ROOT / "ios" / "RingDiaryCore" / "Sources" / "RingDiaryCore"
DESIGN = (APP / "DesignSystem.swift").read_text(encoding="utf-8")


def _function(code: str, opener: str) -> str:
    start = code.index(opener)
    return code[start:code.index("\n}\n", start) + 3]


def test_the_app_column_matches_core():
    base = re.search(r"public static let base = ([\d.]+)", (CORE / "DayAxis.swift").read_text(encoding="utf-8"))
    assert base and float(base.group(1)) == 40.0
    assert re.search(r"^let axisLabelColumn: CGFloat = 40$", DESIGN, re.M)


def _views(code: str):
    """(name, body) of every top-level struct in a Swift file."""
    for m in re.finditer(r"^(?:private |fileprivate )?struct (\w+)[^\n]*\{\n", code, re.M):
        yield m.group(1), code[m.start():code.index("\n}\n", m.start()) + 3]


def test_the_axis_is_measured_from_the_views_environment():
    axis = DESIGN[DESIGN.index("struct AxisText: Equatable {"):]
    axis = axis[:axis.index("\n}\n") + 3]
    assert "init(typeSize: DynamicTypeSize, legibility: LegibilityWeight?)" in axis
    assert "self.bold = legibility == .bold" in axis
    assert "var font: UIFont { axisDateFont(typeSize, bold: bold) }" in axis
    assert "AxisColumn.width(samples: AxisColumn.samples, measure: { axisDateWidth($0, font: font) })" in axis
    assert "var plotInset: Double { NightAxis.plotInset + Double(columnWidth - axisLabelColumn) }" in axis
    # No app-wide text size or Bold Text: a view's own environment (or a preview's) is what counts.
    for path in sorted(APP.glob("*.swift")):
        code = path.read_text(encoding="utf-8")
        for stale in ("UIApplication.shared.preferredContentSizeCategory", "UIAccessibility.isBoldTextEnabled",
                      "axisColumnWidth", "axisPlotInset", ".frame(width: axisLabelColumn"):
            assert stale not in code, f"{path.name}: {stale}"


def test_every_chart_view_passes_its_own_text_size_and_weight():
    uses = ("dashYAxis(", "dayAxis(", "nightLabelRoom(", "axisText.columnWidth", "clockAxis(", "batteryAxis(",
            "thinnedLabels(")
    views = []
    for path in sorted(APP.glob("*.swift")):
        if path.name == "DesignSystem.swift":
            continue
        for name, body in _views(path.read_text(encoding="utf-8")):
            if not any(u in body for u in uses):
                continue
            views.append(name)
            assert "@Environment(\\.dynamicTypeSize) var typeSize" in body, name
            assert "@Environment(\\.legibilityWeight) var legibilityWeight" in body, name
            assert "private var axisText: AxisText { AxisText(typeSize: typeSize, legibility: legibilityWeight) }" in body, name
            calls = len(re.findall(r"\b(?:dashYAxis|dayAxis|nightLabelRoom|clockAxis|nightClockAxis|batteryAxis|thinnedLabels)\(", body))
            assert calls == len(re.findall(r"text: axisText\)", body)), name
    assert set(views) >= {"LastNightCard", "ActivityCard", "SeriesChart", "ScoreTrendRow", "TrendChart",
                          "StepsTrend", "BatteryHistory", "SleepNightsPicture", "WeekStrip"}, views


def test_every_label_column_uses_the_grown_width_and_shrinks_long_labels():
    y = _function(DESIGN, "func dashYAxis(_ ticks: [Double], text: AxisText, format: @escaping (Double) -> String)")
    assert "let width = text.columnWidth" in y and ".frame(width: width, alignment: .leading)" in y
    # "7 h 30 m" (no-break spaces) and "12,000" are wider than the samples: they shrink, never end in "…".
    assert ".minimumScaleFactor(0.6)" in y
    # Codex: the hypnogram's stage names have their own frame, outside dashYAxis: it must be the same grown
    # column, so the two night plots line up, and no app label column is a fixed number.
    cards = (APP / "DashboardCards.swift").read_text()
    stages = cards[cards.index("Text(Self.rowLabel(d))"):][:600]
    assert ".frame(width: axisText.columnWidth, alignment: .leading)" in stages
    assert ".minimumScaleFactor(0.6)" in stages
    for path in sorted(APP.glob("*.swift")):
        assert not re.search(r"\.frame\(width: (?:axisLabelColumn|36|40)\b", path.read_text()), path.name
    assert "plotWidth: Double(chartWidth) - NightAxis.plotInset" not in DESIGN
    assert "plotWidth: Double(chartWidth) - text.plotInset" in DESIGN


def test_a_chart_title_value_moves_under_the_title_instead_of_being_cut():
    title = DESIGN[DESIGN.index("struct ChartTitle: View {"):]
    title = title[:title.index("\n}\n") + 3]
    assert "ViewThatFits(in: .horizontal)" in title
    assert "VStack(alignment: .leading, spacing: Space.xs) {\n                heading\n                valueText" in title
    assert ".lineLimit(1)" not in title and "minimumScaleFactor" not in title
    # Neither line is cut vertically when the card is given a fixed height.
    assert title.count(".fixedSize(horizontal: false, vertical: true)") == 2


def test_time_axis_labels_thin_out_instead_of_running_together():
    """Codex: with the wider column, "00:00" (79 pt at AX3) ran into "06:00" 71 pt away. Every time axis
    keeps all its lines and labels only what fits (`AxisThinning`, Swift tests in AxisThinningTests),
    measured in the view's own font on the chart's real width."""
    thin = _function(DESIGN, "func thinnedLabels<T>(")
    assert "names.map { axisDateWidth($0, font: font) }.max()" in thin
    assert "plotWidth: Double(chartWidth) - text.plotInset" in thin
    assert "AxisThinning.kept(values, step: step)" in thin
    for opener in ("func clockAxis(every hours: Int, domain: ClosedRange<Date>, chartWidth: CGFloat, text: AxisText)",
                   "func nightClockAxis(every hours: Int, domain: ClosedRange<Date>, labelRoom: Double, chartWidth: CGFloat,"):
        body = _function(DESIGN, opener)
        assert "thinnedLabels(" in body and "AxisMarks(values: labels)" in body, opener
        assert body.count("AxisGridLine(") == 1 and "AxisMarks(values: lines)" in body or "NightAxis.lines(" in body
    cards = (APP / "DashboardCards.swift").read_text(encoding="utf-8")
    battery = _function(cards, "func batteryAxis(_ span: ClosedRange<Date>, chartWidth: CGFloat, text: AxisText)")
    assert "thinnedLabels(weeks," in battery and "AxisMarks(values: labels)" in battery and "AxisMarks(values: weeks)" in battery
    assert "clockAxis(every: 6, domain: start...end, chartWidth: chartWidth, text: axisText)" in cards
    assert cards.count("chartWidth: geo.size.width, text: axisText)") == 2   # both night charts
    assert 'thinnedLabels([0.0, 6.0, 12.0, 18.0], positions: [0, 0.25, 0.5, 0.75],' in cards
    assert "clockAxis(every: 6)" not in cards and ".stride(by: .hour" not in DESIGN


def test_a_unit_stays_with_its_number():
    cards = (APP / "DashboardCards.swift").read_text(encoding="utf-8")
    assert cards.count('"\\u{00A0}" + unit') == 2
    assert 'unit.isEmpty ? "" : " " + unit' not in cards


def test_the_other_charts_have_largest_text_screenshots():
    shots = (ROOT / "tools" / "ios_screenshots.sh").read_text(encoding="utf-8")
    assert 'for page in night sleep-need activity day battery-nights; do\n    shot "08f-$page-largest-$look" "$page"' in shots
    start = shots.index('content_size accessibility-extra-extra-extra-large')
    assert start < shots.index('shot "08f-') < shots.index('content_size large', start)
