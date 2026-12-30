"""\"Why this score?\" (cleaner look, part 2): Readiness as points per part. The rules are RingDiaryCore's
(ScorePointsTests); this file checks that the points use the scores' own weights, that the screen only shares
out a score already worked out, and that the docs say so."""
import re
from pathlib import Path

HERE = Path(__file__).resolve().parent.parent
APP = HERE / "ios" / "RingDiary" / "RingDiary"
CORE = HERE / "ios" / "RingDiaryCore" / "Sources" / "RingDiaryCore"
SCORES_SWIFT = HERE / "ios" / "RingKit" / "Sources" / "RingScores" / "Scores.swift"


def _code(path):
    """A file without its // or # comments."""
    lines = path.read_text().splitlines()
    mark = "#" if path.suffix == ".py" else "//"
    return "\n".join(line.split(mark, 1)[0] for line in lines)


def _points_weights():
    code = _code(CORE / "ScorePoints.swift")
    table = code[code.index("static let weights"):]
    table = table[:table.index("\n    ]")]
    return {name: int(weight) for name, weight in re.findall(r'"(\w+)": (\d+)', table)}


def test_the_points_use_the_weights_of_both_score_engines():
    weights = _points_weights()
    assert len(weights) == 13
    # RingKit: ("resting_hr", restingPart, 25),
    swift = dict()
    for name, weight in re.findall(r'\("(\w+)", [^\n]*, (\d+)\),\s*$', _code(SCORES_SWIFT), flags=re.M):
        swift[name] = int(weight)
    assert swift == weights
    # reference/scores.py: "resting_hr": (part["resting_hr"], 25),
    python = dict()
    for name, weight in re.findall(r'"(\w+)": \([^\n]*, (\d+)\),\s*$', _code(HERE / "reference" / "scores.py"), flags=re.M):
        python[name] = int(weight)
    assert python == weights


def test_the_sheet_only_shares_out_the_score_on_the_page():
    points = _code(CORE / "ScorePoints.swift")
    for word in ["import SQLite", "RingKit", "UserDefaults", "FileManager", "URLSession"]:
        assert word not in points, word
    sheet = _code(APP / "ScorePointsSheet.swift")
    for part in ["ForEach(points.rows)", "row.line", "points.totalLine", "points.summary", "request.usual.map", "$0.detail",
                 "request.notCompared",
                 "ExplainerText.footer", ".accessibilityLabel(row.spoken)"]:
        assert part in sheet, part
    # One complete explanation from Core, with no second comparison appended in the view.
    assert "request.usual.map({ $0.detailForSheet }) ?? request.notCompared" in sheet
    assert "$0.line" not in sheet
    # No sentence of its own about health: the words are the core's and the explainer's footer.
    for word in ["diagnos", "treat", "normal", "healthy"]:
        assert word not in sheet.lower(), word
    cards = _code(APP / "DashboardCards.swift")
    assert "ScorePoints.compute(score: lead.score," in cards
    assert "let lead = scores.first, !lead.inProgress, let block = leadBlock" in cards
    # Privacy mode (placeholders on the page): the sheet with its numbers is not offered.
    assert "guard !redactionReasons.contains(.placeholder)," in cards
    # The sheet opens on past days too, so its total is never called "Today".
    assert 'Text("Total")' in sheet and 'Text("Today")' not in sheet
    assert 'Text("Why this score?")' in cards
    assert "ScorePointsSheet(request: r)" in cards
    # The score cards keep their contributor bars.
    assert cards.count("ContributorRow(name: DashboardWording.partLabel(part.name)") == 2
    assert "leadBlock: page.readiness," in _code(APP / "TodayView.swift")


def test_the_docs_say_what_the_sheet_does():
    for name in ["README.md", "CHANGELOG.md", "docs/IPHONE.md"]:
        assert "Why this score?" in (HERE / name).read_text(), name
    iphone = (HERE / "docs" / "IPHONE.md").read_text()
    assert "HRV balance 19 of 25 points" in iphone and "84 of 100 points" in iphone
    assert "changes none" in iphone


def test_the_overnight_sentence_reads_only_what_the_page_already_has():
    cards = _code(APP / "DashboardCards.swift")
    assert "OvernightChange.sentence(" in cards
    assert "nights: trends.map { OvernightChange.Night(iso: $0.iso, asleepMinutes: $0.asleepMinutes) }" in cards
    # The 1 to 28 day cut-off is by date, in the core, before missing nights are dropped.
    assert "(1...windowNights).contains(daysBack)" in _code(CORE / "OvernightChange.swift")
    assert "guard let dayISO, usualWindowLoaded, let day = trends.first" in cards
    # What held the score up comes from the parts of the score on the page (OvernightUnderReadinessTests, issue 241).
    assert "readiness: day.readiness == scores.first?.score ? day.readiness : nil,\n            parts: leadBlock?.parts.map { (name: $0.name, value: $0.value) } ?? []," in cards
    assert "flagged: leadBlock?.flagged ?? [], asksAboutRingFit: leadBlock?.asksAboutRingFit ?? false," in cards
    assert "asksAboutRingFit: s.readiness.ranges.map { Scores.asksAboutRingFit($0.restingHR) } ?? false," in _code(APP / "DashboardData.swift")
    # Under "Learning your usual range: 7 of 28 nights" it says "your range so far".
    assert "basis: leadBlock?.basis, learning: learning != nil," in cards
    for name in ["OvernightChange.swift", "OvernightUnderReadiness.swift"]:
        change = _code(CORE / name)
        for word in ["import SQLite", "RingKit", "UserDefaults", "FileManager", "URLSession"]:
            assert word not in change, word
    for name in ["CHANGELOG.md", "docs/IPHONE.md"]:
        assert "You slept 32 minutes longer than your usual." in (HERE / name).read_text(), name
