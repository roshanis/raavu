"""The cleaner top of Today (cleaner look, part 1): one large Readiness number with the person's own usual
under it, and nothing lost from the three-ring hero. The rules are RingDiaryCore's (UsualComparisonTests);
this file checks that the screen uses them and still shows every part, and that the docs say so."""
from pathlib import Path

HERE = Path(__file__).resolve().parent.parent
APP = HERE / "ios" / "RingDiary" / "RingDiary"
CORE = HERE / "ios" / "RingDiaryCore" / "Sources" / "RingDiaryCore"


def _code(path):
    """A Swift file without its // comments."""
    return "\n".join(line.split("//", 1)[0] for line in path.read_text().splitlines())


def _body(code, head):
    """The braced body that follows `head` in `code`, braces included."""
    at = code.index(head)
    start = code.index("{", at + len(head) - 1)
    depth = 0
    for i in range(start, len(code)):
        depth += {"{": 1, "}": -1}.get(code[i], 0)
        if depth == 0:
            return code[start:i + 1]
    raise AssertionError(head)


HERO = _body(_code(APP / "DashboardCards.swift"), "struct ScoreHero: View")
USUAL = _code(CORE / "UsualComparison.swift")


def test_the_hero_keeps_every_part_it_had():
    # The readings strip, the morning note, the calibrating line, the explainer cards, the long-press
    # comparisons and VoiceOver's one element with one action per score.
    for part in ["VitalStrip(vitals: vitals)", "noteView(note)", "CalibratingPill(nights: calibratingNights, uncounted: learning != nil)",
                 "ExplainerCard(explainer: r.explainer", "ScoreComparison.compute(day: dayISO",
                 ".accessibilityLabel(spokenLabel)", 'Button("About \\(s.title)") { explain(s) }',
                 "bandLine(s)"]:
        assert part in HERO, part
    # All three scores are still drawn: the first large, the others smaller, and rows with rings at the
    # largest text sizes.
    assert "scoreButton(lead) { leadColumn(lead) }" in HERO
    assert "scores.dropFirst()" in HERO and "smallColumn(item.element)" in HERO
    assert "ForEach(scores) { s in scoreButton(s) { column(s) } }" in HERO
    assert "ScoreRing(score: s.score" in _body(HERO, "func column(_ s: HeroScore)")
    # The rows show what the columns show: steps so far for an Activity in progress, and the usual line.
    row = _body(HERO, "func column(_ s: HeroScore)")
    assert "TodayHeroWording.stepsSoFar(inProgress: s.inProgress, steps: s.stepsSoFar)" in row
    assert "usualLines(s)" in row and "shortLine" in row and "AmbientLook.bestLine" in row


def test_today_still_passes_three_scores_and_every_card():
    today = _code(APP / "TodayView.swift")
    cards = _body(today, "func dayCards(")
    for title in ["Readiness", "Sleep", "Activity"]:
        assert f'HeroScore(title: "{title}"' in cards
        assert f'ScoreDetailCard(title: "{title}"' in cards
    for card in ["MorningCheckInCard(", "BodyDriftCard(", "LastNightCard(", "VitalsCard(", "ActivityCard(",
                 "ThroughTheDayCard(", "DailyTimelineCard(", "DailyTagsCard(", "ScoreRevisionNoticeCard(",
                 "SmartNudgeRow("]:
        assert card in cards, card


