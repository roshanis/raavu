"""The dream diary (idea 153 of the private list): off until turned on, silent, sent nowhere, and never lost by a
fault. The rules are RingDiaryCore's (DreamDiaryTests); this file checks the app's side of them, and the docs."""
import plistlib
import re

from test_folded_cards import APP, CORE, _body, _code

ROOT = APP.parents[2]

PAGE = _code(APP / "DreamDiaryPage.swift")
MODEL = _body(PAGE, "final class DreamDiaryModel")
TODAY = _code(APP / "TodayView.swift")
SYNC = _code(APP / "RingSyncModel.swift")


def test_everything_is_off_until_turned_on():
    section = _body(PAGE, "struct DreamSection")
    for key in ["enabledKey", "nightKey"]:
        assert re.search(r"@AppStorage\(DreamDiary\.%s\) private var \w+ = false" % key, section), key
    assert "dreamNoticeOn = defaults.bool(forKey: DreamDiary.noticeKey)" in SYNC
    question = _body(TODAY, "var dreamCard")
    assert "DreamDiary.asks(enabled: dreamDiary, atNight: dreamsAtNight" in question
    # Today never shows a dream's words.
    card = _body(PAGE, "struct DreamQuestionCard")
    assert ".text" not in card and "ForEach" not in card


def test_a_dream_can_be_told_on_every_today_page_and_in_privacy_mode():
    """The notification led to a page that was one "Readings hidden" cover, and Today without readings
    never asked."""
    page = " ".join(_body(PAGE, "struct DreamDiaryPage").split())
    # The cover stands over the earlier dreams and their nights only: it closes the lazy list, below Write and Record.
    assert page.index("DreamInput(sample: sample) { writing = NewDream() }") < page.index("LazyVStack(")
    assert "ChartCaption(DreamWording.kept) } .privacyCover(privacyMode) } .padding(" in page
    assert page.count(".privacyCover(") == 1
    assert "if privacyMode, let count = diary.log?.dreams.count, count > 0 { Label(DreamWording.inDiary(count)" in page
    card = _body(TODAY, "var dreamCard")
    assert "DreamQuestionCard(" in card and "privacy" not in card and "dash." not in card
    assert _body(TODAY, "var dreamQuestion").count("dreamCard") == 1
    assert "if ring.syncProblem != .dataFromNewerVersion { dreamCard }" in _body(TODAY, "var noneContent")


def test_the_editor_is_not_part_of_the_card():
    """A first sync, or the end of the question's time, took the card away while someone wrote, and the editor with it."""
    for part in ["struct DreamInput", "struct DreamQuestionCard"]:
        assert "DreamEditor(" not in _body(PAGE, part) and ".sheet(" not in _body(PAGE, part), part
    # On Today it hangs on the whole page, outside everything that a sync, the clock or the source of the numbers swaps.
    body = TODAY[TODAY.index("struct TodayView: View"):]
    body = body[body.index("    var body: some View {\n"):]
    body = body[:body.index("\n    }\n")]
    assert body.startswith("    var body: some View {\n        NavigationStack {\n")
    assert body.endswith("\n        }\n        .dreamEditor($newDream)") and TODAY.count(".dreamEditor(") == 1
    assert ".dreamEditor($writing)" in _body(PAGE, "struct DreamDiaryPage")


def test_the_editor_is_dark_on_the_night_page():
    """It hangs above the part of Today that the night page turns dark, so it opened white in the middle of the night."""
    shown = "shownMoment(now: DashboardDates.fixedNow ?? momentClock)"
    assert f"newDream = NewDream(dark: {shown}.nightPage)" in _body(TODAY, "var dreamCard")
    assert ".environment(\\.colorScheme, shown.nightPage ? .dark : colorScheme)" in TODAY and f"let shown = {shown}" in TODAY
    assert ".preferredColorScheme(dream.dark ? .dark : nil)" in _body(PAGE, "func dreamEditor(")


