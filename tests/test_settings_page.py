"""The Ring tab holds the ring only and the Settings page holds the rest (issue 178, E1). The order and the notes
are SettingsLayout's (SettingsLayoutTests); this file holds the two screens to them."""

import re
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
APP = ROOT / "ios" / "RingDiary" / "RingDiary"
CORE = ROOT / "ios" / "RingDiaryCore" / "Sources" / "RingDiaryCore"


def _code(path: Path) -> str:
    return "\n".join(re.sub(r"(?<!:)//.*", "", line) for line in path.read_text(encoding="utf-8").splitlines())


RING = _code(APP / "RingScreen.swift")
PAGE = _code(APP / "SettingsPage.swift")
HELP = _code(APP / "HelpSection.swift")
LAYOUT = _code(CORE / "SettingsLayout.swift")

# Each part and what draws it on the page.
PARTS = {
    "mornings": "MorningsSection()", "notifications": "NotificationsSection()", "dreams": "DreamSection()",
    "display": 'Text("Display")',
    "health": "HealthSection()", "allDays": "AllDaysSection()", "doctorReport": "DoctorReportSection()",
    "yourBackups": "BackupSection(", "help": "HelpSection()", "deleteAll": "DeleteAllSection()",
    "about": 'Text("About")',
}


def test_the_page_draws_every_part_once_in_the_layouts_order():
    cases = [name.strip() for line in re.findall(r"^\s*case ([\w, ]+)$", LAYOUT, re.M) for name in line.split(",")]
    assert cases == list(PARTS)
    at = [PAGE.index(PARTS[name]) for name in cases]
    assert at == sorted(at)
    for name, drawn in PARTS.items():
        assert PAGE.count(drawn) == 1, name
        assert drawn not in RING, name


def test_the_ring_tab_keeps_the_ring():
    for part in ("RingStatusHeader(", "RingSettingsSection()"):
        assert part in RING, part
        assert part not in PAGE, part
    ring_section = _code(APP / "RingSettingsSection.swift")
    for moved in ("Wake-up time", "Morning reminder", "Weekly summary", "DriftNotice", "ChargeNotice", "ownNeed"):
        assert moved not in ring_section, moved


def test_the_same_gear_opens_settings_on_every_tab():
    """Nobody looks for a morning reminder under "Ring" (#243)."""
    button = PAGE[PAGE.index("struct SettingsButton"):PAGE.index("struct SettingsPage")]
    # With and without its word: VoiceOver reads the label's title either way.
    assert button.count('Label(SettingsLayout.title, systemImage: "gearshape")') == 1
    assert "if showsTitle { label.labelStyle(.titleAndIcon) } else { label.labelStyle(.iconOnly) }" in button
    today, trends = _code(APP / "TodayView.swift"), _code(APP / "TrendsScreen.swift")
    for screen, gear in ((RING, "SettingsButton {"), (trends, "SettingsButton {"), (today, "SettingsButton(showsTitle: false) {")):
        assert screen.count("ToolbarItem(placement: .topBarTrailing) { " + gear + " showingSettings = true } }") == 1
        assert screen.count(".navigationDestination(isPresented: $showingSettings) { SettingsPage() }") == 1
        assert "@Binding var showingSettings: Bool" in screen
    # The last item of Today's bar, inside no condition: there also when Ask Raavu isn't.
    bar = today[today.index("            .toolbar {"):]
    bar = bar[:bar.index("            }\n            .navigationDestination(")]
    assert bar.index("asking = true") < bar.index("\n                ToolbarItem(placement: .topBarTrailing) { SettingsButton(")
    # It belongs to no tab: going to another one closes it, by a tap on the tab, a notification or the widget.
    tabs = today[today.index("struct MainTabs"):today.index("enum PullToSync")]
    for name in ("today", "trends", "ring"):
        assert tabs.count(f"showingSettings: showingSettings(.{name})") == 1, name
    assert "if open { settingsTab = on } else if settingsTab == on { settingsTab = nil }" in tabs
    assert "            if next != tab { closeSettings() }\n            tab = next\n" in tabs
    assert "            closeSettings()\n            tab = requested\n" in tabs
    opened = tabs[tabs.index(".onOpenURL"):]
    assert "            closeSettings()\n            tab = .today\n" in opened
    # Not with something unfinished in it: a filled-in report for the doctor, kept nowhere else, or a share sheet on top.
    close = tabs[tabs.index("private func closeSettings()"):tabs.index("var body: some View")]
    assert "if !DoctorReportModel.isFilledIn, !UIApplication.shared.hasOpenSheet { settingsTab = nil }" in close
    report = _code(APP / "DoctorReportPage.swift")
    assert "static weak var current: DoctorReportModel?" in report and report.count("DoctorReportModel.current = report") == 1
    assert "static var isFilledIn: Bool { current.map { !$0.name.isEmpty || $0.length != .days30 } ?? false }" in report
    assert ".contains { $0.rootViewController?.presentedViewController != nil }" in report
    assert tabs.count("closeSettings()") == 4


