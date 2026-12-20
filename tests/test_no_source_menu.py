"""The owner asked to remove the "This phone / Your Mac" menu at the top left of Today (after 0.5.0).
Today picks its source on its own: the phone's data whenever it has any, otherwise the Mac's summary."""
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


def test_today_still_picks_the_phone_first_and_falls_back_to_the_mac():
    assert "var source: TodaySource { ring.source(macSummary: model.summary) }" in TODAY
    assert "TodaySource.choose(phoneHasData: phoneHasData, hasMacSummary: macSummary != nil" in MODEL


def test_the_changelog_says_the_menu_was_removed():
    # Released in 0.5.1: its section holds the line (it sat under Unreleased until that release).
    release = (HERE / "CHANGELOG.md").read_text().split("## 0.5.1 - ", 1)[1].split("\n## ", 1)[0]
    assert '"This phone / Your Mac" menu' in release


def test_the_readme_says_today_picks_the_phone_first():
    readme = (HERE / "README.md").read_text()
    assert ("Today uses this iPhone's ring history whenever it has any and falls back to the Mac's summary "
            "only when the phone has no ring data, with no menu to switch between them") in readme
