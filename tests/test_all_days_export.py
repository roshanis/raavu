"""All your days in one file: asked for, protected, removed, and only ever shared by hand.

Source checks on the SwiftUI page (the app target is built only on a Mac); the file itself is tested in Swift
(AllDaysExportTests).
"""
import re
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
APP = ROOT / "ios" / "RingDiary" / "RingDiary"
PAGE = (APP / "AllDaysPage.swift").read_text(encoding="utf-8")
EXPORT = (ROOT / "ios/RingKit/Sources/RingReport/AllDaysExport.swift").read_text(encoding="utf-8")


def test_the_file_is_made_only_after_the_owner_confirms_and_only_with_every_part():
    write = PAGE[PAGE.index("private func write("):PAGE.index("/// The page closed or Privacy mode")]
    assert write.index("DeviceOwner.confirm(") < write.index("store.firstDay()") < write.index("TempExport.write(into: dir")
    assert "let felt = checkedIn.shownLog, times != .notReadable else { throw Stop.unreadable }" in write
    assert "guard !tagged.isDamaged, !checkedIn.isDamaged, times == nil else { throw Stop.damaged }" in write
    assert ".completeFileProtection]" in write and "FileProtectionType.complete" in write
    make = PAGE[PAGE.index("func make(store:"):PAGE.index("private func write(")]
    # Made-up rings and a running deletion make no file, and the deletion waits for one being made.
    assert "!RingSyncModel.pretendsRings, !making, !DeleteAllRun.shared.blocksWork" in make
    assert make.count("Self.writing += 1") == make.count("Self.writing -= 1") == 1
    assert "AllDaysModel.isWriting" in (APP / "DeleteAllRun.swift").read_text(encoding="utf-8")


def test_a_closed_page_or_privacy_mode_shows_and_keeps_nothing():
    assert ".onChange(of: privacyMode) { _, hidden in if hidden { export.cancel() } }" in PAGE
    assert ".onDisappear { export.cancel() }" in PAGE
    assert ".disabled(export.making || privacyMode" in PAGE
    assert "if ticket.isCurrent(id) { files = urls } else { DoctorReportFiles.remove(dir) }" in PAGE
    cancel = PAGE[PAGE.index("func cancel()"):]
    assert "ticket.invalidate()" in cancel and "sharingEnded()" in cancel


def test_the_guide_names_every_column():
    names = re.findall(r'Column\(name: "(\w+)"', EXPORT)
    assert len(names) == 23
    guide = (ROOT / "docs" / "EXPORT.md").read_text(encoding="utf-8")
    for name in names:
        assert f"`{name}`" in guide, name


def test_the_readme_promises_that_old_files_keep_opening():
    readme = (ROOT / "README.md").read_text(encoding="utf-8")
    assert "You can read it without Raavu, and old files keep opening" in readme
