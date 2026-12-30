"""0.6.0 pilot plan (raavu issue 178, section E): a new person never sees the Mac.

The first screen asks "Do you have a ring?" and offers the ring or an example, never a Mac; About says nothing about a
Mac folder or Xcode builds. Since 0.7.6 (issue 288) Settings has no "Your Mac" on any phone, and the app no longer
imports from a Mac's folder. A Mac's backup file can still be picked in Restore from a backup (PhoneBackupRestoreTests).
"""

import re
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
APP = ROOT / "ios" / "RingDiary" / "RingDiary"


def _code(path: Path) -> str:
    """The file without // comments, so a comment naming the old button doesn't count."""
    return "\n".join(re.sub(r"//.*", "", line) for line in path.read_text().splitlines())


def test_first_screen_offers_a_ring_or_the_example_and_no_mac():
    setup = _code(APP / "SetupView.swift")
    question = setup[setup.index("struct SetupQuestion"):setup.index("struct SetupRing")]
    assert re.findall(r"\{ (ring\.\w+\(\)) \}", question) == ["ring.startWithRing()", "ring.showExample()"]
    assert "Use my Mac" not in setup
    assert "fileImporter" not in setup
    assert "Mac" not in setup
    # The words are FirstSetup's, whose Swift test keeps "Mac" out of them.
    assert setup.count("fileImporter") == 0 and "FirstSetup.promise" in setup


def test_the_app_has_no_mac_section_and_no_import_from_a_mac():
    for path in sorted(APP.glob("*.swift")):
        code = _code(path)
        for gone in ("Your Mac", "from your Mac", "MacImport", "importFromMac", "importBackup(", "usePickedFolder",
                     "folderBookmarkKey", "MacBackup", "MacFolder"):
            assert gone not in code, f"{path.name}: {gone}"
    page = _code(APP / "SettingsPage.swift")
    importer = page[page.index(".fileImporter("):]
    assert re.search(r"if pickerIsForRestore \{\s*ring\.restorePhoneBackup\(from: url\)\s*\} else \{\s*"
                     r"ring\.chooseBackupFolder\(url\)\s*\}", importer)


def test_this_phones_own_backups_are_for_everyone():
    screen = _code(APP / "SettingsPage.swift")
    call = "BackupSection(backups: ring.backups, choosing: $pickingBackups, restoring: $pickingRestoreFile)"
    assert screen.count(call) == 1
    # Not inside any `if`: the line sits at the List's own depth, like SetupCheckSection().
    line = next(l for l in screen.splitlines() if call in l)
    check = next(l for l in screen.splitlines() if "SetupCheckSection()" in l)
    assert len(line) - len(line.lstrip()) == len(check) - len(check.lstrip())


def test_yes_starts_the_rings_setup():
    assert "SetupMainButton(FirstSetup.yes) { ring.startWithRing() }" in _code(APP / "SetupView.swift")


def _about(screen: str) -> str:
    """The About section: from the last `Section {` before `Text("About")` to the end of that section."""
    header = screen.index('Text("About")')
    start = screen.rindex("Section {", 0, header)
    end = screen.index(".listRowBackground(Surface.card)", header)
    return screen[start:end]


def test_about_shows_only_the_core_paragraphs():
    """About's words are SettingsLayout.about (Swift test: no Mac, Xcode or install wording) plus the expiry
    line, which only a build installed from a Mac with Xcode has."""
    about = _about(_code(APP / "SettingsPage.swift"))
    assert "ForEach(SettingsLayout.about, id: \\.self)" in about
    texts = re.findall(r"Text\(([^)]*)\)", about)
    assert sorted(texts) == sorted(["line", "paragraph", '"About"']), texts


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


def test_docs_say_set_up_with_my_ring_is_the_only_way_in():
    doc = (ROOT / "docs" / "IPHONE.md").read_text()
    assert "Since 0.6.0 it is the only way in" in doc
