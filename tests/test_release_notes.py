"""About's release rows: the version, date and what's new in the app agree with CHANGELOG.md and the project."""
import re
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
APP = ROOT / "ios/RingDiary/RingDiary"
NOTES = (ROOT / "ios/RingDiaryCore/Sources/RingDiaryCore/ReleaseNotes.swift").read_text(encoding="utf-8")
CURRENT = NOTES[NOTES.index("static let current"):NOTES.index("static let versionLabel")]


def test_the_notes_are_for_the_newest_release_heading_and_the_app_version():
    version = re.search(r'version: "([^"]+)"', CURRENT).group(1)
    day = re.search(r'day: "([^"]+)"', CURRENT).group(1)
    changelog = (ROOT / "CHANGELOG.md").read_text(encoding="utf-8")
    newest = re.search(r"^## (\d+\.\d+\.\d+) - (\d{4}-\d{2}-\d{2})$", changelog, re.M).groups()
    assert (version, day) == newest
    project = (ROOT / "ios/RingDiary/RingDiary.xcodeproj/project.pbxproj").read_text(encoding="utf-8")
    assert set(re.findall(r"MARKETING_VERSION = ([^;]+);", project)) == {version}


def test_about_starts_with_the_release_rows():
    page = (APP / "SettingsPage.swift").read_text(encoding="utf-8")
    about = page[page.rindex("Section {", 0, page.index('Text("About")')):page.index('Text("About")')]
    assert about.index("ReleaseRows()") < about.index("AppExpiry.message") < about.index("SettingsLayout.about")


def test_the_rows_read_the_apps_own_version_and_hide_notes_for_another():
    rows = (APP / "ReleaseRows.swift").read_text(encoding="utf-8")
    assert "Bundle.main.infoDictionary" in rows
    gate = rows.index("if let notes = ReleaseNotes.shown(appVersion: versions.app)")
    assert rows.index("ReleaseNotes.versionText(") < gate < rows.index("notes.dayText()") < rows.index("notes.changes")
