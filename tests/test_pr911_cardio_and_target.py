"""Contract tests for PR 911: unified Activity recommendations and sparse cardio cadence."""

from pathlib import Path

REPO = Path(__file__).resolve().parent.parent
CARDS = REPO / "ios" / "RingDiary" / "RingDiary" / "DashboardCards.swift"
CARDIO = REPO / "ios" / "RingDiaryCore" / "Sources" / "RingDiaryCore" / "CardioStrain.swift"
SCORES_DOC = REPO / "docs" / "SCORES.md"


def test_activity_card_passes_body_signals_and_its_bar_uses_the_days_target():
    src = CARDS.read_text(encoding="utf-8")
    assert "flagged: page.bodySignals || !page.readiness.flagged.isEmpty" in src
    assert "earlyWarning: page.drift != nil" in src  # promise S12
    assert "let target = dailyTarget" in src
    # One goal for the count, the bar and the line: the day's target, not a fixed 10,000 (issue 23).
    assert "PercentBar(value: target.barPercent(steps: steps)" in src
    assert 'Text("of \\(Wording.steps(target.stepGoal)' in src
    assert "steps * 100 / DashboardWording.stepGoal" not in src
    assert "CardioStrainWording.targetOnlyLine(target: target)" in src
    # No Readiness score, no target: no bar, no "of 9,000 steps", the no-target line (issue 23, 0.5.2).
    assert "DynamicDailyTarget.forDayIfReady(" in src and "DynamicDailyTarget.forDay(" not in src
    assert "guard let target else { return CardioStrainWording.noTargetLine }" in src
    card = src[src.index("struct ActivityCard"):src.index("private var stepPace")]
    assert "if let target {\n                        PercentBar(" in card


def test_the_sparkle_is_a_quiet_line_that_never_moves_in():
    src = CARDS.read_text(encoding="utf-8")
    card = src[src.index("struct ActivityCard"):src.index("private var stepPace")]
    # Issue 168: under the bar, so only with a target, and never while the check-in covers the numbers.
    assert "if target.isWellPast(steps: steps), !redactionReasons.contains(.placeholder) { wellPastLine }" in card
    line = card[card.index("private var wellPastLine"):]
    assert 'Image(systemName: "sparkles").accessibilityHidden(true)' in line
    assert "Text(CardioStrainWording.wellPastLine)" in line
    assert ".transition(.identity)" in line and "symbolEffect" not in line


def test_trends_calls_10000_the_activity_reference_not_a_goal():
    dash = (REPO / "ios" / "RingDiaryCore" / "Sources" / "RingDiaryCore" / "Dashboard.swift").read_text()
    caption = dash[dash.index("public static let stepsTrend"):].split("\n")[0]
    assert "reference" in caption and "not a personal goal" in caption
    assert "step goal" not in caption
    assert 'RuleMark(y: .value("Goal"' not in CARDS.read_text(encoding="utf-8")


def test_cardio_strain_tracks_cadence_and_docs_match():
    src = CARDIO.read_text(encoding="utf-8")
    assert "enum CardioSamplingCadence" in src
    assert "func inferCadence" in src
    assert "elevatedReadingCount" in src
    assert "\u2014" not in src

    doc = SCORES_DOC.read_text(encoding="utf-8")
    assert "body-signals rule fires (D9)" in doc
    assert "The steps bar above the line and its \"of 9,000 steps\" use the same target" in doc