def test_the_question_leaves_only_while_it_is_seen_and_nobody_uses_it():
    """The 30 seconds are DreamStay's (DreamDiaryTests). Here: what stops them, and what starts them again."""
    stay = _body(PAGE, "struct DreamQuestionStay")
    counts = " ".join(_body(stay, "private var counts").split())
    assert "pageSeen && inSight && !writing && !recording && !voiceOver && !switchControl" in counts
    assert "diary.recordingSince != nil || diary.starting" in _body(stay, "private var recording")
    assert "@Published private(set) var starting = false" in MODEL
    for word in ["day: day", "morning: morning", "saved: diary.log?", "taps: diary.taps", "writing: writing", "recording: recording",
                 "notice: diary.notice.text", "problem: diary.problem"]:
        assert word in _body(stay, "private var use: Use"), word
    # A task that was cancelled never takes the question away.
    assert "do { try await Task.sleep(for: .seconds(left)) } catch { return }" in stay
    seen = _body(TODAY, "private var dreamPageSeen")
    assert "nothingInFront && scenePhase == .active && !appCovered" in seen
    # It stands on the page: a sync that moves the card doesn't start the time again.
    assert TODAY.count("DreamQuestionStay(") == 1 and "DreamQuestionStay(" not in _body(TODAY, "var dreamCard")
    assert "writing: newDream != nil" in TODAY
    # A second try that fails too is a tap all the same.
    assert PAGE.count("diary.tapped()") == 4
    for button in ["DreamWording.write,", "DreamWording.record,", '"Try again"', "DreamWording.another"]:
        assert "diary.tapped()" in PAGE[PAGE.index(button):][:160], button
    # Time that ends in the moment of a tap, or as the morning begins, doesn't take the question away.
    assert stay.index("let taps = diary.taps") < stay.index("Task.sleep(") < stay.index("guard diary.taps == taps, leave(day, morning) else { return }")
    # With "Also at night", 25 seconds in the night would leave the next look, or the morning, only 5.
    assert "if phase == .background, !morning { stay.startAfresh(at: clock) }" in stay
    # Inside the TimelineView: with nothing else changing, only that is worked out again when the morning begins.
    back = TODAY.index(".onChange(of: dreamMorning) { _, _ in dreamLeftForNow = false }")
    assert TODAY.index("TimelineView(.everyMinute) { _ in") < back < TODAY.index(".dashPage(barAlwaysShown:")
    assert "morning: dreamMorning" in TODAY and "DreamDiary.staysAway(" in _body(TODAY, "private var dreamMorning")
    # Before there is a ring, the example morning opens over the question.
    assert ".opensSheet(showingExample)" in _body(TODAY, "var noneContent")


def test_a_question_that_left_is_not_answered():
    leaves = _body(TODAY, "private func dreamQuestionLeaves(")
    assert "dreamLeftDay = day" in leaves and "dreamLeftForNow = true" in leaves
    assert leaves.index("guard day == dreamDay, morning == dreamMorning else { return false }") < leaves.index("dreamLeftDay = day")
    assert "if !ring.isDemo, morning {" in leaves, "sample mode saves nothing"
    # A running recording keeps its Stop button all the same.
    assert "if asks && !dreamLeftForNow || (dreams.recordingSince != nil && !ring.isDemo)" in _body(TODAY, "var dreamCard")
    # Neither the notification nor "I don't remember" hears of it.
    assert "dreamSkippedDay" not in leaves and "planDreamNotices" not in leaves
    assert "leftDayKey" not in _body(MODEL, "func answeredDays(") and "leftDayKey" not in SYNC
    assert re.search(r"phase == \.background \{[^}]*dreamLeftForNow = false", TODAY)


