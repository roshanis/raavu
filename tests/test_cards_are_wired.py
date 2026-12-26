"""What RingDiaryCore works out reaches the screen: the cards and the swipe that no other test asks for."""
import re

from test_folded_cards import APP, CORE, _body, _code

TRENDS = _code(APP / "TrendsScreen.swift")
TODAY = _code(APP / "TodayView.swift")
EXPERIMENTS = _code(APP / "ExperimentsCard.swift")


def test_personal_experiments_are_on_trends_and_kept():
    assert "PersonalExperimentsCard(today: clockDay, lastNightIn: ring.lastNightIn(at: now), index: index," in TRENDS
    store = _body(EXPERIMENTS, "enum ExperimentStore")
    assert "RingFolder.file(ExperimentFile.name)" in store and "ExperimentFile.read(" in store
    # Under the privacy cover with the rest of the page, and also when the last 7 or 30 days have no reading.
    page = _body(TRENDS, "func content(_ index: DashboardIndex)")
    before, after = page.split("PersonalExperimentsCard(")
    assert before.count("{") == before.count("}") + 1, "inside no condition"
    assert "if noTrends {" in before and "if !noTrends {" in after
    # Never in sample mode, whose experiments are made up.
    assert re.search(r"if !sample \{ try ExperimentFile\.save\(\w+, to: try ExperimentStore\.url\(\), was: was\) \}", EXPERIMENTS)
    assert EXPERIMENTS.count("ExperimentFile.save(") == 1
    load = _body(EXPERIMENTS, "private func load()")
    assert load.index("guard !sample else {") < load.index("ExperimentStore.read()")
    # Tags or check-ins that can't be read are not taken for none.
    assert "let tagFile = DayTagStore.read(), checkInFile = MorningCheckInStore.read()" in load
    assert re.search(r"guard let tags = tagFile\.shownLog, let felt = checkInFile\.shownLog else \{\s*contents = \.unreadable", load)
    # From a damaged file an answer can be another one, so the card says that something is missing.
    assert "if case .damaged = tagFile { lost.append(TagComparison.damagedNotice) }" in load
    assert "if case .damaged = checkInFile { lost.append(MorningCheckInFile.damagedNotice) }" in load
    assert "ForEach([contents.notice].compactMap { $0 } + lost, id: \\.self) { ChartCaption($0) }" in EXPERIMENTS
    # What an interrupted save left goes before the file is read, on the main thread like every save.
    assert store.index("ExperimentFile.removeStaged(beside: file)") < store.index("ExperimentFile.read(file)")
    # Every result ends with this, word for word, also in the guide.
    caveat = "Other factors may explain part of this difference."
    assert f'caveat = "{caveat}"' in _code(CORE / "ExperimentResults.swift")
    assert caveat in (APP.parents[2] / "docs/SCORES.md").read_text()


def test_an_experiment_reads_its_own_days_and_lets_a_sync_go_first():
    """The trend days are the last 30 only: an experiment that began before them reads the ring's history."""
    read = _body(EXPERIMENTS, "private func readOlder()")
    assert "contents?.shownLog?.olderDays(today: index.today)" in EXPERIMENTS
    assert "try await store.experimentDays(from: first, through: last)" in read
    assert "catch PhoneRingStore.StoreError.busy" in read
    assert "(older, olderRead, olderFailed) = ([], [], true)" in read, "after a failed read the old nights are not shown as read"
    assert "syncing: ring.isSyncing" in EXPERIMENTS and "version: ring.phoneDataVersion" in EXPERIMENTS, "read again after a sync"
    # Without its days an experiment has no answer: the card says so instead of counting the nights it has.
    row = _body(EXPERIMENTS, "private func experimentRow(")
    assert row.index("ExperimentLog.isRead(exp, today: index.today, read: olderRead)") < row.index("ExperimentEvaluator.evaluate(")
    store = _body(_code(APP / "PhoneRingStore.swift"), "func experimentDays(")
    assert "guard !syncing else { throw StoreError.busy }" in store
    assert "whole.contains($0.date)" in store, "a day's steps count once the ring has sent them all"


def test_the_experiments_card_shows_one_answer_and_the_rest_on_request():
    row = _body(EXPERIMENTS, "private func experimentRow(")
    assert "outcome.others" in row and row.count("ExperimentAnswerRows(") == 1
    numbers = _body(EXPERIMENTS, "private func numbers(")
    assert "ForEach([headline] + others" in numbers and "ExperimentEvaluator.chanceNote" in numbers
    # Never by colour alone (promise V2): the step where the change begins has a border and bold text.
    rows = _body(EXPERIMENTS, "struct ExperimentAnswerRows")
    assert "lineWidth: step.begins ? 1.5 : 1" in rows and "step.begins ? .semibold : .regular" in rows
    for screen in ("trends-experiments", "trends-experiments-numbers"):
        assert f'"{screen}"' in TODAY, screen
        assert f" {screen} " in (APP.parents[2] / "tools/ios_screenshots.sh").read_text(), screen


def test_weekend_sleep_and_coverage_are_on_trends():
    assert "WeekendSleepCard(trends: index.trends)" in TRENDS
    assert "DataCoverageCard(trends: index.trends, throughISO: index.today)" in TRENDS


def test_todays_step_pace_uses_the_days_before_and_the_time_of_the_read():
    assert "page.stepHistory = history" in _code(APP / "PhoneRingStore.swift")
    for page in ["DashboardCards.swift", "MomentCards.swift"]:
        code = _code(APP / page)
        assert "let history = page.stepHistory, let read = stepsReadAt" in code, page
        assert "StepPaceComparison.compute(todayISO: page.iso, todayHourly: hourly, throughHour:" in code, page


def test_a_sideways_swipe_on_today_changes_the_day():
    swipe = TODAY[TODAY.index("DragGesture(minimumDistance: 30)"):]
    swipe = swipe[:swipe.index("\n                    })")]
    # Not after a drag along a chart, and not while scrolling.
    assert "scrubClock.at) > 0.6 else { return }" in swipe
    assert "abs(dx) > abs(dy) * 2" in swipe
    assert "dash.move(dx < 0 ? 1 : -1, store: ring.dashboardStore)" in swipe


def test_no_em_dash_is_shown():
    # The one in AskQuestions.swift is a character a typed question may hold.
    for folder in (APP, CORE):
        for path in folder.glob("*.swift"):
            code = _code(path)
            found = code.count("\u2014") + code.count("\\u{2014}")
            assert found == (1 if path.name == "AskQuestions.swift" else 0), path.name
