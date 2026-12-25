"""What RingDiaryCore works out reaches the screen: the cards and the swipe that no other test asks for."""
import re

from test_folded_cards import APP, CORE, _body, _code

TRENDS = _code(APP / "TrendsScreen.swift")
TODAY = _code(APP / "TodayView.swift")


def test_personal_experiments_are_on_trends_and_kept():
    assert "PersonalExperimentsCard(" in TRENDS
    store = _body(TRENDS, "enum ExperimentStore")
    assert "RingFolder.file(ExperimentFile.name)" in store and "ExperimentFile.read(" in store
    assert "contents = ExperimentStore.read()" in TRENDS
    assert re.search(r"try ExperimentFile\.save\(\w+, to: try ExperimentStore\.url\(\), was: was\)", TRENDS)
    # Every result ends with this, word for word, also in the guide.
    caveat = "Other factors may explain part of this difference."
    assert f'caveat = "{caveat}"' in _code(CORE / "PersonalExperiments.swift")
    assert caveat in (APP.parents[2] / "docs/SCORES.md").read_text()


def test_weekend_sleep_and_coverage_are_on_trends():
    assert "WeekendSleepCard(trends: index.trends)" in TRENDS
    assert "DataCoverageCard(trends: index.trends, throughISO: index.today)" in TRENDS


def test_todays_step_pace_uses_the_days_before_and_the_time_of_the_read():
    assert "page.stepHistory = history" in _code(APP / "PhoneRingStore.swift")
    for page in ["DashboardCards.swift", "MomentCards.swift"]:
        code = _code(APP / page)
        assert "let history = page.stepHistory, let read = stepsReadAt" in code, page
        assert "StepPaceComparison.compute(todayISO: page.iso, todayHourly: hourly, throughHour:" in code, page


def test_a_sideways_swipe_on_today_changes_the_day():
    swipe = TODAY[TODAY.index("DragGesture(minimumDistance: 30)"):]
    swipe = swipe[:swipe.index("\n                    })")]
    # Not after a drag along a chart, and not while scrolling.
    assert "scrubClock.at) > 0.6 else { return }" in swipe
    assert "abs(dx) > abs(dy) * 2" in swipe
    assert "dash.move(dx < 0 ? 1 : -1, store: ring.dashboardStore)" in swipe


def test_no_em_dash_is_shown():
    # The one in AskQuestions.swift is a character a typed question may hold.
    for folder in (APP, CORE):
        for path in folder.glob("*.swift"):
            code = _code(path)
            found = code.count("\u2014") + code.count("\\u{2014}")
            assert found == (1 if path.name == "AskQuestions.swift" else 0), path.name
