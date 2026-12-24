"""The first setup's three screens are wired to the model. Their rules and words: FirstSetupTests (Swift)."""
import re
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
APP = ROOT / "ios/RingDiary/RingDiary"
SETUP = (APP / "SetupView.swift").read_text(encoding="utf-8")
MODEL = (APP / "RingSyncModel.swift").read_text(encoding="utf-8")


def _func(head: str) -> str:
    start = MODEL.index(head)
    return MODEL[start:MODEL.index("\n    }\n", start)]


def test_each_step_has_its_screen_and_the_app_asks_the_rule():
    for case, view in (("nil", "SetupWelcome"), (".ring?", "SetupRing"), (".next?", "SetupNext")):
        assert f"case {case}: {view}()" in SETUP
    root = (APP / "RingDiaryApp.swift").read_text(encoding="utf-8")
    assert "if !FirstSetup.isShown(step: ring.setupStep," in root
    assert "newerDatabase: ring.syncProblem == .dataFromNewerVersion)" in root


def test_the_changes_on_the_ring_stand_above_the_list():
    chooser = SETUP[SETUP.index("var chooser"):SETUP.index("struct SetupFirstSync")]
    assert chooser.index("RingWording.firstSyncChanges(ring.loggingPrefs)") < chooser.index("ring.choose(candidate)")
    # No second tap for them: the owner chose "change it automatically, but say so" (2026-12-21).
    assert "turnOnLogging" not in SETUP and "confirmationDialog" not in SETUP


def test_a_setup_is_done_only_at_its_end_or_when_put_off():
    assert "startedWithRing" not in _func("func startWithRing()")
    assert "startedWithRing = true" in _func("func finishSetup()")
    assert MODEL.count("setSetupStep(nil)") == 1
    # The last screen, and "Do this later" on the two before it: on the first one, ahead of the Bluetooth question.
    assert SETUP.count("ring.finishSetup()") == 3
    welcome = SETUP[SETUP.index("struct SetupWelcome"):SETUP.index("struct SetupRing")]
    assert "Button(FirstSetup.later) { ring.finishSetup() }" in welcome
    assert re.search(r"if !saved \{\s+Button\(FirstSetup\.later\)", SETUP)
    assert "setupStep = defaults.string(forKey: Key.setupStep)" in MODEL


def test_what_the_first_sync_left_undone_shows_on_both_screens_after_the_tap():
    # The states and words are FirstSetupTests'. The last screen can still be left at any time.
    last = SETUP[SETUP.index("struct SetupNext"):SETUP.index("// MARK: pieces")]
    assert SETUP.count("SetupFirstSync(whileRunning:") == 2 and "SetupFirstSync(whileRunning:" in last
    assert "FirstSetup.nextLines(ring.firstSync)" in last and ".disabled(" not in last
    assert "Connected to" not in SETUP
    # Kept on the phone, so they are the same after a relaunch.
    assert "readInWhole: log.lastFullSync != nil" in _func("var firstSync: FirstSetup.FirstSync")
    # A steps-only read is not the first sync, and a problem that points to the Ring tab says the way there.
    assert "syncIsStepsOnly = stepsOnly" in MODEL and "stepsOnly: syncIsStepsOnly" in MODEL
    assert "FirstSetup.problemText(ring.syncProblem" in SETUP and "syncProblemText" not in SETUP


def test_another_ring_is_searched_for_only_after_the_note_about_the_readings():
    """Codex on PR 226: somebody else's readings stay when the ring is changed, so setup says so first."""
    button = SETUP[SETUP.index("Button(FirstSetup.chooseAnother) { askingAnother = true }"):][:700]
    assert "isPresented: $askingAnother" in button and "Text(FirstSetup.chooseAnotherNote)" in button
    assert "Button(FirstSetup.chooseAnother) { ring.findRing() }" in button
    # A later settings read that is cut short takes no confirmation back, but the next whole sync gets the profile
    # again (RingKit: SettingsKnown), also after a relaunch.
    assert "known.take(result.settings, for: desiredLoggingProfile)" in MODEL
    assert "(profile ?? loggingKnown.toPass(desiredLoggingProfile))" in MODEL
    assert "SettingsKnown(confirmed: loggingIsOn, unread: defaults.bool(forKey: Key.loggingUnread))" in MODEL
    assert "defaults.set(known.unread, forKey: Key.loggingUnread)" in MODEL
    assert "defaults.removeObject(forKey: Key.loggingUnread)" in MODEL
    assert "sync.readInWhole ? FirstSetup.laterSyncRunning : whileRunning" in SETUP
    assert "clockPolicy().lastSetDay != nil" in MODEL and "defaults.object(forKey: Key.loggingIsOn)" in MODEL


def test_every_setup_screen_has_a_picture():
    shots = (ROOT / "tools/ios_screenshots.sh").read_text(encoding="utf-8")
    assert "for page in ring another lookalikes connecting failed syncing unfinished clock-pending settings-pending " \
           "synced next-unfinished next-clock-pending next-settings-pending next; do" in shots
    assert 'env["RING_DIARY_DEMO_SETUP"]' in MODEL


def test_the_sample_setup_is_in_simulator_debug_builds_only():
    at = MODEL.index("private func loadDemoSetup(")
    opened = MODEL.rindex("#if ", 0, at)
    assert MODEL[opened:].startswith("#if DEBUG && targetEnvironment(simulator)\n")
    assert "#endif" not in MODEL[opened:at]
