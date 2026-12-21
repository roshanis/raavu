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
    """The cleanup itself is RetiredSettings (RingDiaryCore), tested in Swift with its own defaults and the
    0.5.x key spelled out (RetiredAppleNoteTests). Here: the app runs it at every start, unconditionally,
    on the standard defaults, and nothing in the app removes Ask's switch."""
    sync = _code(APP / "RingSyncModel.swift")
    init = sync[sync.index("private init() {"):]
    init = init[:init.index("\n    }\n")]
    line = next(l for l in init.splitlines() if "RetiredSettings.removeAll" in l)
    assert line == "        RetiredSettings.removeAll(from: defaults)"   # at the init's own depth: not inside an if
    assert "let defaults = UserDefaults.standard" in init
    for path in APP.glob("*.swift"):
        code = _code(path)
        assert not re.search(r"removeObject\(forKey:\s*(AskSheet\.appleKey|AskModelUse\.switchKey|\"ask\.)", code), path.name
    core = _code(CORE / "AppleModelAvailability.swift")
    assert 'appleNoteKeys = ["appleNote.on", "appleNote.state"]' in core


def test_the_phone_note_and_ask_go_through_the_tested_core_rules():
    """The behaviour is tested in Swift (RetiredAppleNoteTests: the summary's note, Ask's model call with a
    made-up model below the availability check). Here: the app hands its real inputs to those rules and
    uses what comes back as it is."""
    store = _code(APP / "PhoneRingStore.swift")
    assert re.search(r"let \(summary, hasToday\) = TodaySummary\.phone\(day: today\.iso, midnight: today\.midnight\.iso, "
                     r"lastSync: synced,\s*battery: battery, days: days, noteText: todayReport\?\.noteText\)", store)
    assert "return Snapshot(summary: summary, hasToday: hasToday," in store
    assert "TodaySummary(" not in store and "note:" not in store
    sheet = _code(APP / "AskSheet.swift")
    assert "let apple = AskModelUse.asksModel(switchOn: useApple, availability: AskWriter.availability)" in sheet
    assert "sort: { await AskWriter.sort($0, switchOn: apple).sorted }," in sheet
    assert "static let appleKey = AskModelUse.switchKey" in sheet
    assert '@AppStorage(AskSheet.appleKey) private var useApple = false' in sheet
    writer = _code(APP / "AskWriter.swift")
    assert "return await AskModelUse.suggestion(\n            for: text, switchOn: switchOn, availability: availability," in writer
    assert "LanguageModelSession(" in writer and writer.count("respond(to:") == 1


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
