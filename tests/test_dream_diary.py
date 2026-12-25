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
    question = _body(TODAY, "var dreamQuestion")
    assert "DreamDiary.asks(enabled: dreamDiary, atNight: dreamsAtNight" in question
    # Today never shows a dream's words; the page that does has the Privacy mode cover.
    card = _body(PAGE, "struct DreamQuestionCard")
    assert ".text" not in card and "ForEach" not in card
    assert ".privacyCover(privacyMode)" in _body(PAGE, "struct DreamDiaryPage")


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
        "Raavu records a dream when you tap Record it. It keeps the recording on this iPhone and sends it nowhere.")
    assert "audio" not in info["UIBackgroundModes"]


def test_the_microphone_never_runs_without_its_stop_button():
    # Another day, tab or page takes the button away: the recording ends, and a start that waited for iOS doesn't begin.
    question = _body(PAGE, "struct DreamInput")
    assert ".onAppear { diary.inputAppeared() }" in question and ".onDisappear { diary.inputGone() }" in question
    assert "if inputs == 0 { stopRecording() }" in _body(MODEL, "func inputGone(")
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
    assert "problem = DreamWording.recordingLost" in stop and "problem = DreamWording.recordingCutShort" in stop
    assert "stopRecording(complete: flag)" in PAGE
    assert "stopRecording(complete: false)" in _body(PAGE, "func audioRecorderEncodeErrorDidOccur(")
    assert "ContinuousClock" in MODEL, "the phone's clock can jump while a dream is recorded"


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
    names = set()
    for page in ["TrendsScreen.swift", "TreeRingPage.swift"]:
        names |= set(re.findall(r'\b(?:demoScreen|screen) == "([a-z0-9-]+)"', _code(APP / page)))
    assert {"tree-ring", "dream-diary", "trends-day"} <= names
    tabs = re.search(r"switch screen \{(.*?): tab = \.trends", _body(TODAY, "struct MainTabs"), re.S)
    assert names <= set(re.findall(r'"([a-z0-9-]+)"', tabs[1])), names
    shots = (ROOT / "tools/ios_screenshots.sh").read_text()
    for name in ["tree-ring", "dream-diary", "dream-question"]:
        assert re.search(r'shot "[^"]*-\$look" %s\b' % name, shots), name
