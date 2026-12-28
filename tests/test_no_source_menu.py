"""The owner asked to remove the "This phone / Your Mac" menu at the top left of Today (after 0.5.0).
Since 0.8.2 there is no second source either: Today shows this phone's own data, never the Mac's old summary."""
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
    assert "RingFolder.file(TodaySummary.fileName)" in removed
    assert summary.count("removeItem(") == 1 and summary.count("removeObject(") == 1
    # Never in an app with pretend rings, which reads and keeps nothing.
    made = summary[summary.index("init() {"):]
    assert made.index("guard !RingSyncModel.pretendsRings else { return }") < made.index("removeOldSummary()")
    assert "defaults.data(forKey: SummaryModel.folderBookmarkKey)" in MODEL
    # Reading the Mac's summary used to renew an old bookmark. The import does it now, and only for the folder it read.
    copy = _code(APP / "MacBackupCopy.swift")
    assert "if stale, defaults.data(forKey: key) == bookmark," in copy
    assert "defaults.set(fresh, forKey: key)" in copy


def test_the_changelog_says_the_menu_was_removed():
    # Released in 0.5.1: its section holds the line (it sat under Unreleased until that release).
    release = (HERE / "CHANGELOG.md").read_text().split("## 0.5.1 - ", 1)[1].split("\n## ", 1)[0]
    assert '"This phone / Your Mac" menu' in release


def test_the_readme_says_today_uses_this_phones_data():
    assert "Today uses only this iPhone's own ring history" in (HERE / "README.md").read_text()