def test_the_diary_is_first_on_trends():
    """Once the question has left Today, a dream is added there: its line stood below every chart."""
    trends = _code(APP / "TrendsScreen.swift")
    body = trends[trends.index("var body: some View"):trends.index("func content(")]
    assert body.count("DreamDiaryCard(") == 1
    assert body.index("PageHeader(") < body.index("DreamDiaryCard(") < body.index("WeekReviewCard(")


def test_add_another_closes_by_itself():
    assert ".onChange(of: diary.log?.dreams(on: day).count) { _, _ in adding = false }" in _body(PAGE, "struct DreamQuestionCard")


def test_a_text_belongs_to_the_morning_it_was_begun():
    """An editor left open until the next day filed yesterday's dream under today."""
    assert "let told = DreamDiary.Told(Date(), calendar: .current)" in _body(PAGE, "struct NewDream")
    assert "DreamDiaryModel.shared.write($0, told: dream.told)" in PAGE
    assert "newDream(text: text, recorded: false, told: told)" in _body(MODEL, "func write(")


def test_the_notification_is_silent_and_passive_and_needs_both_switches():
    plan = _body(SYNC, "func planDreamNotices(")
    assert "content.interruptionLevel = .passive" in plan and ".sound" not in plan
    assert "dreamNoticeOn && defaults.bool(forKey: DreamDiary.enabledKey)" in plan
    assert "guard !isDemo, !DeleteAllRun.shared.blocksWork" in plan


def test_the_microphone_runs_only_after_a_tap_and_stops_when_the_app_is_left():
    # The only way to `record` is the button; nothing starts it from a notification or a timer.
    everywhere = "".join(_code(f) for f in APP.glob("*.swift"))
    assert everywhere.count("AVAudioRecorder(") == 1
    assert everywhere.count("diary.record()") == 1
    button = PAGE[PAGE.index("DreamButton(title: DreamWording.record"):][:200]
    assert "await diary.record()" in button
    assert MODEL.index("requestRecordPermission()") < MODEL.index("AVAudioRecorder(")
    assert "didEnterBackgroundNotification" in MODEL and "interruptionNotification" in MODEL
    assert "stopRecording()" in _body(MODEL, "func leftTheApp(")
    info = plistlib.loads((ROOT / "ios/RingDiary/Config/Info.plist").read_bytes())
    assert info["NSMicrophoneUsageDescription"] == (
        "Raavu records a dream when you tap Record it. It keeps the recording on this iPhone and sends it nowhere. "
        "A backup of your iPhone includes it.")
    assert "audio" not in info["UIBackgroundModes"]


def test_the_microphone_never_runs_without_its_stop_button():
    # Another day, tab or page takes the button away: the recording ends, and a start that waited for iOS doesn't begin.
    question = _body(PAGE, "struct DreamInput")
    assert ".onAppear { diary.inputAppeared() }" in question and ".onDisappear { diary.inputGone() }" in question
    assert "if !Task.isCancelled, inputs == 0 { stopRecording() }" in _body(MODEL, "func inputGone(")
    assert "ending?.cancel()" in _body(MODEL, "func inputAppeared("), "an older wait never ends a newer recording"
    start = _body(MODEL, "func record(")
    assert start.index("requestRecordPermission()") < start.index("inputs > 0") < start.index("AVAudioRecorder(")
    # Swiped away in the app switcher, which gives no notice of the background.
    assert "UIApplication.willTerminateNotification" in MODEL
    # The page's list is lazy; the button is outside it.
    page = _body(PAGE, "struct DreamDiaryPage")
    assert page.index("DreamInput(") < page.index("LazyVStack(")


def test_only_a_recording_that_plays_is_in_the_diary():
    stop = _body(MODEL, "func stopRecording(")
    assert stop.index("recorder.stop()") < stop.index("DreamRecording.outcome(") < stop.index("$0.add(dream)")
    assert "recorderEnded(ended, complete: flag)" in PAGE
    assert "recorderEnded(ended, complete: false)" in _body(PAGE, "func audioRecorderEncodeErrorDidOccur(")
    assert "ObjectIdentifier(recorder) == ended" in _body(MODEL, "func recorderEnded("), "an older recorder's end"
    assert "ContinuousClock" in MODEL, "the phone's clock can jump while a dream is recorded"


