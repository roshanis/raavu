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
LAYOUT = _code(CORE / "SettingsLayout.swift")

# Each part and what draws it on the page.
PARTS = {
    "mornings": "MorningsSection()", "notifications": "NotificationsSection()", "dreams": "DreamSection()",
    "display": 'Text("Display")',
    "health": "HealthSection()", "allDays": "AllDaysSection()", "doctorReport": "DoctorReportSection()",
    "yourMac": "MacImportRows()",
    "yourBackups": "BackupSection(", "setupCheck": "SetupCheckSection()", "deleteAll": "DeleteAllSection()",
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


def test_the_ring_tab_keeps_the_ring_and_opens_settings_with_a_labelled_button():
    for part in ("RingStatusHeader(", "RingSettingsSection()"):
        assert part in RING, part
        assert part not in PAGE, part
    button = RING[RING.index("ToolbarItem("):]
    assert button.index("showingSettings = true") < button.index('Label(SettingsLayout.title, systemImage: "gearshape")')
    assert ".labelStyle(.titleAndIcon)" in button[:button.index(".navigationTitle(")]
    assert ".navigationDestination(isPresented: $showingSettings) { SettingsPage() }" in RING
    section = _code(APP / "RingSettingsSection.swift")
    ring_section = section[:section.index("struct MacImportRows")]
    for moved in ("Wake-up time", "Morning reminder", "Weekly summary", "DriftNotice", "ownNeed"):
        assert moved not in ring_section, moved


def test_refused_notifications_are_said_beside_the_switches():
    """The line used to sit in the Ring section, which is not on the Settings page."""
    model = _code(APP / "RingSyncModel.swift")
    assert model.count("notificationProblem = SettingsLayout.notificationsOff") == 3
    assert model.count("notificationProblem = nil\n") >= 3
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
    for other in ("requestAuthorization", "remindersOn", "weekReminderOn", "driftNoticeOn"):
        assert other not in again, other


def test_no_text_sends_anyone_to_the_ring_tab_for_a_moved_setting():
    moved = r"(Display|Mornings|Morning reminder|Apple Health|Your backups|Your doctor|Your Mac|Setup check|Delete all my data|Your sleep need)"
    paths = [p for p in [*(ROOT / "ios").rglob("*.swift"), ROOT / "README.md", *(ROOT / "docs").glob("*.md")]
             if ".build" not in p.parts]
    assert len(paths) > 100
    for path in paths:
        text = path.read_text(encoding="utf-8")
        assert not re.search(r"Ring(?: tab)?(?: >|,) \**" + moved, text), path.name


def test_the_phones_own_settings_are_called_iphone_settings():
    """With a page of Raavu's own called Settings, "Settings > Bluetooth" alone could mean either."""
    for path in [*APP.glob("*.swift"), *CORE.glob("*.swift")]:
        for line in _code(path).splitlines():
            for text in re.findall(r'"((?:[^"\\]|\\.)*)"', line):
                assert not re.search(r"(?<!iPhone )(?<!tab > )\bSettings(?: >|, Raavu)", text), f"{path.name}: {text}"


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
