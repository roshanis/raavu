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


def test_the_sparkle_line_and_its_shower_once_a_day():
    src = CARDS.read_text(encoding="utf-8")
    card = src[src.index("struct ActivityCard"):src.index("private var stepPace")]
    # Issue 168: under the bar, so only with a target, and never while the check-in covers the numbers.
    assert "if isWellPast { wellPastLine }" in card
    well = card[card.index("private var isWellPast: Bool"):card.index("private var showerMoment")]
    assert "!redactionReasons.contains(.placeholder) && dailyTarget?.isWellPast(steps: page.steps) == true" in well
    line = card[card.index("private var wellPastLine"):]
    assert 'Image(systemName: "sparkles").accessibilityHidden(true)' in line
    assert "Text(CardioStrainWording.wellPastLine)" in line
    assert ".transition(.identity)" in line and "symbolEffect" not in line
    # The shower: SparkleShower.Moment decides on what the card shows (its tests are in SparkleShowerTests), the card
    # keeps the day in the app's settings before it starts one, and draws it only while it goes on.
    assert "@AppStorage(SparkleShower.playedDayKey) private var showerDay" in card
    assert "the last day sparkles fell over the Activity card" in (REPO / "docs" / "PRIVACY.md").read_text(encoding="utf-8")
    assert ".onScrollVisibilityChange(threshold: 0.9) { lineInSight = $0 }" in line
    assert "wellPast: isWellPast, reduceMotion: reduceMotion," in card
    assert "inSight: lineInSight && scenePhase == .active && !appCovered, complete: showerMayStart)" in card
    steps = card[card.index(".onChange(of: showerMoment, initial: true)"):card.index("private var isWellPast")]
    order = ["if !now.goesOn(playedDay: showerDay) { showerStart = nil }", ".task(id: showerMoment) {",
             "guard now.starts(playedDay: showerDay) else { return }",
             "try? await Task.sleep(for: .seconds(SparkleShower.settles))", "guard !Task.isCancelled else { return }",
             "showerDay = now.day", "showerStart = Date()"]
    assert [steps.index(step) for step in order] == sorted(steps.index(step) for step in order)
    assert ".overlay { shower }" in card and card.count("showerStart = Date()") == 1
    assert "if !now.wellPast { lineInSight = false }" in steps
    assert ".task(id: showerStart) {" in card and "if !Task.isCancelled { self.showerStart = nil }" in card
    assert "else if let showerStart, showerMoment.goesOn(playedDay: showerDay) {" in card
    # A picture's held moment is for sample mode only.
    today = (CARDS.parent / "TodayView.swift").read_text(encoding="utf-8")
    assert 'showerHeldAt: ring.isDemo && model.demoScreen == "activity-shower" ? 1.1 : nil' in today
    assert src.count("showerHeldAt") + today.count("showerHeldAt") == 4


def test_the_shower_waits_for_the_whole_sync_and_for_someone_to_see_it():
    app = CARDS.parent
    today = (app / "TodayView.swift").read_text(encoding="utf-8")
    assert "showerMayStart: live && showerMayStart," in today
    may = today[today.index("private var showerMayStart: Bool"):today.index("/// The day's cards in the order of")]
    for part in ("inFront", "!ring.isDemo", "!showExperiments", "!asking", "!picking", "shownRevision == nil",
                 "newDream == nil", "ring.phoneDataIsWhole", "dash.pageVersion == ring.phoneDataVersion"):
        assert part in may, part
    assert "||" not in may
    assert "inFront: tab == .today" in today
    # The page's version is that of the data it was read from, not of the data when the read ends.
    assert "dash.reload(store: ring.dashboardStore, version: ring.phoneDataVersion)" in today
    dash = (app / "DashboardModel.swift").read_text(encoding="utf-8")
    assert "if let version { dataVersion = version }\n        guard let store else { return }" in dash
    show = dash[dash.index("private func show(_ day: String?"):dash.index("var shownPage: DayPage?")]
    assert show.index("let version = dataVersion") < show.index("await store.dayPage(day)") < show.index("pageVersion = version")
    # False from a sync's start until the read after its end, so also for the early look at today (S12: without the
    # older days the advice to take it easy can be missing).
    ring = (app / "RingSyncModel.swift").read_text(encoding="utf-8")
    assert ring.count("phoneDataIsWhole = false") == 1
    assert "phoneDataIsWhole = false\n        syncFraction = 0\n" in ring
    assert ring.count("phoneDataIsWhole = true") == 3
    refresh = ring[ring.index("func refreshPhoneSummary() async"):ring.index("// MARK: the home screen widget")]
    assert refresh.count("if afterSync, syncFraction == nil { phoneDataIsWhole = true }") == 2
    assert refresh.index("let afterSync = syncFraction == nil") < refresh.index("await store.snapshot(")
    finish = ring[ring.index("private func finish(_ result: SyncResult?"):ring.index("func refreshPhoneSummary() async")]
    assert finish.index("syncFraction = nil") < finish.index("await refreshPhoneSummary()")
    # Nothing starts behind App lock's cover or the deletion's screen.
    start = (app / "RingDiaryApp.swift").read_text(encoding="utf-8")
    assert ".environment(\\.appCovered, deletion.blocksWork || lock.cover != .none)" in start


def test_the_shower_takes_no_tap_and_makes_no_sound():
    view = (CARDS.parent / "SparkleShowerView.swift").read_text(encoding="utf-8")
    assert ".allowsHitTesting(false)" in view and ".accessibilityHidden(true)" in view
    assert "SparkleShower.sparkles(at: elapsed)" in view
    core = (CARDIO.parent / "SparkleShower.swift").read_text(encoding="utf-8")
    for word in ("sensoryFeedback", "UINotification", "AVFoundation", "AudioServices", "UserNotifications"):
        assert word not in view and word not in core, word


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
