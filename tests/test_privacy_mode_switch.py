"""Privacy mode is one switch under Ring tab > Settings > Display; Today and Trends have no eye button."""
from pathlib import Path

HERE = Path(__file__).resolve().parent.parent
APP = HERE / "ios" / "RingDiary" / "RingDiary"


def _read(name: str) -> str:
    return (APP / name).read_text(encoding="utf-8")


def test_no_eye_button_on_today_or_trends():
    for name in ("TodayView.swift", "TrendsScreen.swift"):
        text = _read(name)
        # Only the button is banned: a label that is not a control may still use the symbol.
        assert 'privacyMode ? "eye.slash" : "eye"' not in text, name
        # The corner has the Settings gear, and on Today Ask Raavu before it.
        corner = text.split("ToolbarItem(placement: .topBarTrailing) {")[1:]
        assert corner.pop().startswith(" SettingsButton"), name
        assert ["Ask Raavu" in item[:300] for item in corner] == ([True] if name == "TodayView.swift" else []), name
        assert ".primaryAction" not in text, name
        assert "privacyMode.toggle()" not in text, name
        assert "Hide readings" not in text and "Show readings" not in text, name


def test_the_switch_is_the_only_control():
    writers = [p.name for p in sorted(APP.rglob("*.swift"))
               if "$privacyMode" in p.read_text(encoding="utf-8")
               or "privacyMode.toggle()" in p.read_text(encoding="utf-8")
               or "privacyMode =" in p.read_text(encoding="utf-8").replace("privacyMode = false", "")]
    assert writers == ["SettingsPage.swift"]
    ring = _read("SettingsPage.swift")
    assert 'Toggle("Privacy mode", isOn: $privacyMode)' in ring
    assert "@AppStorage(DisplayPreferences.privacyModeKey) private var privacyMode = false" in ring
    # The note under Display says what it covers and where to turn it off.
    assert ".settingNote(SettingsLayout.privacyNote)" in ring
    # Switching it tells the sync model, which writes the widget's entry again at once (P2).
    assert "ring.privacyModeChanged()" in ring


def test_both_pages_still_cover_their_numbers():
    """Promise P2: the readings are replaced by the cover (not drawn at all), not only redacted, so charts,
    colours, explainers and VoiceOver labels go with them."""
    today = _read("TodayView.swift")
    trends = _read("TrendsScreen.swift")
    for text in (today, trends):
        assert "@AppStorage(DisplayPreferences.privacyModeKey) private var privacyMode = false" in text
        assert ".redacted(reason: privacyMode" not in text
        assert "privacyMode ||" not in text
    # Today: the day's cards, the day kept while another is read, and the short summary; Trends: last week and the charts.
    assert today.count(".privacyCover(privacyMode)") == 3
    assert trends.count(".privacyCover(privacyMode)") == 2
    # A covered week is not marked as read.
    assert "guard !privacyMode, let week = dash.week" in trends


def test_docs_say_where_the_switch_is():
    assert "Ring tab > Settings > Display > Privacy mode" in (HERE / "docs" / "IPHONE.md").read_text(encoding="utf-8")
    assert "no button on Today or Trends" in (HERE / "README.md").read_text(encoding="utf-8")
    assert "eye button is gone" in (HERE / "CHANGELOG.md").read_text(encoding="utf-8")


def test_the_dimmed_previous_day_is_covered_too():
    """While the next day is read, the previous day stays dimmed in place: Privacy mode covers it as well."""
    today = _read("TodayView.swift")
    assert ("dayCards(previous, today: index.today, proxy: proxy, live: false)\n"
            "                    .privacyCover(privacyMode)") in today


def test_the_report_preview_on_the_ring_tab_is_covered_and_sharing_waits():
    """Codex's review of PR 109: the doctor report's preview (Ring tab) showed averages in Privacy mode."""
    page = _read("DoctorReportPage.swift")
    assert "@AppStorage(DisplayPreferences.privacyModeKey) private var privacyMode = false" in page
    assert "preview\n                        .privacyCover(privacyMode)" in page
    assert ".disabled(!report.canShare || privacyMode)" in page
    assert ".disabled(!report.canShare || report.makingData || privacyMode)" in page
    assert "DoctorReportWording.privacyFooter" in page


def test_a_failed_hidden_widget_write_is_handled():
    """Codex's review of PR 109: a refused write must not leave the old scores on the widget."""
    pub = _read("WidgetPublisher.swift")
    assert "WidgetWrite.publish(snapshot, previous: current()" in pub
    assert "SecItemDelete(WidgetKeychain.query as CFDictionary)" in pub
    sync = _read("RingSyncModel.swift")
    assert "refreshWidgetClock(foreground: true)" in sync
    assert "WidgetPublisher.update(foreground: foreground, hidden: hidden, clockReload: change.reload) { publishWidget() }" in sync
    assert pub.index("if action.publish { publish() }") < pub.index("if action.reload { WidgetCenter")
    rules = (APP.parents[1] / "RingDiaryCore/Sources/RingDiaryCore/WidgetFaceRules.swift").read_text(encoding="utf-8")
    assert "retry = WidgetWrite.retryOnForeground(outcome)" in rules
    assert "let publish = foreground && (retry || (hidden && askAtOpening))" in rules
    assert "return (publish, !publish && !hidden && (first || clockReload))" in rules


def test_the_ring_tab_warns_when_the_widget_may_still_show_old_scores():
    """Codex's second review of PR 109: if the widget's entry can be neither replaced nor removed, the switch
    must not quietly promise the widget is hidden."""
    ring = _read("SettingsPage.swift")
    # Set only while Privacy mode or App lock hides the widget's readings (the last line).
    assert "if ring.widgetMayShowOldScores {" in ring
    assert 'Label(WidgetWrite.oldScoresWarning, systemImage: "exclamationmark.triangle")' in ring
    assert '.accessibilityLabel("Warning. " + WidgetWrite.oldScoresWarning)' in ring
    sync = _read("RingSyncModel.swift")
    assert "@Published private(set) var widgetMayShowOldScores = false" in sync
    assert "widgetMayShowOldScores = hidden && WidgetWrite.widgetMayShowOldScores(outcome)" in sync
