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
    # Chart labels only: other controls may well be 36 or 40 points wide.
    for path in sorted(APP.glob("*.swift")):
        code = path.read_text()
        assert ".frame(width: axisLabelColumn" not in code, path.name
        labels = [code[s:e] for opener in (".chartXAxis {", ".chartYAxis {", "AxisValueLabel(", "func dashYAxis(")
                  for s, e in _blocks(code, opener)]
        if "Text(Self.rowLabel(d))" in code:
            labels.append(code[code.index("Text(Self.rowLabel(d))"):][:600])
        for label in labels:
            assert not re.search(r"\.frame\(width: (?:36|40)\b", label), path.name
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
    assert "plotWidth: Double(chartWidth) - text.plotInset, placement: placement)" in thin
    assert "AxisThinning.shown(values, positions: positions, labelWidth: widest," in thin
    labels = _function(DESIGN, "func clockLabels(_ values: [Date])")
    assert "AxisValueLabel(centered: false, anchor: .topLeading, collisionResolution: .disabled)" in labels
    assert ".fixedSize()" in labels
    # Codex: assert the gridlines and each chart's size input on their own, not one or the other.
    clock = _function(DESIGN, "func clockAxis(every hours: Int, domain: ClosedRange<Date>, chartWidth: CGFloat, text: AxisText)")
    night = _function(DESIGN, "func nightClockAxis(every hours: Int, domain: ClosedRange<Date>, labelRoom: Double, chartWidth: CGFloat,")
    for body in (clock, night):
        assert body.count("AxisGridLine(stroke: StrokeStyle(lineWidth: 1, dash: [2, 3]))") == 1
        assert "chartWidth: chartWidth, text: text)" in body
        assert body.count("clockLabels(labels)") == 1 and "AxisValueLabel(" not in body
    assert "let lines = NightAxis.lines(every: hours, domain: domain, calendar: DashboardDates.calendar)" in clock
    assert "AxisMarks(values: lines) {" in clock
    assert "AxisMarks(values: NightAxis.lines(every: hours, domain: domain, calendar: DashboardDates.calendar)) {" in night
    assert "let room = NightAxis.labels(every: hours, domain: domain" in night
    cards = (APP / "DashboardCards.swift").read_text(encoding="utf-8")
    battery = _function(cards, "func batteryAxis(_ span: ClosedRange<Date>, chartWidth: CGFloat, text: AxisText)")
    assert "thinnedLabels(weeks," in battery and "AxisMarks(values: labels)" in battery and "AxisMarks(values: weeks)" in battery
    # Codex: the date shown is the one measured (formatting the date again in the view gave another day in
    # another time zone), centred labels stay inside both edges, and Charts doesn't move or cut them.
    assert "names: names, chartWidth: chartWidth, text: text, placement: .centred)" in battery
    assert "let date = value.as(Date.self), let i = weeks.firstIndex(of: date)" in battery
    assert "Text(names[i])" in battery and "Text(date, format:" not in battery
    assert "collisionResolution: .disabled" in battery and ".fixedSize()" in battery
    assert "clockAxis(every: 6, domain: start...end, chartWidth: chartWidth, text: axisText)" in cards
    assert cards.count("chartWidth: geo.size.width, text: axisText)") == 2   # both night charts
    assert 'thinnedLabels([0.0, 6.0, 12.0, 18.0], positions: [0, 0.25, 0.5, 0.75],' in cards
    steps = cards[cards.index('thinnedLabels([0.0, 6.0, 12.0, 18.0]'):][:600]
    assert "AxisValueLabel(centered: false, anchor: .topLeading, collisionResolution: .disabled)" in steps
    assert ".fixedSize()" in steps
    assert "clockAxis(every: 6)" not in cards and ".stride(by: .hour" not in DESIGN


def test_annotations_stay_inside_the_plot():
    """Codex: at AX5 "now" at 23:30 ran into "3,000": it is kept inside the plot across, and inside the
    chart's frame up and down."""
    cards = (APP / "DashboardCards.swift").read_text(encoding="utf-8")
    now = cards[cards.index('RuleMark(x: .value("Now", now))'):][:700]
    assert "overflowResolution: .init(x: .fit(to: .plot), y: .fit(to: .chart))" in now


def test_the_average_line_number_is_never_in_the_plot():
    """Codex (PR 189): inside the plot, "14-day avg 54" printed over the lowest point's "54" when the two
    values were equal or close. The number moved to its own row under the chart."""
    cards = (APP / "DashboardCards.swift").read_text(encoding="utf-8")
    chart = _function(cards, "    private func overnightChart(low: ChartPoint?) -> some View {".lstrip())
    rule = chart[chart.index('RuleMark(y: .value("14-day average", usual))'):]
    rule = rule[:rule.index("if let low {")]
    assert ".annotation(" not in rule and "14-day avg" not in rule
    plot_end = chart.index(".frame(height: hrHeight)\n            if let usual { AverageLineKey(value: usual) }")
    assert plot_end < chart.index("ChartCaption(DashboardWording.Caption.overnightHR)")
    key = _function(cards, "struct AverageLineKey: View {")
    assert '"14-day avg\\u{00A0}\\(DashboardWording.number(value, decimals: 0))"' in key
    assert "dash: [3, 3]" in key   # the same dash as the line it explains
    assert ".lineLimit(" not in key and "minimumScaleFactor" not in key   # wraps at the largest sizes, never cut
    # The lowest point's number stays under its dot; nothing else is written in the plot.
    assert chart.count(".annotation(") == 1


