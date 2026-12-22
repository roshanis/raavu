"""Every time the app and the widget show goes through `ClockText`, which follows the phone's 12- or 24-hour
clock (issue 178). The rules are tested in ClockTextTests; here, the ways a time has got past it before, and that
the app and the widget set the clock before they draw. The gesture test's packet times (test builds only) stay
"21:40:05"."""

import re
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


def test_no_text_holds_a_fixed_or_a_stored_time():
    """A time written into a sentence, a bare "%02d" hour, or a stored one put into a text as it is."""
    bad = []
    for root in (CORE, IOS / "RingDiary"):
        for path in root.rglob("*.swift"):
            if path.name in ("ClockText.swift", "GestureTestPage.swift"):
                continue
            for n, line in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
                code = re.sub(r"(?<!:)//.*", "", line)
                for text in re.findall(r'"((?:[^"\\]|\\.)*)"', code):
                    if (re.search(r"(?<![\d:T-])[0-2]\d:[0-5]\d(?![\d:])", text) or text == "%02d"
                            or re.search(r"[a-z] \\\((?:\w+\.)*(?:updatedAt|recordedAt)\)", text)):
                        bad.append(f"{path.name}:{n}: {text}")
    assert not bad, "\n".join(bad)


def test_worded_texts_are_shown_on_the_phones_clock():
    """The note, the score lines and the Mac's "last sync" arrive with stored times in them."""
    app = IOS / "RingDiary" / "RingDiary"
    for path in app.glob("*.swift"):
        if path.name != "DashboardData.swift":   # the score lines, whose times are done where they are drawn
            assert "Wording.spacedDurations(" not in path.read_text(encoding="utf-8"), path.name
    assert "Text(ClockText.inText(block.insight))" in (app / "DashboardCards.swift").read_text(encoding="utf-8")
    today = (app / "TodayView.swift").read_text(encoding="utf-8")
    assert "Text(Wording.forScreen(note.text))" in today
    assert "Wording.stampForScreen($0)" in today


def test_what_stays_open_follows_a_change_of_the_clock():
    app = IOS / "RingDiary" / "RingDiary"
    explainers = (app / "MetricExplainers.swift").read_text(encoding="utf-8")
    for block in re.split(r"\n    static (?=let|var)", explainers)[1:]:
        assert "ClockText" not in block or block.startswith("var"), block[:40]
    # A sheet is handed the time itself, never the finished text, and words it while it draws.
    cards = (app / "DashboardCards.swift").read_text(encoding="utf-8")
    assert "    var asOf: Date? = nil\n" in cards and "insight: block.insight)" in cards
    assert "    var asOf: Date? = nil\n" in explainers and "DashboardWording.yours($0, asOf: asOf)" in explainers
    assert "asOf: stepsAsOf," in (app / "TodayView.swift").read_text(encoding="utf-8")
    assert "Text(ClockText.inText(request.insight))" in (app / "ScorePointsSheet.swift").read_text(encoding="utf-8")
    ask = (app / "AskSheet.swift").read_text(encoding="utf-8")
    front = ask[ask.index(".onChange(of: scenePhase)"):]
    assert (front.index("ClockText.followPhone()") < front.index(".onChange(of: ClockText.style)")
            < front.index("answer?.facts = facts(for: query"))
    model = (app / "RingSyncModel.swift").read_text(encoding="utf-8")
    plan = model[model.index("func planAutomaticSync()"):]
    assert plan.index("ClockText.followPhone()") < plan.index("planReminders()")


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
    assert active.index("ClockText.followPhone()") < active.index("model.reload()") < active.index("ring.appBecameActive()")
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