def test_help_opens_only_on_a_tap_and_sends_nothing_itself():
    """The words and both addresses are HelpWording's (SettingsLayoutTests)."""
    assert HELP.index('"Check setup"') < HELP.index("HelpWording.emailLink") < HELP.index("HelpWording.websiteLink")
    assert "Link(destination: url) {" in HELP
    # The privacy policy and the terms, near the top of About, before its long paragraphs (#293).
    about = PAGE[PAGE.index("NavigationLink(FeatureTour.title)"):PAGE.index("ForEach(SettingsLayout.about")]
    assert about.index("url: HelpWording.privacyLink)") < about.index("url: HelpWording.termsLink)")
    app = {path.name: _code(path) for path in APP.glob("*.swift")}
    assert [name for name, code in app.items() if "Link(destination:" in code or "openURL" in code] == ["HelpSection.swift"]
    # The only addresses in the app; iPhone Settings is opened by its own URL.
    core = {path.name: _code(path) for path in CORE.glob("*.swift")}
    links = re.compile(r"mailto:|https?://")
    assert [name for name, code in {**app, **core}.items() if links.search(code)] == ["HelpWording.swift"]


def test_refused_notifications_are_said_beside_the_switches():
    """The line used to sit in the Ring section, which is not on the Settings page."""
    model = _code(APP / "RingSyncModel.swift")
    assert model.count("notificationProblem = SettingsLayout.notificationsOff") == 4
    assert model.count("notificationProblem = nil\n") >= 4
    assert not re.search(r"\bmessage = \w+\.notificationsOff", model)
    section = PAGE[PAGE.index("struct NotificationsSection"):]
    assert "if let problem = ring.notificationProblem {" in section


def test_coming_back_to_raavu_looks_at_notifications_again_without_asking():
    """Allowed in iPhone Settings meanwhile: the line goes (SettingsLayoutTests), and no switch is touched."""
    model = _code(APP / "RingSyncModel.swift")
    front = model[model.index("func appBecameActive()"):]
    assert "recheckNotifications()" in front[:front.index("\n    }\n")]
    again = model[model.index("private func recheckNotifications()"):]
    again = again[:again.index("\n    }\n")]
    assert "SettingsLayout.notificationProblem(" in again
    for other in ("requestAuthorization", "remindersOn", "weekReminderOn", "driftNoticeOn", "chargeNoticeOn"):
        assert other not in again, other


def test_no_text_sends_anyone_to_the_ring_tab_for_a_moved_setting():
    moved = r"(Display|Mornings|Morning reminder|Apple Health|Your backups|Your doctor|Your Mac|Setup check|Delete all my data|Your sleep need)"
    paths = [p for p in [*(ROOT / "ios").rglob("*.swift"), ROOT / "README.md", *(ROOT / "docs").glob("*.md")]
             if ".build" not in p.parts]
    assert len(paths) > 100
    for path in paths:
        text = path.read_text(encoding="utf-8")
        assert not re.search(r"Ring(?: tab)?(?: >|,) \**" + moved, text), path.name


def test_every_path_says_whose_settings_it_means():
    """Both have Notifications, Display and Apple Health, so "Settings > Notifications" alone could mean either. The gear is on
    every tab, so no text sends anyone to the Ring tab for it."""
    for path in [*APP.glob("*.swift"), *CORE.glob("*.swift")]:
        for line in _code(path).splitlines():
            for text in re.findall(r'"((?:[^"\\]|\\.)*)"', line):
                assert not re.search(r"(?<!iPhone )(?<!Raavu's )\bSettings(?: >|, Raavu)", text), f"{path.name}: {text}"
                assert "tab > Settings" not in text, f"{path.name}: {text}"


def test_the_rows_symbol_column_grows_with_the_text_size():
    """At a fixed 28pt the widest symbol ran into "Choose my ring again" at the largest text size."""
    code = _code(APP / "DesignSystem.swift")
    row = code[code.index("struct RowIconLabel<"):]
    row = row[:row.index("\n}")]
    assert re.search(r"@ScaledMetric\(relativeTo: \.body\) private var widest", row)
    assert "icon.frame(width: max(28, widest)" in row


def test_every_switch_that_is_on_is_green():
    """Without a colour of its own a switch takes the page's, which is nearly white in dark mode."""
    seen = 0
    for path in sorted(APP.glob("*.swift")):
        for after in path.read_text().split("Toggle(")[1:]:
            seen += 1
            assert ".tint(Status.good)" in after[:600], (path.name, after[:80])
    assert seen >= 20
