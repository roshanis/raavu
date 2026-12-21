"""Issue 182: chart numbers and title values are not cut at the largest text sizes.

The y axis label column grows with the text size to fit the usual widest labels in this phone's own number
format (`AxisColumn` in RingDiaryCore, with Swift tests), one width for every chart so stacked plots still
line up; the plot gives up the extra. A chart title's value moves under the title when the two don't fit
on one line. Date axes are measured in the view's own Bold Text weight.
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


def test_every_label_column_uses_the_grown_width():
    width = _function(DESIGN, "var axisColumnWidth: CGFloat {")
    assert "AxisColumn.width(samples: AxisColumn.samples, measure: { axisDateWidth($0, font: font) })" in width
    for name in ("DesignSystem.swift", "DashboardCards.swift", "TodayView.swift", "TrendsScreen.swift"):
        code = (APP / name).read_text(encoding="utf-8")
        assert ".frame(width: axisLabelColumn" not in code, name
    assert "plotWidth: Double(chartWidth) - NightAxis.plotInset" not in DESIGN


def test_a_chart_title_value_moves_under_the_title_instead_of_being_cut():
    title = DESIGN[DESIGN.index("struct ChartTitle: View {"):]
    title = title[:title.index("\n}\n") + 3]
    assert "ViewThatFits(in: .horizontal)" in title
    assert "VStack(alignment: .leading, spacing: Space.xs) {\n                heading\n                valueText" in title
    assert ".lineLimit(1)" not in title and "minimumScaleFactor" not in title
