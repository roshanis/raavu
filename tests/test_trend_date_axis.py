"""The trend charts' date axis draws only the dates that fit.

On an iPhone the 30-day Trends charts drew all 30 dates on top of each other: Swift Charts placed a
label at every day although `AxisMarks(values:)` named only 4. Which dates fit, and where the end ones
sit, is decided in RingDiaryCore (`DayAxis.labels`) and tested in Swift (`DayAxisTests`: 30 days give
days 1, 11, 20 and 30 when there is room, large text and long dates give fewer, today always stays, and
no two dates overlap). These checks keep the app wired to it.
"""
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
APP = ROOT / "ios" / "RingDiary" / "RingDiary"
CORE = ROOT / "ios" / "RingDiaryCore"


def _day_axis() -> str:
    code = (APP / "DesignSystem.swift").read_text()
    start = code.index("func dayAxis(_ labels: [String], chartWidth: CGFloat, typeSize: DynamicTypeSize, bold: Bool)")
    return code[start:code.index("\n}\n", start) + 3]


def test_day_axis_asks_core_for_the_dates_that_fit_and_draws_only_those():
    body = _day_axis()
    assert "DayAxis.labels(labels, plotWidth: Double(chartWidth) - axisPlotInset,\n" in body
    # The rooms are DayAxis's defaults (16 into the card padding, none under the y axis column).
    assert "leadingRoom" not in body and "trailingRoom" not in body
    assert "width: { axisDateWidth($0, font: font) }" in body
    assert "AxisMarks(values: placed.map(\\.label))" in body
    # The guard against Charts drawing a label at every day: text only for a picked date.
    assert "if let label = value.as(String.self), let p = byLabel[label] {" in body
    assert ".offset(x: p.shift)" in body
    # Today alone wider than the room shrinks to the width DayAxis gave it instead of running off screen.
    assert ".lineLimit(1).minimumScaleFactor(0.3)" in body
    assert ".frame(width: CGFloat(p.width.rounded(.up)) + 2)" in body


def test_dates_are_measured_in_the_weight_the_system_draws():
    code = (APP / "DesignSystem.swift").read_text()
    start = code.index("func axisDateFont(_ typeSize: DynamicTypeSize, bold: Bool = UIAccessibility.isBoldTextEnabled)")
    body = code[start:code.index("\n}\n", start)]
    assert "t.legibilityWeight = bold ? .bold : .regular" in body
    assert "traitsFrom" not in body   # deprecated: built with the mutation initializer instead
    assert "kMonospacedNumbersSelector" in body
    # The date axes take Bold Text from the view's environment, so turning it on measures again.
    assert "let font = axisDateFont(typeSize, bold: bold)" in _day_axis()


def test_every_day_axis_knows_its_chart_width_and_text_size():
    calls = 0
    for name in ("DashboardCards.swift", "TodayView.swift"):
        code = (APP / name).read_text()
        n = code.count("dayAxis(")
        calls += n
        assert code.count("chartWidth: chartWidth, typeSize: typeSize,\n") == n, name
        assert code.count("bold: legibilityWeight == .bold) }") == n, name
        assert code.count("action: { chartWidth = $0 }") == n, name
    assert calls == 4   # the score rows, the recovery charts, the steps bars and Today's week strip


def test_the_fitting_has_swift_tests():
    tests = (CORE / "Tests" / "RingDiaryCoreTests" / "DayAxisTests.swift").read_text()
    for name in ("testThirtyDaysWithRoomGiveFourDates", "testLargeTextDropsTheMiddleDatesButKeepsBothEnds",
                 "testAShortHistoryLabelsEveryDayOnlyWhenTheyFit", "testTheEndDatesMoveInsideTheCard",
                 "testTheLastDateNeverReachesTheYAxisColumn", "testTodayWiderThanTheWholeRoomIsShrunkToIt",
                 "testEveryWidthAndPlotGivesLabelsThatFit"):
        assert f"func {name}()" in tests, name


def test_the_30_day_trends_have_a_screenshot():
    shots = (ROOT / "tools" / "ios_screenshots.sh").read_text()
    assert 'shot "08d-trends-30-$look" trends-30 ' in shots
    assert 'shot "08e-trends-30-largest-$look" trends-30\n' in shots
    trends = (APP / "TrendsScreen.swift").read_text()
    assert 'if screen == "trends-30" { range = 30 }' in trends