def test_a_unit_stays_with_its_number():
    cards = (APP / "DashboardCards.swift").read_text(encoding="utf-8")
    assert cards.count('"\\u{00A0}" + unit') == 2
    assert '"\\u{00A0}%/h"' in cards and '+ " %/h"' not in cards
    core = (ROOT / "ios" / "RingDiaryCore" / "Sources" / "RingDiaryCore" / "Dashboard.swift").read_text(encoding="utf-8")
    assert '"Lowest \\(number(bpm, decimals: 0))\\u{00A0}bpm"' in core
    assert 'unit.isEmpty ? "" : " " + unit' not in cards


def test_the_other_charts_have_largest_text_screenshots():
    shots = (ROOT / "tools" / "ios_screenshots.sh").read_text(encoding="utf-8")
    assert ('for page in chart-stages chart-overnight-hr chart-sleep-need chart-steps day battery-nights; do\n'
            '    shot "08f-$page-largest-$look" "$page"') in shots
    # Codex: each shot scrolls to the chart itself (its whole plot and axes), not to its card.
    cards = (APP / "DashboardCards.swift").read_text(encoding="utf-8")
    for chart in ("chart-stages", "chart-overnight-hr", "chart-steps", "chart-sleep-need"):
        assert cards.count(f'.id("{chart}")') == 1, chart
    # The overnight shot starts at the module's title, not at the plot under it (run 646 cut the title off).
    overnight = _function(cards, "@ViewBuilder private var overnightHeartRate: some View")
    assert '.id("chart-overnight-hr")' in overnight
    today = (APP / "TodayView.swift").read_text(encoding="utf-8")
    scroll = _function(today, "func demoScroll(_ proxy: ScrollViewProxy) async")
    assert '"chart-stages", "chart-overnight-hr", "chart-steps", "chart-sleep-need"]' in scroll
    assert 'screen == "activity" || screen == "day" || screen == "chart-steps"' in scroll
    assert 'if screen.hasPrefix("chart-") {' in scroll   # a second scroll once the cards above are measured
    assert "default: proxy.scrollTo(screen, anchor: .top)" in scroll
    start = shots.rindex('content_size accessibility-extra-extra-extra-large', 0, shots.index('shot "08f-'))
    assert start < shots.index('shot "08f-') < shots.index('content_size large', start)


def _blocks(code: str, opener: str):
    """(start, end) of every `opener {` ... matching `}` in the code (braces counted, strings ignored)."""
    at = 0
    while (start := code.find(opener, at)) != -1:
        i = code.index("{", start)
        depth = 0
        for j in range(i, len(code)):
            if code[j] == "{":
                depth += 1
            elif code[j] == "}":
                depth -= 1
                if depth == 0:
                    break
        yield start, j + 1
        at = j + 1


OBSERVER = "\n.onGeometryChange(for: CGFloat.self) { $0.size.width } action: { chartWidth = $0 }"


def test_every_chart_measures_the_width_its_axis_is_given():
    """Codex (PR 189): removing one chart's width observer, or passing `chartWidth: 0`, left every test
    green, and at zero width the clock keeps every label. Each x axis that takes a width gets it from its
    own chart: the next modifier after its `.chartXAxis` measures that chart, or a GeometryReader around
    it gives `geo.size.width`."""
    seen = 0
    for path in sorted(APP.glob("*.swift")):
        code = path.read_text(encoding="utf-8")
        assert not re.search(r"chartWidth: (?:\d|CGFloat\(|\.zero)", code), path.name
        for start, end in _blocks(code, ".chartXAxis {"):
            axis = code[start:end]
            widths = re.findall(r"chartWidth: ([\w.]+)", axis)
            if not widths:
                continue
            seen += 1
            line = code[code.rindex("\n", 0, start) + 1:start]
            assert set(widths) in ({"chartWidth"}, {"geo.size.width"}), (path.name, widths)
            if widths[0] == "chartWidth":
                assert code.startswith("\n" + line + OBSERVER[1:], end), (path.name, axis[:80])
            else:
                reader = code.rfind("GeometryReader { geo in", 0, start)
                assert reader != -1 and code.count("Chart {", reader, start) == 1, (path.name, axis[:80])
    # Steps, battery (2), score rows, recovery, steps trend, week strip, both night charts, steps by hour
    assert seen >= 9, seen


def test_each_time_axis_keeps_its_gridlines():
    """Codex (PR 189): removing the Steps or the Battery gridline passed. Each is checked on its own."""
    cards = (APP / "DashboardCards.swift").read_text(encoding="utf-8")
    grid = "AxisGridLine(stroke: StrokeStyle(lineWidth: 1, dash: [2, 3]))"
    steps = next(cards[s:e] for s, e in _blocks(cards, ".chartXAxis {") if "thinnedLabels([0.0, 6.0, 12.0, 18.0]" in cards[s:e])
    battery = _function(cards, "func batteryAxis(_ span: ClosedRange<Date>, chartWidth: CGFloat, text: AxisText)")
    for name, body, marks in (("steps", steps, "AxisMarks(values: [0.0, 6.0, 12.0, 18.0]) { _ in"),
                              ("battery", battery, "AxisMarks(values: weeks) { _ in")):
        assert body.count(grid) == 1, name
        assert body.index(marks) < body.index(grid) < body.index(marks) + len(marks) + 80, name
