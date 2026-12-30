"""What RingDiaryCore works out reaches the screen: the cards and the swipe that no other test asks for."""
import re

from test_folded_cards import APP, CORE, _body, _code

TRENDS = _code(APP / "TrendsScreen.swift")
TODAY = _code(APP / "TodayView.swift")
EXPERIMENTS = _code(APP / "ExperimentsCard.swift")
EXPERIMENTS_PAGE = _code(APP / "ExperimentsPage.swift")
CARDS = _code(APP / "DashboardCards.swift")


def test_one_line_on_today_opens_experiments_and_habits():
    row = _body(EXPERIMENTS_PAGE, "struct ExperimentsRow")
    # What runs, never an answer: the line reads the list of experiments alone.
    assert "ExperimentsLine($0, today: today, opened: opened)" in row
    for word in ("ExperimentEvaluator", "DayTagStore", "MorningCheckInStore", "trends"):
        assert word not in row, word
    assert "chevron.right" in row and "line.isNew ? .semibold : .regular" in row
    # On today's page only, under its privacy cover, and on Trends also without recent readings.
    cards = _body(TODAY, "func dayCards(")
    slot = cards[cards.index("case .experiments:"):cards.index("case .readiness:")]
    assert "if isToday {" in slot and "ExperimentsRow(" in slot and "showExperiments = true" in slot
    page = _body(TRENDS, "func content(_ index: DashboardIndex)")
    before, after = page.split("ExperimentsRow(")
    assert before.count("{") == before.count("}") + 1, "inside no condition"
    assert "if noTrends {" in before and "if !noTrends {" in after
    for screen in (TODAY, TRENDS):
        assert screen.count(".navigationDestination(isPresented: $showExperiments) { ExperimentsPage(dash: dash) }") == 1
    # A tap on the widget or on a notification for Today shows Today, not the page left open over it.
    tabs = _body(TODAY, "struct MainTabs")
    assert tabs.count("showExperiments = false") == 3


def test_the_experiments_page_is_covered_and_kept():
    page = _body(EXPERIMENTS_PAGE, "struct ExperimentsPage")
    listed = page.index("ExperimentsList(today: today, lastNightIn: ring.lastNightIn(at: now), index: index, sample: model.isDemo, demo: demo)")
    assert page.index(".privacyCover(privacyMode)") > listed
    assert "if !covered, !model.isDemo { opened = today }" in page, "an answer under the cover was not seen"
    store = _body(EXPERIMENTS, "enum ExperimentStore")
    assert "RingFolder.file(ExperimentFile.name)" in store and "ExperimentFile.read(" in store
    # Never in sample mode, whose experiments are made up.
    assert re.search(r"if !sample \{ try ExperimentFile\.save\(\w+, to: try ExperimentStore\.url\(\), was: was\) \}", EXPERIMENTS)
    assert EXPERIMENTS.count("ExperimentFile.save(") == 1
    load = _body(EXPERIMENTS, "private func load()")
    assert load.index("guard !sample else {") < load.index("ExperimentStore.read()")
    # Tags or check-ins that can't be read are not taken for none.
    assert "let tagFile = DayTagStore.read(), checkInFile = MorningCheckInStore.read()" in load
    assert re.search(r"guard let tags = tagFile\.shownLog, let felt = checkInFile\.shownLog else \{\s*contents = \.unreadable", load)
    # From a damaged file an answer can be another one, so the card says that something is missing.
    assert "lost = [tagFile.notice, checkInFile.notice].compactMap { $0 }" in load
    assert "ForEach([contents.notice].compactMap { $0 } + lost, id: \\.self) { ChartCaption($0) }" in EXPERIMENTS
    # A result ends with this when nothing else stands out (`ExperimentMix`), word for word, also in the guide.
    caveat = "Other factors may explain part of this difference."
    assert f'caveat = "{caveat}"' in _code(CORE / "ExperimentResults.swift")
    assert caveat in (APP.parents[2] / "docs/SCORES.md").read_text()


