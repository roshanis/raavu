"""The night charts' time axis (docs/APP-DESIGN.md, "Time axes"): a dashed line at every even hour and a
clock label only where, by the app's estimate, it fits before the right end of the plot. The rule is NightAxis in RingDiaryCore
(tested with `swift test`); these checks pin how the app uses it, the measured figures behind it, and
the sentences that describe it."""
import re
from pathlib import Path

HERE = Path(__file__).resolve().parent.parent
APP = HERE / "ios" / "RingDiary" / "RingDiary"
CORE = HERE / "ios" / "RingDiaryCore" / "Sources" / "RingDiaryCore"
NIGHT_AXIS = (CORE / "NightAxis.swift").read_text()
# The design system: its tokens (Shared/Palette.swift, also compiled into the widget) and the rest.
DESIGN = ((HERE / "ios" / "RingDiary" / "Shared" / "Palette.swift").read_text()
          + (APP / "DesignSystem.swift").read_text())
CARDS = (APP / "DashboardCards.swift").read_text()
DOC = (HERE / "docs" / "APP-DESIGN.md").read_text()
FLAT = " ".join(DOC.split())    # the doc on one line, so a sentence is found however it is wrapped


def code(text):
    """Swift source without // comments, so documentation never counts as code."""
    return "\n".join(line.split("//", 1)[0] for line in text.splitlines())


def function(text, name):
    """The source of the function `name`, from `func name(` to the brace that closes its body."""
    start = re.search(rf"\bfunc {name}\(", text).start()
    depth, k = 0, text.index("{", start)
    while True:
        depth += {"{": 1, "}": -1}.get(text[k], 0)
        if depth == 0:
            return text[start:k + 1]
        k += 1


def doc_comment(text, name):
    """The /// lines right above `func name(` (and its attributes)."""
    lines = text[:re.search(rf"\bfunc {name}\(", text).start()].splitlines()
    out = []
    for line in reversed(lines[:-1] if lines and not lines[-1].strip() else lines):
        s = line.strip()
        if s.startswith("///"):
            out.insert(0, s[3:].strip())
        elif s.startswith("@") or not s:
            if out:
                break
        else:
            break
    return " ".join(out)


# ---------------------------------------------------------------- the app uses the rule

def test_both_night_charts_and_no_other_pass_a_label_room():
    calls = [(p.name, m) for p in sorted(APP.glob("*.swift"))
             for m in re.finditer(r"(?<!func )\bnightClockAxis\(([^)]*\([^)]*\)[^)]*|[^)]*)\)", code(p.read_text()))]
    assert [name for name, _ in calls] == ["DashboardCards.swift", "DashboardCards.swift"]
    for _, m in calls:
        assert "every: 2" in m.group(0) and "labelRoom:" in m.group(0), m.group(0)
    cards = code(CARDS)
    for chart, height in (("hypnogram", "chartHeight"), ("overnightChart", "hrHeight")):
        body = function(cards, chart)
        # The width of this chart, read by a GeometryReader of the chart's own height, gives its room.
        assert body.count("nightClockAxis(") == 1, chart
        assert re.search(r"GeometryReader \{ (\w+) in", body), chart
        reader = re.search(r"GeometryReader \{ (\w+) in", body).group(1)
        assert f"labelRoom: nightLabelRoom(chartWidth: {reader}.size.width, labelWidth: axisLabelWidth, text: axisText)" in body, chart
        assert body.count(f".frame(height: {height})") == 2, chart   # the chart and its reader
        assert ".accessibilityLabel(" in body and ".accessibilityValue(" in body, chart
    # The label's width grows with the text size, as its caption2 font does, from NightAxis.labelWidth.
    assert re.search(r"@ScaledMetric\(relativeTo: \.caption2\) var axisLabelWidth: CGFloat = "
                     r"CGFloat\(NightAxis\.labelWidth\)", cards)
    assert "static let axis = Font.caption2.monospacedDigit()" in DESIGN
    # The Through the day charts keep the clock axis (no label room; their labels thin out at large sizes).
    assert "clockAxis(every: 6, domain: start...end, chartWidth: chartWidth, text: axisText)" in cards


