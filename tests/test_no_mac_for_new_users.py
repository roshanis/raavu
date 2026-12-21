"""0.6.0 pilot plan (raavu issue 178, section E): a new person never sees the Mac.

The first screen has one way in ("Set up with my ring"); the Ring tab's "Your Mac" section shows only on a
phone that already chose a Mac folder; About says nothing about a Mac folder or Xcode builds. A phone that
chose a Mac folder before keeps its section and its import (nothing it relies on is removed).
"""

import re
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
APP = ROOT / "ios" / "RingDiary" / "RingDiary"


def _code(path: Path) -> str:
    """The file without // comments, so a comment naming the old button doesn't count."""
    return "\n".join(re.sub(r"//.*", "", line) for line in path.read_text().splitlines())


def test_first_screen_has_only_set_up_with_my_ring():
    setup = _code(APP / "SetupView.swift")
    assert 'Text("Set up with my ring")' in setup
    assert "Use my Mac" not in setup
    assert "fileImporter" not in setup
    assert "usePickedFolder" not in setup
    assert "Mac" not in setup


def _block(code: str, opener: str) -> str:
    """The text from `opener` (which ends with "{") to its matching "}", by brace count."""
    start = code.index(opener)
    depth = 0
    for i in range(start, len(code)):
        if code[i] == "{":
            depth += 1
        elif code[i] == "}":
            depth -= 1
            if depth == 0:
                return code[start:i + 1]
    raise AssertionError(f"{opener} is not closed")


def test_your_mac_section_only_when_a_folder_was_chosen():
    screen = _code(APP / "RingScreen.swift")
    gated = _block(screen, "if model.hasFolder {")
    for part in ("MacImportRows()", 'ValueRow("Backups folder"', '"Choose the folder again"', 'Text("Your Mac")'):
        assert part in gated, part
        assert screen.count(part) == 1, part  # and nowhere else on the screen


def _about(screen: str) -> str:
    """The About section: from the last `Section {` before `Text("About")` to the end of that section."""
    header = screen.index('Text("About")')
    start = screen.rindex("Section {", 0, header)
    end = screen.index(".listRowBackground(Surface.card)", header)
    return screen[start:end]


def test_about_says_nothing_about_a_mac_or_xcode():
    about = _about(_code(APP / "RingScreen.swift"))
    assert "Raavu reads your ring over Bluetooth" in about and "Wording.notMedical" in about
    for word in ("Mac", "Xcode", "free-Apple-ID", "7 days"):
        assert word not in about, word


def test_ring_and_nearby_wording_does_not_assume_a_mac():
    """Lines any new person can see (finding the ring, Ring nearby, the Ring section, a store that won't
    open) say "another phone or computer", never "your Mac"."""
    core = ROOT / "ios" / "RingDiaryCore" / "Sources" / "RingDiaryCore"
    sync = _code(core / "PhoneSync.swift")
    for name in ("notFound", "nothingFound", "cannotOpenData"):
        line = re.search(rf"static let {name}\s*=\s*(?:\n\s*)?(\"[^\n]*\")", sync)
        assert line, name
        assert "Mac" not in line.group(1), name
    nearby = _code(core / "NearbySignal.swift")
    assert "your Mac" not in nearby
    assert nearby.count("another phone or computer") >= 3
    settings = _code(APP / "RingSettingsSection.swift")
    ring_footer = settings[settings.index('Text("Ring")'):settings.index(".listRowBackground", settings.index('Text("Ring")'))]
    assert "Mac" not in ring_footer


def test_first_screen_needs_no_mac_summary():
    setup = _code(APP / "SetupView.swift")
    assert "SummaryModel" not in setup and "model." not in setup


def test_old_phones_keep_their_mac_folder():
    # Nothing a phone with a chosen Mac folder relies on is gone.
    summary = _code(APP / "SummaryModel.swift")
    assert "func usePickedFolder" in summary
    assert "hasFolder = defaults.data(forKey: bookmarkKey) != nil" in summary
    settings = _code(APP / "RingSettingsSection.swift")
    assert "struct MacImportRows" in settings


def test_docs_say_set_up_with_my_ring_is_the_only_way_in():
    doc = (ROOT / "docs" / "IPHONE.md").read_text()
    assert "Since 0.6.0 it is the only way in" in doc
