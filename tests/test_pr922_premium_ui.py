"""Contract tests for PR 922: premium iOS UI polish items."""
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
APP = ROOT / "ios" / "RingDiary" / "RingDiary"


def test_live_sync_stages_and_animations_are_wired():
    sync_model = (APP / "RingSyncModel.swift").read_text(encoding="utf-8")
    assert "var syncStageLabel: String? = nil" in sync_model
    assert "static func stageKind(for stage: SyncProgress.Stage)" in sync_model

    design = (APP / "DesignSystem.swift").read_text(encoding="utf-8")
    assert ".contentTransition(.numericText())" in design

    ring_screen = (APP / "RingScreen.swift").read_text(encoding="utf-8")
    assert "ring.syncStageLabel" in ring_screen


def test_today_trends_and_ring_polish_controls_are_wired():
    cards = (APP / "DashboardCards.swift").read_text(encoding="utf-8")
    assert ".contextMenu" in cards
    assert "ScoreComparison.compute(" in cards
    # No hidden double-tap on the day title: it sits on the day menu and could keep it from opening.
    assert ".onTapGesture(count: 2)" not in cards
    assert "Return to today" in cards
    assert "UnitFormatting.activityDetails(" in cards
    assert "DayTagUndo(" in cards
    assert 'Button("Undo")' in cards
    assert ".contentTransition(.numericText())" in cards

    today = (APP / "TodayView.swift").read_text(encoding="utf-8")
    assert "DisplayPreferences.privacyModeKey" in today
    assert "DisplayPreferences.compactDashboardKey" in today
    assert ".privacyCover(privacyMode)" in today
    assert ".redacted(reason: .placeholder)" in today
    assert "ring.syncStageLabel" in today

    trends = (APP / "TrendsScreen.swift").read_text(encoding="utf-8")
    assert "DisplayPreferences.privacyModeKey" in trends
    assert "DisplayPreferences.hideStressKey" in trends
    assert "@Environment(\\.units)" in trends
    assert "ring.syncStageLabel" in trends

    ring = (APP / "SettingsPage.swift").read_text(encoding="utf-8")
    assert 'Text("Display")' in ring
    assert 'Picker("Units"' in ring
    assert 'Toggle("Compact dashboard"' in ring
    assert 'Toggle("Hide stress"' in ring
    assert 'Toggle("Hide calorie estimates"' in ring
    assert 'Toggle("Privacy mode"' in ring
    # The section order test_health_docs.py also checks.
    assert ring.index("HealthSection()") < ring.index('Text("Your Mac")')