def test_night_clock_axis_draws_lines_and_labels_from_night_axis():
    design = code(DESIGN)
    start = design.index("func nightClockAxis(")
    assert design[:start].rstrip().endswith("@AxisContentBuilder")
    assert ("func nightClockAxis(every hours: Int, domain: ClosedRange<Date>, labelRoom: Double, chartWidth: CGFloat,\n"
            "                    text: AxisText) -> some AxisContent") in design
    body = function(design, "nightClockAxis")
    marks = body.split("AxisMarks(")[1:]
    assert len(marks) == 1
    lines = marks[0]
    assert lines.startswith("values: NightAxis.lines(every: hours, domain: domain, calendar: DashboardDates.calendar))")
    assert "AxisGridLine(stroke: StrokeStyle(lineWidth: 1, dash: [2, 3]))" in lines and "AxisValueLabel" not in lines
    # The labels are NightAxis.labels, then thinned so no two touch at the chart's width and text size.
    assert re.search(r"NightAxis\.labels\(every: hours, domain: domain, calendar: DashboardDates\.calendar,"
                     r"\s*labelRoom: labelRoom\)", body)
    assert "thinnedLabels(room," in body
    # The labels are drawn by clockLabels: from their line, whole (never "00…"), not moved by Swift Charts.
    assert body.count("clockLabels(labels)") == 1
    labels = function(design, "clockLabels")
    assert labels.split("AxisMarks(")[1].startswith("values: values)")
    assert "AxisValueLabel(centered: false, anchor: .topLeading, collisionResolution: .disabled)" in labels
    assert "AxisGridLine" not in labels
    assert "Text(DashboardDates.clock(date)).font(DashFont.axis).foregroundStyle(Ink.secondary)\n" in labels
    assert ".fixedSize()" in labels
    # The plot's width is the chart's less text.plotInset (NightAxis.plotInset at the default text size, grown
    # with the label column); the room is NightAxis.labelRoom.
    room = function(design, "nightLabelRoom")
    assert "NightAxis.labelRoom(labelWidth: Double(labelWidth), gap: NightAxis.labelGap," in room
    assert "plotWidth: Double(chartWidth) - text.plotInset)" in room
    assert "var plotInset: Double { NightAxis.plotInset + Double(columnWidth - axisLabelColumn) }" in design


def test_the_old_edge_rule_is_gone_from_the_app():
    for path in sorted(APP.glob("*.swift")):
        text = path.read_text()
        assert "nightAxisEdge" not in text and "nightAxisHours" not in text, path.name
    assert "nightAxisEdge" not in DOC and "nightAxisHours" not in DOC


# ---------------------------------------------------------------- the measured figures

def constant(name):
    m = re.search(rf"public static let {name}: Double = (\d+(?:\.\d+)?)\n", NIGHT_AXIS)
    return float(m.group(1))


def comment_above(name):
    lines = NIGHT_AXIS[:NIGHT_AXIS.index(f"public static let {name}:")].splitlines()
    out = []
    for line in reversed(lines[:-1]):
        if not line.strip().startswith("///"):
            break
        out.insert(0, line.strip()[3:].strip())
    return " ".join(out)


def test_the_constants_are_the_figures_in_their_comments():
    width, gap, inset = constant("labelWidth"), constant("labelGap"), constant("plotInset")
    # "measured 88 to 89 pixels (29.3 to 29.7 points); rounded up to 30"
    c = comment_above("labelWidth")
    m = re.search(r"measured (\d+) to (\d+) pixels \((\d+\.\d) to (\d+\.\d) points\); rounded up to (\d+)", c)
    assert m, c
    assert abs(int(m.group(1)) / 3 - float(m.group(3))) < 0.05 and abs(int(m.group(2)) / 3 - float(m.group(4))) < 0.05
    assert float(m.group(5)) == width and float(m.group(4)) <= width < float(m.group(4)) + 1
    # "the 5 points ... (14 to 15 pixels at 3x), plus 3 to spare"
    c = comment_above("labelGap")
    m = re.search(r"the (\d+) points a screenshot.*?\((\d+) to (\d+) pixels at 3x\), plus (\d+) to spare", c)
    assert m, c
    assert int(m.group(1)) + int(m.group(4)) == gap and int(m.group(3)) / 3 == int(m.group(1))
    # "the 40-point label column ... plus 6 ... measured 4.4 points"
    c = comment_above("plotInset")
    m = re.search(r"the (\d+)-point label column.*?plus (\d+) for the space.*?measured (\d+\.\d) points", c)
    assert m, c
    assert int(m.group(1)) + int(m.group(2)) == inset and float(m.group(3)) <= int(m.group(2))
    # The column is the app's own.
    assert re.search(rf"let axisLabelColumn: CGFloat = {m.group(1)}\n", DESIGN)


