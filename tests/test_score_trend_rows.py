"""Trends' score rows draw what `ScoreTrend` (RingDiaryCore) decides (issue 178, E6). The rules are tested in
ScoreTrendTests; here, that the app draws from them and nothing joins today's unfinished score to the line."""

from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
CARDS = (ROOT / "ios" / "RingDiary" / "RingDiary" / "DashboardCards.swift").read_text(encoding="utf-8")


def _view(name, following):
    return CARDS[CARDS.index(f"struct {name}: View {{"):CARDS.index(f"struct {following}: View {{")]


def test_the_score_row_draws_the_finished_days_and_todays_dot_apart():
    row = _view("ScoreTrendRow", "ScoresTrendCard")
    assert "trendPoints(zip(days, row.finished)" in row
    assert "DashLine(points: finished, color: color, endDot: row.todayDot == nil)" in row
    assert "LineMark" not in row, "only DashLine draws a line, and it has the finished days alone"
    assert "value: row.title(chosen: scrub)" in row and ".accessibilityValue(row.spoken)" in row
    assert ".chartYScale(domain: row.domain)" in row and "dashYAxis(row.ticks," in row


def test_todays_unfinished_steps_are_spoken_apart():
    steps = _view("StepsTrend", "BatteryHistory")
    assert "DashboardWording.trendSummary(" in steps and "rangeSummary" not in steps


def test_the_scores_card_has_its_screenshots():
    shots = (ROOT / "tools" / "ios_screenshots.sh").read_text(encoding="utf-8")
    assert 'shot "08a3-trends-scores-$look" trends-scores ' in shots
    assert 'shot "08e2-trends-scores-largest-$look" trends-scores\n' in shots
    trends = (ROOT / "ios" / "RingDiary" / "RingDiary" / "TrendsScreen.swift").read_text(encoding="utf-8")
    assert '.id("trends-scores")' in trends and 'screen == "trends-scores"' in trends