def test_a_lost_recording_is_said_on_a_page_that_is_there():
    # The recording also ends because the person leaves. `problem` goes when the diary is read again; the notice stays.
    stop = _body(MODEL, "func stopRecording(")
    for text in ["recordingLost", "recordingCutShort"]:
        assert f"notice.raise(DreamWording.{text})" in stop, text
    load = _body(MODEL, "func load(")
    assert "problem = nil" in load and "notice.clear()" not in load
    # A file that nothing can play is removed only while a page can say so.
    assert load.index("where notice.isOnScreen") < load.index("removeItem(at:") < load.index("DreamWording.recordingBroken")
    for page in ["struct DreamQuestionCard", "struct DreamDiaryPage"]:
        body = _body(PAGE, page)
        assert body.index("diary.pageAppeared()") < body.index("diary.load(sample: sample)"), page
        assert "diary.pageGone()" in body, page
    assert "diary.notice.text" in _body(PAGE, "struct DreamProblem")


def test_the_notification_opens_the_diary():
    """Today asks only on today's page and for some hours, so a tap goes to the page that always takes a dream.
    With a newer version's data only the banner is there, whatever was tapped."""
    router = _code(APP / "NotificationRouter.swift")
    case = router[router.index("case DreamNotice.category:"):router.index("default:")]
    assert "requestedDreams = true" in case and "requestedTab = .trends" in case
    trends = _code(APP / "TrendsScreen.swift")
    asked = trends[trends.index(".onChange(of: ring.requestedDreams, initial: true)"):][:260]
    assert "showDreams = ring.syncProblem != .dataFromNewerVersion" in asked and "ring.requestedDreams = false" in asked


def test_dreams_are_read_by_the_diary_only():
    # No speech recognition, no AI, no report, export, score or widget gets them.
    for word in ["import Speech", "SFSpeech", "FoundationModels", "URLSession", "HealthKit"]:
        assert word not in PAGE, word
    users = {f.name for folder in (APP, CORE) for f in folder.glob("*.swift")
             if re.search(r"DreamFile|DreamLog|DreamDiaryModel", _code(f))}
    assert users == {"DreamDiary.swift", "DreamDiaryPage.swift", "TodayView.swift", "TrendsScreen.swift",
                     "DeleteAllRun.swift", "RingSyncModel.swift"}
    for f in (ROOT / "ios/RingKit/Sources").rglob("*.swift"):
        assert "Dream" not in f.read_text(), f


def test_deleting_everything_closes_the_diary_first():
    close = _body(_code(APP / "DeleteAllRun.swift"), "func closeData(")
    assert close.index("DataGate.shared.set(shut: true)") < close.index("DreamDiaryModel.shared.closeForDeletion()")
    ours = _body(MODEL, "func closeForDeletion(")
    assert "change" not in ours and "log = nil" in ours and "stopPlaying()" in ours
    # Dreams and recordings go through the folder's own gate, so nothing is written once it is shut.
    assert MODEL.count("RingFolder.file(") == PAGE.count("RingFolder.file(") >= 5
    assert "applicationSupportDirectory" not in PAGE


def test_a_dream_that_cannot_be_saved_is_not_thrown_away():
    editor = _body(PAGE, "struct DreamEditor")
    assert "if onSave(text) { dismiss() } else { failed = true }" in editor
    assert ".interactiveDismissDisabled(changed)" in editor
    assert "!DreamDiary.fits(text)" in editor and "DreamWording.tooLong" in editor
    assert ".withLostRecordings(files: files" in _body(MODEL, "func load(")
    delete = _body(MODEL, "func delete(")
    assert delete.index("removeItem(at: file)") < delete.index("$0.remove(id: dream.id)")
    assert delete.count("problem = DreamWording.deleteFailed") == 2