def test_the_design_doc_gives_the_same_figures():
    width, gap, inset = constant("labelWidth"), constant("labelGap"), constant("plotInset")
    m = re.search(r"a (\d+)pt label \(grown with the text size\) and an (\d+)pt gap \(the (\d+)pt seen, plus (\d+)pt "
                  r"to spare\), on a plot as wide as the chart less (\d+)pt at the default text size \(the (\d+)pt label column and (\d+)pt "
                  r"beside it, where about (\d+\.\d)pt is seen\)", FLAT)
    assert m, "the Time axes sentence of docs/APP-DESIGN.md"
    w, g, seen, spare, i, column, beside = (int(x) for x in m.groups()[:7])
    assert (w, g, i) == (width, gap, inset)
    assert seen + spare == g and column + beside == i
    # The space seen beside the column is the figure in NightAxis.plotInset's comment, and within the allowance.
    assert f"measured {m.group(8)} points" in comment_above("plotInset") and float(m.group(8)) <= beside
    assert re.search(rf"let axisLabelColumn: CGFloat = {column}\n", DESIGN)
    # The doc and the code name the same rule.
    for name in ("`nightClockAxis`", "`NightAxis.lines`", "`NightAxis.labels`"):
        assert name in FLAT, name
    assert "Screenshots of the Last night and Through the day cards show each clock label starting just to the " \
        "right of its dashed line (5pt on the Last night card) and running to the right." in FLAT
    assert seen == 5
    # Which hours get a line, and which end needs the room.
    assert "draw a dashed line at every even hour of their shared time domain (`NightAxis.lines`) and a label only " \
        "at an hour with room for it before the right end of the plot, by the app's estimate (`NightAxis.labels`)" \
        in FLAT
    assert "No room is asked at the left end." in FLAT


# ---------------------------------------------------------------- no "centred under"

def comment_blocks(text):
    """Each run of consecutive // comment lines in a Swift file, as one string."""
    blocks, cur = [], []
    for line in text.splitlines():
        s = line.strip()
        if s.startswith("//"):
            cur.append(s.lstrip("/").strip())
        elif cur:
            blocks.append(" ".join(cur))
            cur = []
    if cur:
        blocks.append(" ".join(cur))
    return blocks


def paragraphs(text):
    """Each paragraph or list item of a Markdown file, as one string."""
    out, cur = [], []
    for line in text.splitlines():
        if not line.strip() or re.match(r"\s*([-*]|\d+\.) ", line):
            if cur:
                out.append(" ".join(cur))
            cur = [line.strip()] if line.strip() else []
        else:
            cur.append(line.strip())
    if cur:
        out.append(" ".join(cur))
    return out


def test_no_clock_label_is_said_to_be_centred_under_its_line():
    # A screenshot shows each clock label starting just to the right of its line, so no comment or doc
    # may say a clock (hour) label is centred under its line or gridline.
    said = re.compile(r"(?i)centred under (its|the|their) (grid)?lines?")
    about_clock = re.compile(r"(?i)\b(clock|hours?)\b")
    texts = [(p, comment_blocks(p.read_text())) for p in sorted((HERE / "ios").rglob("*.swift"))
             if ".build" not in p.parts]
    texts += [(p, paragraphs(p.read_text())) for p in [*sorted((HERE / "docs").rglob("*.md")), HERE / "README.md"]]
    checked = 0
    for path, blocks in texts:
        for block in blocks:
            checked += 1
            if said.search(block):
                assert not about_clock.search(block), f"{path.relative_to(HERE)}: {block}"
    assert checked > 100
    # The two clock axes' own comments say where the label is.
    for name in ("clockAxis", "nightClockAxis"):
        assert "centred" not in doc_comment(DESIGN, name), name
    assert "starting just to the right of its line" in doc_comment(DESIGN, "clockAxis")
    assert "starts just to the right of its line" in doc_comment(DESIGN, "nightClockAxis")
    assert "centred" not in NIGHT_AXIS