def test_an_experiment_reads_its_own_days_and_lets_a_sync_go_first():
    """The trend days are the last 30 only: an experiment that began before them reads the ring's history."""
    read = _body(EXPERIMENTS, "private func readOlder()")
    assert "steps: readsSteps, attempt: attempt)" in EXPERIMENTS and ".task(id: olderKey) { await readOlder() }" in EXPERIMENTS
    # A return to the app doesn't read years of nights again, and a read that failed or stopped is not taken for done.
    assert read.index("key != olderFor") < read.index("(olderFailed, olderFor) = (false, nil)") < read.index("store.experimentDays(")
    assert "(older, olderRead, olderFor) = (found, ranges, key)" in read
    assert "try await store.experimentDays(from: first, through: last, steps: key.steps)" in read
    assert "catch PhoneRingStore.StoreError.busy" in read
    assert "(older, olderRead, olderFailed) = ([], [], true)" in read, "after a failed read the old nights are not shown as read"
    assert "syncing: ring.isSyncing" in EXPERIMENTS and "version: ring.phoneDataVersion" in EXPERIMENTS, "read again after a sync"
    # Without its days an experiment has no answer: the card says so instead of counting the nights it has.
    row = _body(EXPERIMENTS, "private func experimentRow(")
    assert row.index("ExperimentLog.isRead(exp, today: index.today, read: olderRead)") < row.index("ExperimentEvaluator.evaluate(")
    store = _body(_code(APP / "PhoneRingStore.swift"), "func experimentDays(")
    assert "guard !syncing else { throw StoreError.busy }" in store
    assert "whole.contains($0.date)" in store, "a day's steps count once the ring has sent them all"
    # Every reading the answers can use is handed over from the trend day.
    handed = EXPERIMENTS.split("extension ExperimentDay {")[1][:500]
    for reading in ["inBedMinutes: d.nightMinutes", "asleepMinutes: d.asleepMinutes", "bedtimeMinute: d.bedtimeMinute",
                    "restingHR: d.restingHR", "hrv: d.hrv", "steps: wholeSteps ? d.steps : nil", "warningNights: d.warningNights"]:
        assert reading in handed, reading


def test_the_experiments_card_shows_one_answer_and_the_rest_on_request():
    row = _body(EXPERIMENTS, "private func experimentRow(")
    assert "outcome.others" in row and row.count("ExperimentAnswerRows(") == 1
    numbers = _body(EXPERIMENTS, "private func numbers(")
    assert "ForEach([headline] + others" in numbers and "ExperimentEvaluator.chanceNote" in numbers
    # Never by colour alone (promise V2): the step where the change begins has a border and bold text.
    rows = _body(EXPERIMENTS, "struct ExperimentAnswerRows")
    assert "lineWidth: step.begins ? 1.5 : 1" in rows and "step.begins ? .semibold : .regular" in rows
    for screen in ("experiments", "experiments-numbers", "experiments-past", "experiments-start"):
        assert f'"{screen}"' in _body(EXPERIMENTS, "enum Demo"), screen
        assert f" {screen} " in (APP.parents[2] / "tools/ios_screenshots.sh").read_text(), screen


def test_an_experiment_can_keep_going_and_old_ones_fold_away():
    row = _body(EXPERIMENTS, "private func experimentRow(")
    assert "canKeepGoing: log.canKeepGoing(exp, today: today)" in row
    assert "mutate { $0.keepGoing(id: exp.id, today: today) }" in EXPERIMENTS
    # The nights of the folded ones are read once they are opened.
    assert "filter { showPast || !$0.isPast(today: today) }" in _body(EXPERIMENTS, "private var needed:")
    assert "ExperimentLog(experiments: needed).olderDays(today: index.today)" in EXPERIMENTS
    assert "needed.contains { $0.habit == .steps }" in EXPERIMENTS
    assert "ForEach(log.experiments.filter { !$0.isPast(today: today) }) { exp in" in EXPERIMENTS
    assert "past(log.experiments.filter { $0.isPast(today: today) }, log, days: nights)" in EXPERIMENTS
    data = _code(APP / "DashboardData.swift")
    assert "warningNights = d.drift?.nights ?? 0" in data and "warningNights: d.warningNights" in EXPERIMENTS


