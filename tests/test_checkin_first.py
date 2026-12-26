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
    assert TODAY.count("CheckInFirst.waits(") == 1 and TODAY.count("checkInWaits(day:") == 7  # Ask Raavu's button (askOffered), and twice openDay
    assert TODAY.count("CheckInFirst.answer(for: day, reportedDay: checkInAnswerDay, reported: checkInAnswer)") == 2
    assert "Text(CheckInFirst.switchTitle" not in ring and "CheckInFirst.switchNote" in ring
    core = _code(CORE / "CheckInFirst.swift")
    for word in ["import SQLite", "RingKit", "FileManager", "URLSession"]:
        assert word not in core, word


def test_the_check_in_comes_first_and_everything_else_is_covered_not_removed():
    first = CARDS.index("if isToday, waiting {")
    hero = CARDS.index("ScoreHero(")
    assert first < CARDS.index("Group {") < hero
    # One card while waiting, one when not: never both, never neither.
    assert CARDS.count("MorningCheckInCard(") == 2 and "if isToday, !waiting {" in CARDS
    tail = CARDS[CARDS.index('.id("tags")'):]
    # The check-in wait blurs the group; Privacy mode replaces the whole day (`.privacyCover`, P2) around it.
    assert "dayCards(page, today: index.today, proxy: proxy)\n                    .privacyCover(privacyMode)" in TODAY
    for line in [".redacted(reason: waiting ? .placeholder : [])", ".allowsHitTesting(!waiting)",
                 ".accessibilityHidden(waiting)"]:
        assert line in tail, line
    # Every card of the page is still built inside the covered group.
    group = CARDS[CARDS.index("Group {"):]
    for card in ["ScoreHero(", "BodyDriftCard(", "LastNightCard(", "VitalsCard(", "ActivityCard(",
                 "ThroughTheDayCard(", "DailyTimelineCard(", "DailyTagsCard("]:
        assert card in group, card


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
    assert ".task(id: scenePhase) { if waiting { widget = await PlacedWidget.exists() } }" in card
    placed = _body(_code(APP / "WidgetPublisher.swift"), "func exists()")
    assert "getCurrentConfigurations" in placed and "(try? found.get())?.isEmpty != true" in placed
    # Today's page with its numbers open, another day's page, and Ask Raavu.
    today = _body(TODAY, "struct TodayView")
    assert ".onChange(of: openDay, initial: true) { _, day in\n                if let day, !ring.isDemo { scoresOpenDay = day }" in today
    assert "(dash.selected ?? index.today) == index.today && !asking" in today
    # Every other tab, also when it was open since the day before.
    tabs = _body(TODAY, "struct MainTabs")
    assert ".onChange(of: tab) { _, _ in noteOtherTab() }" in tabs
    assert ".onChange(of: scenePhase) { _, _ in if tab != .today { noteOtherTab() } }" in tabs


def test_the_phone_summary_shown_before_the_dashboard_waits_too_and_honours_privacy_mode():
    phone = _body(TODAY, "func phoneContent(")
    fallback = phone[phone.index("} else if let s = ring.phoneSummary {"):phone.index("} else if dash.failed || ring.syncProblem == .cannotOpenData {\n            PageHeader")]
    assert "let waiting = checkInWaits(day: day, isToday: true)" in fallback
    card = fallback.index("MorningCheckInCard(")
    cards = fallback.index("summaryCards(s, proxy: proxy)")
    assert fallback.index("if waiting {") < card < cards
    after = fallback[cards:]
    for line in [".redacted(reason: waiting ? .placeholder : [])", ".privacyCover(privacyMode)",
                 ".allowsHitTesting(!waiting)", ".accessibilityHidden(waiting)"]:
        assert line in after, line
    assert "onSkip: { checkInSkippedDay = day }" in fallback
    # The Mac's summary is another path and is left as it was.
    mac = _body(TODAY, "func macContent(")
    assert "checkInWaits" not in mac and "MorningCheckInCard(" not in mac


def test_docs_and_the_screenshot():
    for name in ["README.md", "CHANGELOG.md", "docs/IPHONE.md", "docs/SCORES.md"]:
        assert "Check in before the score" in (HERE / name).read_text(), name
    assert 'shot "11b-checkin-first-$look" checkin-first' in (HERE / "tools" / "ios_screenshots.sh").read_text()
