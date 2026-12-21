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
    chooser = SETUP[SETUP.index("var chooser"):SETUP.index("var savedRing")]
    assert chooser.index("FirstSetup.changes.enumerated()") < chooser.index("ring.choose(candidate)")
    # No second tap for them: the owner chose "change it automatically, but say so" (2026-12-21).
    assert "turnOnLogging" not in SETUP and "confirmationDialog" not in SETUP


def test_a_setup_is_done_only_at_its_end_or_when_put_off():
    assert "startedWithRing" not in _func("func startWithRing()")
    assert "startedWithRing = true" in _func("func finishSetup()")
    assert MODEL.count("setSetupStep(nil)") == 1
    assert SETUP.count("ring.finishSetup()") == 2   # the last screen, and "Do this later"
    assert re.search(r"if !saved \{\s+Button\(FirstSetup\.later\)", SETUP)
    assert "setupStep = defaults.string(forKey: Key.setupStep)" in MODEL


def test_every_setup_screen_has_a_picture():
    shots = (ROOT / "tools/ios_screenshots.sh").read_text(encoding="utf-8")
    assert "for page in ring connecting failed syncing synced next; do" in shots
    assert 'env["RING_DIARY_DEMO_SETUP"]' in MODEL


def test_the_sample_setup_is_in_simulator_debug_builds_only():
    at = MODEL.index("private func loadDemoSetup(")
    opened = MODEL.rindex("#if ", 0, at)
    assert MODEL[opened:].startswith("#if DEBUG && targetEnvironment(simulator)\n")
    assert "#endif" not in MODEL[opened:at]