def test_starting_one_on_a_tag_asks_how_to_compare():
    picker = _body(EXPERIMENTS, "private func picker(")
    assert "ForEach([ExperimentMode.days, .habit], id: \\.self) { Text($0.label).tag($0) }" in picker
    assert "running.mode.runningLabel(chosen: chosenMode)" in _body(EXPERIMENTS, "private func tagRow(")
    assert "TagKind.allCases.filter { chosenMode == .days || $0.daily != nil }" in picker
    before = _body(EXPERIMENTS, "private func beforeStart(")
    assert "start(.tag(tag), days: chosenDays, mode: chosenMode)" in before
    assert "mode: .days)" in _body(EXPERIMENTS, "private func lookBackRow("), "steps and bedtime always look back"
    # Before and during are different weeks: said under every answer of a habit, and in the guide.
    said = "These are different weeks, so anything else that changed between them can be behind this too."
    assert f'"{said}"' in _code(CORE / "ExperimentMix.swift")
    assert said in (APP.parents[2] / "docs/SCORES.md").read_text()


def test_only_the_tag_that_is_open_shows_a_first_look():
    # Among 15 first looks one would differ by chance, so the list never shows more than one.
    row = _body(EXPERIMENTS, "private func tagRow(")
    assert "get: { openTag == tag }" in row and "if openTag == tag { beforeStart(tag, look(tag, days)) }" in row
    assert "look(tag, days).suggestedDays" in row
    assert EXPERIMENTS.count("ExperimentStart(") == 1 and EXPERIMENTS.count("beforeStart(") == 2
    before = _body(EXPERIMENTS, "private func beforeStart(")
    for text in ("look.firstLook", "look.firstLookNote", "look.lengthHint"):
        assert text in before, text
    # Cards and list name an experiment by its question.
    assert "exp.question" in _body(EXPERIMENTS, "private func heading(")


def test_a_running_experiment_asks_on_the_daily_tags_card():
    card = CARDS[CARDS.index("struct DailyTagsCard"):CARDS.index("private struct ExperimentAskRow")]
    assert "ForEach(ExperimentAsk.all(experiments, on: day)) { ask in" in card
    assert "isOpen: ask.isOpen(log, on: day, evening: evening)" in card
    assert "change { $0.pick(answer, for: ask.tag, on: day) }" in card
    row = CARDS[CARDS.index("private struct ExperimentAskRow"):]
    assert "ForEach(ask.tag.amountChoices" in row and "isOn: answer == choice.answer" in row
    # Its picture is taken at 20:30, after 18:00.
    shots = (APP.parents[2] / "tools/ios_screenshots.sh").read_text()
    assert 'bar_clock 20:30\n  shot "10b-evening-tags-$look" evening-tags\n' in shots
    assert 'case "evening-tags": (20, 30)' in (APP / "SummaryModel.swift").read_text()


