"""The owner asked to remove the "This phone / Your Mac" menu at the top left of Today (after 0.5.0).
Since 0.7.3 there is no second source either: Today shows this phone's own data, never the Mac's old summary."""
from test_folded_cards import APP, HERE, _code

TODAY = _code(APP / "TodayView.swift")
MODEL = _code(APP / "RingSyncModel.swift")


def test_today_has_no_source_menu_at_the_top_left():
    assert ".topBarLeading" not in TODAY
    assert "sourceMenu" not in TODAY
    assert 'Picker("Show scores from"' not in TODAY
    assert "canCompare" not in MODEL


def test_nothing_on_today_points_at_the_removed_menu():
    assert "menu at the top left" not in TODAY
    assert "menu at the top left" not in (HERE / "docs/IPHONE.md").read_text()


def test_today_shows_only_this_phones_own_data():
    assert "var source: TodaySource { ring.source }" in TODAY
    assert "var source: TodaySource { phoneHasData ? .ring : .none }" in MODEL
    for path in sorted(APP.glob("*.swift")):
        code = _code(path)
        for gone in ("macSummary", "macContent", "macNote", "preferredSource", "SummaryCache", "Freshness", "Your Mac's summary"):
            assert gone not in code, f"{path.name}: {gone}"


def test_the_kept_copy_of_the_macs_summary_goes_and_the_folder_stays():
    """Only the app's own copy is removed. The folder and its bookmark stay for the import of the Mac's backups."""
    summary = _code(APP / "SummaryModel.swift")
    removed = summary[summary.index("private func removeOldSummary()"):summary.index("func usePickedFolder(")]
    assert 'defaults.removeObject(forKey: "lastSummary")' in removed
    # MacFolderTests checks on real files what this removes and what it leaves.
    assert "OldSummaryCopy.remove(from: RingFolder.path)" in removed
    assert summary.count("OldSummaryCopy.") == 1 and "removeItem(" not in summary and summary.count("removeObject(") == 1
    # Never in an app with pretend rings, which reads and keeps nothing.
    made = summary[summary.index("init() {"):]
    assert made.index("guard !RingSyncModel.pretendsRings else { return }") < made.index("removeOldSummary()")
    assert "defaults.data(forKey: SummaryModel.folderBookmarkKey)" in MODEL
    # Reading the Mac's summary used to renew an old bookmark. The import does it now, and only for the folder it read.
    # The bookmark and the shown name change together, on the main actor (`MacFolderFound.keep`, MacFolderTests).
    copy = _code(APP / "MacBackupCopy.swift")
    assert "UserDefaults" not in copy
    assert "MacFolderFound(used: bookmark, fresh: fresh, name: folder.lastPathComponent)" in copy
    found = summary[summary.index("func folderWasFound("):summary.index("nonisolated static let lostAccess")]
    assert "found.keep(saved: defaults.data(forKey: bookmarkKey))" in found
    for line in ("defaults.set(keep.bookmark, forKey: bookmarkKey)", "defaults.set(keep.name, forKey: folderNameKey)", "folderName = keep.name"):
        assert line in found, line
    assert "ring.importFromMac { model.folderWasFound($0) }" in _code(APP / "RingSettingsSection.swift")


def test_the_guides_describe_no_fallback_to_the_mac():
    for doc in ("README.md", "docs/IPHONE.md", "docs/FAQ.md", "docs/ARCHITECTURE.md"):
        text = (HERE / doc).read_text()
        for gone in ("shows the Mac's summary", "shows your Mac's summary", "summary saved earlier"):
            assert gone not in text, f"{doc}: {gone}"


def test_the_changelog_says_the_menu_was_removed():
    # Released in 0.5.1: its section holds the line (it sat under Unreleased until that release).
    release = (HERE / "CHANGELOG.md").read_text().split("## 0.5.1 - ", 1)[1].split("\n## ", 1)[0]
    assert '"This phone / Your Mac" menu' in release


def test_the_readme_says_today_uses_this_phones_data():
    assert "Today uses only this iPhone's own ring history" in (HERE / "README.md").read_text()
