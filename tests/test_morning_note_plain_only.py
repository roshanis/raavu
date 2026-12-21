"""0.6.0 pilot plan (raavu issue 178, section E4): the Apple Intelligence morning note is retired.

Today always shows the plain note the phone writes from fixed rules. The Ring tab has no "Word my note
with Apple Intelligence" switch, nothing in the app asks Apple's model for the note, and the switch and
tries a 0.5.x phone kept are removed at the first start. Ask Raavu's own optional suggestions still use the
model (`AppleModel`), off by default.
"""

import re
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
APP = ROOT / "ios" / "RingDiary" / "RingDiary"
CORE = ROOT / "ios" / "RingDiaryCore" / "Sources" / "RingDiaryCore"


def _code(path: Path) -> str:
    return "\n".join(re.sub(r"//.*", "", line) for line in path.read_text(encoding="utf-8").splitlines())


def _app_code() -> str:
    return "\n".join(_code(p) for p in sorted(APP.glob("*.swift")))


def test_the_note_switch_and_its_model_are_gone():
    for name in ("AppleNoteModel.swift", "AppleNoteSection.swift", "AppleNoteWriter.swift"):
        assert not (APP / name).exists(), name
    assert not (CORE / "AppleNote.swift").exists()
    app = _app_code()
    for gone in ("AppleNoteSection", "AppleNoteModel", "AppleNoteWriter", "AppleNoteToday", "AppleNoteState",
                 "AppleNoteWording", "Word my note with Apple Intelligence"):
        assert gone not in app, gone


def test_today_never_shows_an_apple_worded_note():
    app = _app_code()
    # Nothing in the app writes a note with the Apple author: only the store's plain note reaches Today.
    assert "phoneAppleAuthor" not in app
    core = _code(CORE / "TodaySummary.swift")
    assert "return Note(day: day, text: text, author: phoneAuthor, newerData: false)" in core


def test_a_05x_phone_forgets_the_old_switch_and_tries():
    """The cleanup itself is RetiredSettings (RingDiaryCore), tested in Swift with its own defaults
    (RetiredAppleNoteTests). Here: the app runs it at start, before anything reads a setting."""
    sync = _code(APP / "RingSyncModel.swift")
    init = sync[sync.index("private init() {"):]
    assert init.index("RetiredSettings.removeAll(from: defaults)") < init.index("remindersOn = defaults.bool")
    core = _code(CORE / "AppleModelAvailability.swift")
    assert 'appleNoteKeys = ["appleNote.on", "appleNote.state"]' in core


def test_the_phone_note_and_ask_go_through_the_tested_core_rules():
    store = _code(APP / "PhoneRingStore.swift")
    assert "TodaySummary.Note.phonePlain(day: today.iso, text: todayReport?.noteText, hasScore: hasToday)" in store
    sheet = _code(APP / "AskSheet.swift")
    assert "let apple = AskModelUse.asksModel(switchOn: useApple, availability: AskWriter.availability)" in sheet
    assert "static let appleKey = AskModelUse.switchKey" in sheet


def test_ask_keeps_its_own_optional_model_use():
    model = _code(APP / "AppleModel.swift")
    assert "enum AppleModel" in model
    assert "LanguageModelSession" not in model  # no note prompt left here; Ask builds its own session
    ask = _code(APP / "AskWriter.swift")
    assert "AppleModel.availability()" in ask and "AppleModel.withTimeout" in ask


def test_docs_say_the_note_is_plain():
    readme = (ROOT / "README.md").read_text(encoding="utf-8")
    assert "Apple Intelligence morning note" not in readme
    assert "the Apple Intelligence wording was retired in 0.6.0" in readme
    privacy = (ROOT / "docs" / "PRIVACY.md").read_text(encoding="utf-8")
    assert "It was retired in 0.6.0" in privacy
    assert '| Whether "Word my note with Apple Intelligence" is on' not in privacy
