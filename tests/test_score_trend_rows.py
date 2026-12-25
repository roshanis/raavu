"""Trends' score rows draw what `ScoreTrend` (RingDiaryCore) decides (issue 178, E6). The rules are tested in
ScoreTrendTests; here, that the app draws from them and nothing joins today's unfinished score to the line."""

from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
CARDS = (ROOT / "ios" / "RingDiary" / "RingDiary" / "DashboardCards.swift").read_text(encoding="utf-8")


def _view(name, following):
    return CARDS[CARDS.index(f"struct {name}: View {{"):CARDS.index(f"struct {following}: View {{")]


def test_the_score_row_draws_the_finished_days_and_todays_dot_apart():
    row = " ".join(_view("ScoreTrendRow", "ScoresTrendCard").split())
    assert "ScoreTrend(scores: days.map(value), labels: days.map(\\.label), inProgress: inProgress)" in row
    assert "trendPoints(zip(days, row.finished)" in row
    assert "DashLine(points: finished, color: color)" in row
    assert "LineMark" not in row, "only DashLine draws a line, and it has the finished days alone"
    # Today's dot: a filled circle with the card's colour in its middle, both at today's own value.
    assert ('if let dot = row.todayDot, let day = days.last?.label { '
            'PointMark(x: .value("X", day), y: .value("Value", dot)) .foregroundStyle(color) .symbolSize(64) '
            'PointMark(x: .value("X", day), y: .value("Value", dot)) .foregroundStyle(Surface.card) .symbolSize(22) }') in row
    assert "value: row.title(chosen: scrub)" in row and ".accessibilityValue(row.spoken)" in row
    assert ".chartYScale(domain: row.domain)" in row and "dashYAxis(row.ticks," in row


def test_the_steps_chart_says_and_fades_what_the_rules_decide():
    steps = " ".join(_view("StepsTrend", "SleepNightsPicture").split())
    assert ("StepsTrendDays(steps: days.map(\\.steps), labels: days.map(\\.label), inProgress: inProgress)" in steps)
    assert "value: trend.title(chosen: scrub)" in steps and ".accessibilityValue(trend.spoken)" in steps
    assert "trend.isFaded(b.id) ? inProgressOpacity(colorScheme) : 1" in steps
    assert "days.enumerated().compactMap { k, d in d.steps.map { Bar(id: k," in steps
    # The view decides nothing itself: `inProgress` is only handed on.
    assert "inProgress &&" not in steps and "inProgress ?" not in steps and "so far" not in steps.split("var body")[1]


def test_the_scores_card_has_its_screenshots():
    shots = (ROOT / "tools" / "ios_screenshots.sh").read_text(encoding="utf-8")
    assert 'shot "08a3-trends-scores-$look" trends-scores ' in shots
    assert 'shot "08a4-trends-scores-low-$look" trends-scores-low ' in shots
    assert 'shot "08e3-trends-scores-low-largest-$look" trends-scores-low ' in shots
    assert 'shot "08e2-trends-scores-largest-$look" trends-scores\n' in shots
    trends = (ROOT / "ios" / "RingDiary" / "RingDiary" / "TrendsScreen.swift").read_text(encoding="utf-8")
    assert '.id("trends-scores")' in trends and 'screen == "trends-scores"' in trends
    low = trends[trends.index("private func sampleLowActivity("):trends.index("@ViewBuilder func content(")]
    assert "#if DEBUG && targetEnvironment(simulator)" in low and "model.isDemo" in low and "[80, 5, 70, 1]" in low