def test_the_usual_line_comes_from_the_core_rules_and_never_from_a_score_in_progress():
    usual = _body(HERO, "func usual(for s: HeroScore)")
    assert "!s.inProgress" in usual
    # Only a day whose 28 earlier days were all read is compared (today and yesterday).
    assert "usualWindowLoaded" in usual
    assert "UsualComparison.windowIsLoaded(day: dayISO, today: todayISO, loadedDays: DashboardDay.defaultDays)" in HERO
    assert "todayISO: today," in _code(APP / "TodayView.swift")
    assert "static let defaultDays = 30" in (HERE / "ios/RingKit/Sources/RingScores/Dashboard.swift").read_text()
    assert "UsualComparison.compute(day: dayISO, score: s.score, basis: s.basis, points: points(for: s))" in usual
    # Readiness is compared, tinted and praised only among days that counted the same readings (issue 147).
    # Its parts are those of the score on the page, not of the trend row, which a sync can renew first.
    assert "basis: lead.basis" in _body(HERO, "private var isBest: Bool")
    assert "basis: s.basis" in _body(HERO, "func unlike(for s: HeroScore)")
    today = _code(APP / "TodayView.swift")
    assert "basis: page.readiness.basis)" in today and "basis: page.sleep.basis)" in today
    # A part scored against the normal range is named so, on the page and in the trend rows alike.
    basis = _code(APP / "DashboardData.swift").split("var readinessBasis: ScoreBasis")[1][:800]
    assert "== ContributorMethod.normalRange ? ScoreBasis.rangePart($0.name) : $0.name" in basis
    assert "own: Set(ownYardsticks.map(" in basis and "scoreWithOnly: Self.byName(readinessWithOnly)" in basis
    # Sleep: only the person's own sleep hours set its nights apart (issue 234).
    assert "ownYardsticks.intersection([.sleepHours])" in basis and "scoreWithOnly: Self.byName(sleepWithOnly)" in basis
    # Without what each day could have scored, a real "1 above usual" would read "about usual".
    assert "couldBe: Self.byName(readinessCouldBe)" in basis and "couldBe: Self.byName(sleepCouldBe)" in basis
    # The names the sentences look for are the scorer's.
    scorer = (HERE / "ios" / "RingKit" / "Sources" / "RingScores" / "Scores.swift").read_text()
    assert 'case sleepHours = "sleep_hours"' in scorer and 'own == "sleep_hours"' in USUAL
    points = _body(HERO, "func points(for s: HeroScore)")
    assert "score: d.readiness, basis: d.readinessBasis)" in points and "score: d.sleep, basis: d.sleepBasis)" in points
    data = _code(APP / "DashboardData.swift")
    for name in ["readinessBasis", "sleepBasis"]:
        assert f"{name} = d.scores.{name}" in data and f"basis: s.{name}" in data
    assert "notCompared: unlike(for: lead)?.detail" in _body(HERO, "var leadPoints: ScorePointsRequest?")
    assert "?? request.notCompared" in _code(APP / "ScorePointsSheet.swift")
    # Which of them stands there is the core's rule (UsualComparisonTests.testTheLinesUnderTheFirstScore).
    lead = _body(HERO, "func usualLines(_ s: HeroScore)")
    assert "TodayHeroWording.usualLines(compared: usual(for: s)?.line, learning: learning," in lead
    assert "notCompared: unlike(for: s)?.line, learningDays: learningDays)" in lead
    assert "UsualComparison.learningLine(" in lead
    # The line's place is always kept, so the layout never shifts.
    assert 'let line = lines.line ?? " "' in _body(HERO, "func leadColumn(_ s: HeroScore)")
    # No wording of its own on the screen: the sentences are the core's.
    assert "above your usual" not in HERO and "below" not in HERO


def test_the_usual_is_the_persons_own_history_only():
    assert "static let windowDays = 28" in USUAL and "static let minimumDays = 7" in USUAL
    assert "pt.iso < day" in USUAL
    # Display rules only: nothing here stores, syncs or scores.
    for word in ["import SQLite", "RingKit", "UserDefaults", "FileManager", "URLSession"]:
        assert word not in USUAL, word


def test_the_count_of_nights_learned_reaches_the_first_score():
    """The count and when it stops are RingKit's (LearnedNightsTests, RingScoresModuleTests.testLearnedNights)."""
    store = _code(APP / "PhoneRingStore.swift")
    assert "page.learnedNights = try? store.learnedNights(entry.scores.readiness.ranges, on: day)" in store
    assert "learnedNights.map(Scores.learningText(nights:))" in _code(APP / "DashboardData.swift")
    assert "learningLine: page.learningLine," in _body(_code(APP / "TodayView.swift"), "func dayCards(")
    # Only with a score, and on the two days that are compared.
    assert "scores.first?.score != nil && usualWindowLoaded ? learningLine : nil" in HERO
    # One count at a time: the calibrating line drops its own, and its bar.
    pill = _body(_code(APP / "DesignSystem.swift"), "struct CalibratingPill: View")
    assert "uncounted ? DashboardWording.calibratingUncounted : DashboardWording.calibratingShort(nights: nights)" in pill
    assert "if !uncounted {\n                ProgressView(" in pill
    assert "uncounted ? DashboardWording.spokenCalibratingUncounted" in pill


