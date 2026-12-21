"""Every time the app and the widget show goes through `ClockText`, which follows the phone's 12- or 24-hour
clock (issue 178). The rules are tested in ClockTextTests; here, that nothing formats a time on its own and that
the app and the widget set the clock before they draw."""

from pathlib import Path

IOS = Path(__file__).resolve().parents[1] / "ios"
CORE = IOS / "RingDiaryCore" / "Sources" / "RingDiaryCore"


def test_only_clock_text_formats_a_time_of_day():
    bad = []
    for root in (CORE, IOS / "RingDiary"):
        for path in root.rglob("*.swift"):
            if path.name == "ClockText.swift":
                continue
            for n, line in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
                if "%02d:" in line and not line.strip().startswith("//"):
                    bad.append(f"{path.name}:{n}: {line.strip()}")
    assert not bad, "\n".join(bad)


def test_the_stored_form_is_only_calculated_with():
    """`WallClock.clock` ("22:41") is for comparing; `WallClock.shown` is for the screen."""
    uses = [f"{p.name}: {ln.strip()}" for root in (CORE, IOS / "RingDiary") for p in root.rglob("*.swift")
            for ln in p.read_text(encoding="utf-8").splitlines()
            if "WallClock.clock(" in ln and not ln.strip().startswith("//")]
    for use in uses:
        assert "Int(" in use or "!= nil" in use or "let hm = " in use, use


def test_the_app_and_the_widget_follow_the_phone_before_they_draw():
    app = (IOS / "RingDiary" / "RingDiary" / "RingDiaryApp.swift").read_text(encoding="utf-8")
    assert "    init() {\n        ClockText.followPhone()\n" in app
    active = app[app.index("if phase == .active {"):]
    assert active.index("ClockText.followPhone()") < active.index("model.reload()")
    widget = (IOS / "RingDiary" / "RingWidget" / "ScoresProvider.swift").read_text(encoding="utf-8")
    for name in ("getSnapshot", "getTimeline"):
        body = widget[widget.index(f"func {name}("):]
        assert body.splitlines()[1].strip() == "ClockText.followPhone()", name


def test_the_score_history_keeps_storing_24_hour_times():
    model = (IOS / "RingDiary" / "RingDiary" / "DashboardModel.swift").read_text(encoding="utf-8")
    assert "recordedAt: String(WallClock.isoMinute(Date()).suffix(5))," in model


def test_every_app_file_that_uses_the_clock_imports_it():
    """The app is built only by the ios check, so a missing import is caught here first."""
    for path in (IOS / "RingDiary").rglob("*.swift"):
        text = path.read_text(encoding="utf-8")
        if "ClockText." in text or "WallClock." in text:
            assert "\nimport RingDiaryCore\n" in "\n" + text, path.name
