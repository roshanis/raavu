"""Contract tests for PR 915: configurable ring HR interval and sensor toggles."""

from pathlib import Path

REPO = Path(__file__).resolve().parent.parent
PREFS = REPO / "ios" / "RingDiaryCore" / "Sources" / "RingDiaryCore" / "RingLoggingPreferences.swift"
STORE = REPO / "ios" / "RingDiary" / "RingDiary" / "PhoneRingStore.swift"
MODEL = REPO / "ios" / "RingDiary" / "RingDiary" / "RingSyncModel.swift"
SETTINGS = REPO / "ios" / "RingDiary" / "RingDiary" / "RingSettingsSection.swift"


def test_ring_logging_preferences_and_ui_wiring():
    prefs = PREFS.read_text(encoding="utf-8")
    store = STORE.read_text(encoding="utf-8")
    model = MODEL.read_text(encoding="utf-8")
    settings = SETTINGS.read_text(encoding="utf-8")

    assert "hrIntervalChoices: [Int] = [5, 10, 15, 30]" in prefs
    assert "defaultHRInterval = 30" in prefs
    assert "\u2014" not in prefs

    assert "static func loggingProfile(for prefs: RingLoggingPreferences)" in store
    assert "static let loggingProfile: SettingsProfile = loggingProfile(for: .standard)" in store

    assert "func setLoggingPreferences(" in model
    assert "desiredLoggingProfile" in model

    assert 'DisclosureGroup("Sensor logging settings"' in settings
    assert 'Picker("Heart rate interval"' in settings
    assert 'Toggle("Blood oxygen (SpO2)"' in settings
    assert 'Toggle("Daytime stress"' in settings
    assert "\u2014" not in settings


def test_the_resting_heart_rate_page_names_no_interval():
    # A ring can be on another interval than the app's own choices, so the page names none.
    page = (REPO / "ios" / "RingDiary" / "RingDiary" / "MetricExplainers.swift").read_text(encoding="utf-8")
    resting = page[page.index("static var restingHeartRate"):page.index("static let hrv")]
    assert "reads your heart rate at intervals" in resting and "minutes" not in resting and "the lowest of" not in resting
