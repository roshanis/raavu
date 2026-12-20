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


def test_your_mac_section_only_when_a_folder_was_chosen():
    screen = _code(APP / "RingScreen.swift")
    gate = screen.index("if model.hasFolder {")
    section = screen.index('Text("Your Mac")')
    imports = screen.index("MacImportRows()")
    # The section and its rows sit inside the hasFolder gate, which closes before the backups section.
    end = screen.index("BackupSection(", gate)
    assert gate < imports < section < end
    assert screen.count("MacImportRows()") == 1
    assert screen.count('Text("Your Mac")') == 1


def test_about_says_nothing_about_a_mac_or_xcode():
    screen = _code(APP / "RingScreen.swift")
    about = screen[screen.index('Text("About")') - 3000 : screen.index('Text("About")')]
    assert "Mac folder" not in about
    assert "Xcode" not in about
    assert "free-Apple-ID" not in about
    assert "7 days" not in about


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
