"""Check in before the score (cleaner look, part 3): with the switch on, today's page asks first and covers
its numbers until an answer or a skip. The rule is RingDiaryCore's (CheckInFirstTests); this file checks the
screen: nothing is dropped, the switch is off unless turned on, and the docs say what it does."""
from pathlib import Path

from test_folded_cards import APP, CORE, HERE, _body, _code

TODAY = _code(APP / "TodayView.swift")
CARDS = _body(TODAY, "func dayCards(")


def test_off_unless_turned_on_and_the_rule_is_the_core_one():
    assert "@AppStorage(CheckInFirst.enabledKey) private var checkInFirst = false" in TODAY
    ring = _code(APP / "SettingsPage.swift")
    assert "@AppStorage(CheckInFirst.enabledKey) private var checkInFirst = false" in ring
    assert "Toggle(CheckInFirst.switchTitle, isOn: $checkInFirst)" in ring
    # One decision for the dashboard and for the phone summary shown before it: the Core rule, with the
    # answer counted only for the day it was reported for. (The fourth call is the moment tint, which is
    # left out while the page waits.)
    assert TODAY.count("CheckInFirst.waits(") == 1 and TODAY.count("checkInWaits(day:") == 6  # Ask Raavu's button (askOffered), and openDay
    assert TODAY.count("CheckInFirst.answer(for: day, reportedDay: checkInAnswerDay, reported: checkInAnswer)") == 2
    assert "Text(CheckInFirst.switchTitle" not in ring and "CheckInFirst.switchNote" in ring
    core = _code(CORE / "CheckInFirst.swift")
    for word in ["import SQLite", "RingKit", "FileManager", "URLSession"]:
        assert word not in core, word


def test_the_check_in_comes_first_and_the_cover_is_given_nothing_of_the_day():
    covered = CARDS.index("if waiting {")
    shown = CARDS.index("} else if nightPage {")
    # One check-in card while waiting, one when not: never both, never neither.
    assert CARDS.count("MorningCheckInCard(") == 2 and CARDS.count("CoveredCards()") == 1
    assert covered < CARDS.index("MorningCheckInCard(") < CARDS.index("CoveredCards()") < shown
    # Every card with a reading comes after an answer or a skip. A redacted one would still draw its ring, bars and colours.
    for card in ["ScoreHero(", "BodyDriftCard(", "LastNightCard(", "VitalsCard(", "ActivityCard(",
                 "ThroughTheDayCard(", "DailyTimelineCard(", "DailyTagsCard("]:
        assert CARDS.index(card) > shown, card
    assert "redacted(" not in CARDS
    # So it looks the same with a score of 20 and of 86.
    cover = _body(TODAY, "struct CoveredCards")
    assert 'EmptyHero(band: "Covered").redacted(reason: .placeholder).accessibilityHidden(true)' in cover
    empty = _body(TODAY, "struct EmptyHero")
    assert empty.count("score: nil") == empty.count("HeroScore(") == 3 and ".allowsHitTesting(false)" in empty
    # Privacy mode replaces the whole day (`.privacyCover`, P2).
    assert "dayCards(page, today: index.today, proxy: proxy)\n                    .privacyCover(privacyMode)" in TODAY


def test_skip_is_always_offered_while_waiting_and_counts_for_the_day():
    card = _body(TODAY, "struct MorningCheckInCard")
    waiting = card[card.index("if waiting {"):]
    assert "Button(CheckInFirst.skip) { onSkip() }" in waiting
    assert "onSkip: { checkInSkippedDay = page.iso }" in CARDS
    assert CARDS.count("onAnswer: { noteCheckIn($0, day: page.iso) }") == 2
    assert "if CheckInFirst.clearedAfterAnswer(was: was, now: answer) { checkInSkippedDay = day }" in TODAY
    # Today learns the answer after each read and each pick, and an unreadable file reports as such.
    assert card.count("report()") >= 4
    assert "return onAnswer(.unreadable)" in card


def test_whether_the_score_was_seen_first_goes_by_all_that_can_show_it():
    """`CheckInFirst.order` decides; the screens only say what was open."""
    card = _body(TODAY, "struct MorningCheckInCard")
    pick = card[card.index("private func pick("):]
    assert ("log.select(feeling, on: day, order: CheckInFirst.order(day: day, covered: waiting, scoreShown: scoreShown,\n"
            "                                                               openDay: scoresOpenDay, widget: widget))") in pick
    assert TODAY.count("scoreShown: page.readiness.score != nil") == 1
    # There may be a widget until iOS has said that there is none.
    assert "@State private var widget = true" in card
    assert (".task(id: scenePhase) {\n            widget = true\n"
            "            guard waiting else { return }\n"
            "            let placed = await PlacedWidget.exists()\n"
            "            if !Task.isCancelled { widget = placed }\n") in card
    placed = _body(_code(APP / "WidgetPublisher.swift"), "func exists()")
    assert "getCurrentConfigurations" in placed and "(try? found.get())?.isEmpty != true" in placed
    # Today's page with its numbers open, another day's page, and Ask Raavu (`CheckInFirst.openDay`).
    today = _body(TODAY, "struct TodayView")
    noted = "scoresOpenDay = CheckInFirst.noted(day, was: scoresOpenDay)"
    assert ".onChange(of: openDay, initial: true) { _, day in\n                if let day, !ring.isDemo { " + noted in today
    asked = _body(today, "private var openDay: String?")
    for part in ["today: dash.index?.today, selected: dash.selected, asking: asking, summary: ring.phoneSummary != nil",
                 "waits: { checkInWaits(day: $0, isToday: true) }"]:
        assert part in asked, part
    # Every other tab, and Settings with its file of all days, also when it was open since the day before.
    tabs = _body(TODAY, "struct MainTabs")
    assert "if !model.isDemo, let day = DashboardDates.wallDay(Date()) { " + noted in _body(tabs, "func noteOpenPage()")
    assert ".onChange(of: tab) { _, _ in noteOpenPage() }" in tabs and ".onChange(of: settingsTab) { _, _ in noteOpenPage() }" in tabs
    assert ".onChange(of: scenePhase) { _, _ in if tab != .today || settingsTab == .today { noteOpenPage() } }" in tabs


def test_the_phone_summary_shown_before_the_dashboard_waits_too_and_honours_privacy_mode():
    phone = _body(TODAY, "func phoneContent(")
    fallback = phone[phone.index("} else if let s = ring.phoneSummary {"):phone.index("} else if dash.failed || ring.syncProblem == .cannotOpenData {\n            PageHeader")]
    assert "let waiting = checkInWaits(day: day, isToday: true)" in fallback
    card = fallback.index("MorningCheckInCard(")
    cards = fallback.index("if waiting { CoveredCards() } else { summaryCards(s, proxy: proxy) }")
    assert fallback.index("if waiting {") < card < cards
    assert fallback.count("summaryCards(") == 1 and ".privacyCover(privacyMode)" in fallback[cards:]
    assert "onSkip: { checkInSkippedDay = day }" in fallback
    # No other page shows a score without that wait.
    assert TODAY.count("summaryCards(s, proxy: proxy)") == 1


def test_docs_and_the_screenshot():
    for name in ["README.md", "CHANGELOG.md", "docs/IPHONE.md", "docs/SCORES.md"]:
        assert "Check in before the score" in (HERE / name).read_text(), name
    assert 'shot "11b-checkin-first-$look" checkin-first' in (HERE / "tools" / "ios_screenshots.sh").read_text()