def test_trends_says_when_its_charts_appear():
    trends = _code(APP / "TrendsScreen.swift")
    assert trends.count("EmptyState(DashboardWording.noTrendsYet,") == 2 and "No trends yet" not in trends
    line = "No trends yet. Charts appear after the next sync that brings in steps or a night's sleep."
    assert line in (CORE / "Dashboard.swift").read_text() and line in (HERE / "docs" / "IPHONE.md").read_text()
    # What it promises is what opens the charts: a day with steps, or with a night's scores or heart rate.
    empty = trends[trends.index("let noTrends = "):trends.index("if noTrends {")]
    for value in ("sleep", "readiness", "steps", "restingHR"):
        assert f"$0.{value} == nil" in empty


def test_the_docs_say_what_the_screen_does():
    for name in ["README.md", "CHANGELOG.md", "docs/IPHONE.md"]:
        text = (HERE / name).read_text()
        assert "Compared with you: 5 above your usual" in text, name
    iphone = (HERE / "docs" / "IPHONE.md").read_text()
    assert "Learning your usual: 3 of 7 days" in iphone
    for name in ["README.md", "CHANGELOG.md", "docs/IPHONE.md"]:
        assert "Learning your usual range: 3 of 28 nights" in (HERE / name).read_text(), name
    assert "changes no score" in iphone


def test_a_morning_activity_shows_steps_so_far_also_on_its_own_card():
    small = _body(HERO, "func smallColumn(_ s: HeroScore)")
    assert "TodayHeroWording.stepsSoFar(inProgress: s.inProgress, steps: s.stepsSoFar)" in small
    assert "TodayHeroWording.stepsSoFarCaption" in small
    cards = _body(_code(APP / "TodayView.swift"), "func dayCards(")
    # Only an Activity that is still in progress gets the steps, and its card is still there.
    assert "stepsSoFar: activityLabel.muted ? page.steps : nil" in cards
    card = cards[cards.index('ScoreDetailCard(title: "Activity", block: page.activity'):]
    assert "inProgress: activityLabel.muted,\n                                    steps: page.steps)" in card[:400]
    # The card's own header follows the same rule: no low score beside "In progress" at 8 in the morning (issue 241).
    code = _code(APP / "DashboardCards.swift")
    detail = _body(code, "struct ScoreDetailCard: View")
    assert "stepsSoFar: TodayHeroWording.stepsSoFar(inProgress: inProgress, steps: steps))" in detail
    header = _body(code, "struct ScoreHeader: View")
    assert 'Text(stepsSoFar ?? score.map(String.init) ?? "–")' in header
    assert "Text(stepsSoFar == nil ? label : TodayHeroWording.stepsSoFarCaption)" in header
    assert "stepsSoFar.map {" in header   # VoiceOver
    # A tap on Activity at the top still says the score so far.
    assert '"\\(heading): \\($0) out of 100 · \\(s.band)"' in _body(HERO, "func explain(_ s: HeroScore)")
    assert "1,240 steps so far" in (HERE / "docs" / "IPHONE.md").read_text()
    assert "1,240 steps so far" in (HERE / "CHANGELOG.md").read_text()


def test_voiceover_reads_the_line_under_the_large_number_also_while_learning():
    spoken = _body(HERO, "var spokenLabel: String")
    assert "let lines = usualLines(s)" in spoken and 'part += ". \\(line)"' in spoken
    assert "for line in [lines.line, lines.small, isBest ? AmbientLook.bestLine : nil].compactMap({ $0 }) {" in spoken
    assert "u.shortLine" in spoken