def test_the_docs_say_where_dreams_are_and_that_they_are_not_backed_up():
    privacy = (ROOT / "docs/PRIVACY.md").read_text()
    row = next(line for line in privacy.splitlines() if line.startswith("| Dream diary"))
    for word in ["`Library/Application Support/Ring/dreams.json`", ".m4a", "not in Your backups' copies", "5 minutes",
                 "off until you turn it on"]:
        assert word in row, word
    # Raavu sends them nowhere, and a backup of the whole iPhone has them: said wherever the app says where they are.
    assert "a backup of the whole iPhone includes them" in row
    core = (CORE / "DreamDiary.swift").read_text()
    kept = re.search(r'kept = "([^"]+)"', core)[1]
    assert "sends them nowhere" in kept and "backed up to iCloud or a computer, they are in that backup" in kept
    assert "stay on this iPhone" not in core
    switch = re.search(r'switchNote = "([^"]+)"', core)[1]
    assert "A backup of the iPhone includes them" in switch and "Your backups don't" in switch
    guide = (ROOT / "docs/IPHONE.md").read_text()
    assert "- **Dream diary** (off until you turn on Ring tab > Settings > Ask about dreams)." in guide
    assert "Raavu never wakes you for it" in guide
    assert 'switchTitle = "Ask about dreams"' in core and "longest: TimeInterval = 300" in core
    assert "minutesBefore = 120" in core and "minutesAfter = 240" in core and "nightMinutes = 600" in core
    assert "dreams.json" in (ROOT / "docs/FAQ.md").read_text()
    assert "dreams" in (CORE / "SettingsLayout.swift").read_text()


def test_sample_mode_opens_trends_for_every_screen_trends_shows():
    """Sample mode opens a screen by its name, and Trends' own screens need the Trends tab first. The diary's name was
    missing there, so its sample picture showed Today."""
    names = set(re.findall(r'\b(?:demoScreen|screen) == "([a-z0-9-]+)"', _code(APP / "TrendsScreen.swift")))
    assert {"dream-diary", "trends-day"} <= names
    tabs = re.search(r"switch screen \{(.*?): tab = \.trends", _body(TODAY, "struct MainTabs"), re.S)
    assert names <= set(re.findall(r'"([a-z0-9-]+)"', tabs[1])), names
    shots = (ROOT / "tools/ios_screenshots.sh").read_text()
    for name in ["dream-diary", "dream-question"]:
        assert re.search(r'shot "[^"]*-\$look" %s\b' % name, shots), name
    # The question's own picture, and what becomes of it from the night into the morning.
    assert 'if [ "$look" = light ]; then dream_night; fi' in shots and shots.count("dream-question-night\n") == 2
    assert 'demoScreen == "dream-question-night"' in _body(TODAY, "var dreamCard")
    demo = SYNC[SYNC.index("private func loadDemo("):]
    assert 'if screen == "dream-question-night" { wakeMinute = (DreamDiary.Told(Date(), calendar: calendar).minute + 121) % 1440 }' in demo


def test_the_diary_does_not_depend_on_the_last_days():
    """It is about older nights: a week without the ring must not take the way to it off Trends."""
    trends = (APP / "TrendsScreen.swift").read_text()
    cards = trends[trends.index("func content("):trends.index("// MARK: - Weekend vs weekday sleep")]
    body = trends[trends.index("var body: some View"):trends.index("func content(")]
    assert "DreamDiaryCard(" in body and "DreamDiaryCard(" not in cards
    assert "DreamDiaryModel.shared.load(sample: model.isDemo)" in body, "read by the page: an empty card has no onAppear"
    # With a database of a newer version, Trends shows only that line (docs/IPHONE.md).
    assert body.index("if ring.syncProblem != .dataFromNewerVersion {") < body.index("DreamDiaryCard(")