def test_backups_hold_what_was_tapped_and_a_restore_only_adds_it():
    # Your backups takes the files as they are, or saves nothing when one of them can't be read.
    model = (APP / "PhoneBackupModel.swift").read_text(encoding="utf-8")
    backup = _body(model, "func backUpNow(")
    assert backup.index("damage = SavedEntries.damage(in: folder)") < backup.index("entries: try SavedEntries.files(in: folder)")
    # A copy from before they were damaged is not replaced, so the mark of it goes to the save and stays with its record.
    assert "written: written, damage: damage)" in backup and "damage: s.written.damage)" in backup
    assert "damage: $0.damage)" in _body(model, "private var written: [WrittenCopy]")
    unread = backup[backup.index("catch is SavedEntries.Unreadable {"):]
    unread = unread[:unread.index("\n            } catch")]
    assert ".noEntries" in unread and "isSaving = false" in unread and unread.rstrip().endswith("return")
    # A restore adds them after the readings are in, on the main thread like every tap, and the cards read them again.
    sync = (APP / "RingSyncModel.swift").read_text(encoding="utf-8")
    assert "@MainActor\nfinal class RingSyncModel" in sync
    restore = _body(sync, "func restorePhoneBackup(")
    assert restore.index("store.importPhoneBackup(") < restore.index("restoreEntries(report.files)")
    entries = _body(sync, "private func restoreEntries(")
    assert entries.index("SavedEntries.restore(files, to: folder)") < entries.index("entriesChanged()")
    assert "await" not in entries and "Task" not in entries
    assert "func entriesChanged() { entriesVersion += 1 }" in sync
    assert "version: ring.entriesVersion" in TODAY
    assert TODAY.count(".onChange(of: ring.entriesVersion) { _, _ in load() }") == 1
    assert EXPERIMENTS.count(".onChange(of: ring.entriesVersion) { _, _ in load() }") == 1
    # A tap changes what the file has now, not what the card read before the restore.
    assert "saves ? MorningCheckInStore.read() : contents" in TODAY
    assert "sample ? contents : ExperimentStore.read()" in EXPERIMENTS
    # Starting an experiment reaches the card on Today that asks about it.
    mutate = _body(EXPERIMENTS, "private func mutate(")
    assert mutate.index("ExperimentFile.save(") < mutate.index("if !sample { ring.entriesChanged() }")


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


def test_no_hidden_double_tap_sits_on_the_day_title():
    # It sat on the day menu and could keep it from opening.
    assert ".onTapGesture(count: 2)" not in CARDS


def test_a_tag_that_was_tapped_can_be_undone():
    card = CARDS[CARDS.index("struct DailyTagsCard"):CARDS.index("private struct ExperimentAskRow")]
    assert "DayTagUndo(day: day, before: previous, after: log)" in card and 'Button("Undo")' in card


def test_a_score_that_changed_is_kept_and_said_on_its_day():
    """The file is read before a score is noted and saved after it changed. What it holds is tested in Swift."""
    model = _code(APP / "DashboardModel.swift")
    assert "if let p { recordRevision(for: p) }" in model
    record = _body(model, "func recordRevision(")
    assert record.index("ScoreRevisionFile.read(url)") < record.index("log.record(snap)") \
        < record.index("ScoreRevisionFile.save(log, to: url, was: was)")
    # Shown both as read from the file and as just changed.
    assert record.count("revisions = Dictionary(uniqueKeysWithValues: log.revisions.map { ($0.day, $0) })") == 2
    assert re.search(r"let rev = dash\.revisions\[page\.iso\] \{\s+ScoreRevisionNoticeCard\(revision: rev\)", TODAY)


def test_the_reminders_that_are_due_are_drawn_on_today():
    cards = _body(TODAY, "func dayCards(")
    slot = cards[cards.index("case .nudges:"):cards.index("case .drift:")]
    assert "if live, isToday, !ring.isDemo {" in slot and "let nudges = SmartNudgePolicy.evaluate(" in slot
    assert re.search(r"ForEach\(nudges\) \{ nudge in\s+SmartNudgeRow\(nudge: nudge\)", slot)


def test_today_trends_and_ring_say_what_a_running_sync_is_doing():
    model = _code(APP / "RingSyncModel.swift")
    assert "syncStageLabel = SyncStageKind.progressLabel(Self.stageKind(for: progress.stage)," in _body(model, "func show(_ progress: SyncProgress)")
    for screen in (TODAY, TRENDS):
        assert re.search(r"if ring\.isSyncing\b[^{]*, let stage = ring\.syncStageLabel \{", screen)
    assert "Text(ring.syncStageLabel ??" in _code(APP / "RingScreen.swift")


def test_the_way_back_to_today_has_a_name_for_voiceover():
    assert '.accessibilityLabel("Return to today")' in _body(CARDS, "struct DayHeader")


def test_no_em_dash_is_shown():
    # The one in AskQuestions.swift is a character a typed question may hold.
    for folder in (APP, CORE):
        for path in folder.glob("*.swift"):
            code = _code(path)
            found = code.count("\u2014") + code.count("\\u{2014}")
            assert found == (1 if path.name == "AskQuestions.swift" else 0), path.name
