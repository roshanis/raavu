"""The switches for Apple Health, the ring's sensors and Display are there, and each is joined to its own setting.
These read the source: the app has no unit tests of its own. What a setting then does is tested in Swift."""
import re

from test_folded_cards import APP, CORE, _body, _code


def _control(code, title):
    """The control named `title`: from its name to the end of its binding."""
    assert code.count(f'("{title}"') == 1, title
    rest = code[code.index(f'("{title}"'):]
    depth = 0
    for at, char in enumerate(rest):
        depth += (char == "(") - (char == ")")
        if depth == 0:
            return rest[:at + 1]
    raise AssertionError(title)


def test_sleep_and_steps_are_sent_to_apple_health_each_by_its_own_switch():
    section, export = _code(APP / "HealthSection.swift"), _code(APP / "HealthExport.swift")
    used = _body(export, "nonisolated static func isKindEnabled(")
    keys = re.findall(r'static let export(?:Sleep|Steps) = "(.+)"', export)
    assert len(set(keys)) == 2, keys
    for kind in ("Sleep", "Steps"):
        control = _control(section, f"Export {kind.lower()}")
        assert f"health.export{kind} }}" in control and f"health.setExport{kind}($0)" in control, kind
        setter = _body(export, f"func setExport{kind}(")
        assert f"export{kind} = on" in setter and f"defaults.set(on, forKey: Key.export{kind})" in setter, kind
        assert re.search(rf"case \.{kind.lower()}: return .*Key\.export{kind}\)", used), kind
    assert "isKindEnabled: { HealthExportModel.isKindEnabled($0) }" in _body(export, "func makeRunner()")


def test_the_sensor_settings_reach_the_profile_the_ring_gets():
    group = _code(APP / "RingSettingsSection.swift")
    group = group[group.index('DisclosureGroup("Sensor logging settings"'):group.index('DisclosureGroup("Last sync details"')]
    profile = _body(_code(APP / "PhoneRingStore.swift"), "static func loggingProfile(for prefs")
    for title, field, sent in (("Heart rate interval", "hrIntervalMinutes", ".heartRate(enabled: true, intervalMinutes: "),
                               ("Blood oxygen (SpO2)", "spo2Enabled", ".spo2(enabled: "),
                               ("Daytime stress", "stressEnabled", ".stress(enabled: ")):
        control = _control(group, title)
        assert f"ring.loggingPrefs.{field} }}" in control and f"next.{field} = " in control, title
        assert "ring.setLoggingPreferences(next)" in control, title
        assert f"{sent}prefs.{field})" in profile, title
    assert "ForEach(RingLoggingPreferences.hrIntervalChoices" in group
    choices = _code(CORE / "RingLoggingPreferences.swift")
    assert "static let hrIntervalChoices: [Int] = [5, 10, 15, 30]" in choices, "docs/IPHONE.md names these four"
    model = _code(APP / "RingSyncModel.swift")
    kept = _body(model, "func setLoggingPreferences(")
    # Kept, and compared with the ring's own settings at the next whole sync.
    assert "loggingPrefs = next" in kept and "forKey: Key.loggingPrefs)" in kept and "loggingIsOn = false" in kept
    assert "PhoneRingStore.loggingProfile(for: loggingPrefs)" in _body(model, "var desiredLoggingProfile")
    assert "(profile ?? loggingKnown.toPass(desiredLoggingProfile))" in model


def test_every_display_control_changes_a_screen():
    """Each one in Settings > Display is there, keeps its own choice, and the screen it is about reads it."""
    page = _code(APP / "SettingsPage.swift")
    polish = _code(CORE / "DisplayPolish.swift")
    keys = set(re.findall(r"public static let (\w+Key) = ", polish[polish.index("public enum DisplayPreferences"):]))
    controls = {"compactDashboardKey": "Compact dashboard", "hideStressKey": "Hide stress",
                "hideCaloriesKey": "Hide calorie estimates", "privacyModeKey": "Privacy mode"}
    assert keys == set(controls)
    for key, title in controls.items():
        kept = re.search(rf"@AppStorage\(DisplayPreferences\.{key}\) private var (\w+)", page)
        assert kept and _control(page, title) == f'("{title}", isOn: ${kept[1]})', title
    units = page[page.index('Picker("Units"'):]
    assert "set: { pickedUnits = $0 }" in units[:units.index("ForEach(UnitSystem.allCases")]
    assert "@AppStorage(UnitSystem.storageKey) private var pickedUnits" in page
    readers = {key: {path.name for path in APP.glob("*.swift") if f"DisplayPreferences.{key}" in _code(path)} for key in keys}
    assert "TodayView.swift" in readers["compactDashboardKey"]
    assert readers["privacyModeKey"] >= {"TodayView.swift", "TrendsScreen.swift"}
    assert readers["hideStressKey"] >= {"DashboardCards.swift", "TrendsScreen.swift"}
    activity = _code(APP / "DashboardCards.swift")
    assert "@AppStorage(DisplayPreferences.hideCaloriesKey) private var hideCalories" in activity
    line = activity[activity.index("UnitFormatting.activityDetails("):]
    assert re.match(r"[^\n]*\n[^\n]*\n\s*system: unitSystem,\n\s*hideCalories: hideCalories\)", line)
