"""0.6.0 pilot plan (raavu issue 178, section E): a new person never sees the Mac.

The first screen asks "Do you have a ring?" and offers the ring or an example, never a Mac; the Ring tab's "Your Mac" section shows only on a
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


def test_first_screen_offers_a_ring_or_the_example_and_no_mac():
    setup = _code(APP / "SetupView.swift")
    question = setup[setup.index("struct SetupQuestion"):setup.index("struct SetupRing")]
    assert re.findall(r"\{ (ring\.\w+\(\)) \}", question) == ["ring.startWithRing()", "ring.showExample()", "ring.startWithBackup()"]
    assert "Use my Mac" not in setup
    assert "fileImporter" not in setup
    assert "usePickedFolder" not in setup
    assert "Mac" not in setup
    # The words are FirstSetup's, whose Swift test keeps "Mac" out of them.
    assert setup.count("fileImporter") == 0 and "FirstSetup.promise" in setup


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


GATE = "if SettingsLayout.parts(hasMacFolder: model.hasFolder).contains(.yourMac) {"


def test_your_mac_section_only_when_a_folder_was_chosen():
    """The whole Mac section sits inside one gate that SettingsLayout decides (its rules have Swift tests in
    SettingsLayoutTests), and nothing of it is outside."""
    screen = _code(APP / "SettingsPage.swift")
    assert screen.count(GATE) == 1
    gated = _block(screen, GATE)
    for part in ("MacImportRows()", 'ValueRow("Backups folder"', '"Choose the folder again"', 'Text("Your Mac")'):
        assert part in gated, part
        assert screen.count(part) == 1, part  # and nowhere else on the screen
    # The gated block is one Section and nothing else: the gate isn't closed early or widened.
    inner = gated[len(GATE):-1].strip()
    assert inner.startswith("Section {") and inner.endswith(".listRowBackground(Surface.card)"), inner[:80]


def test_this_phones_own_backups_are_for_everyone():
    screen = _code(APP / "SettingsPage.swift")
    gated = _block(screen, GATE)
    call = "BackupSection(backups: ring.backups, choosing: $pickingBackups, sheet: $backupSheet)"
    assert screen.count(call) == 1
    assert call not in gated
    assert screen.index(gated) < screen.index(call)
    # Not inside any other `if` either: the line sits at the List's own depth, like SetupCheckSection().
    line = next(l for l in screen.splitlines() if call in l)
    check = next(l for l in screen.splitlines() if "SetupCheckSection()" in l)
    assert len(line) - len(line.lstrip()) == len(check) - len(check.lstrip())


def _closure(code: str, label: str) -> str:
    """The action closure of the `Button { ... } label:` whose label contains `label`."""
    start = code.rindex("Button {", 0, code.index(label))
    return _block(code[start:], "Button {")


def test_the_actions_are_still_wired():
    setup = _code(APP / "SetupView.swift")
    assert "SetupMainButton(FirstSetup.yes) { ring.startWithRing() }" in setup
    rows = _code(APP / "RingSettingsSection.swift")
    rows = rows[rows.index("struct MacImportRows"):]
    assert re.fullmatch(r"Button \{\s*ring\.importFromMac \{ model\.folderWasFound\(\$0\) \}\s*\}", _closure(rows, '"Import history from your Mac"'))
    screen = _code(APP / "SettingsPage.swift")
    assert re.fullmatch(r"Button \{\s*picking = true\s*\}", _closure(screen, '"Choose the folder again"'))
    # The picker's folder branch still saves the Mac folder.
    importer = screen[screen.index(".fileImporter("):]
    assert re.search(r"\} else \{\s*model\.usePickedFolder\(url\)\s*\}", importer)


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
