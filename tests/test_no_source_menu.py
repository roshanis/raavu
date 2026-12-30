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


def test_what_was_kept_from_a_mac_goes_and_its_folder_is_left_alone():
    """The app's own copy of the summary and its access to the picked folder go at launch. Nothing in the folder does."""
    summary = _code(APP / "SummaryModel.swift")
    removed = summary[summary.index("private func forgetTheMac()"):]
    removed = removed[:removed.index("\n    }\n")]
    # The names earlier versions stored them under.
    assert ('for key in ["lastSummary", "backupsFolderBookmark", "backupsFolderName"] { defaults.removeObject(forKey: key) }'
            in removed)
    # OldSummaryCopyTests checks on real files what this removes and what it leaves.
    assert "OldSummaryCopy.remove(from: RingFolder.path)" in removed
    assert summary.count("OldSummaryCopy.") == 1 and "removeItem(" not in summary and summary.count("removeObject(") == 1
    # Never in an app with pretend rings, which reads and keeps nothing.
    made = summary[summary.index("init() {"):]
    assert made.index("guard !RingSyncModel.pretendsRings else { return }") < made.index("forgetTheMac()")
    # The phone's own backups folder has a name of its own in the settings, so it stays.
    assert 'static let bookmark = "phoneBackups.folderBookmark"' in _code(APP / "PhoneBackupModel.swift")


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
