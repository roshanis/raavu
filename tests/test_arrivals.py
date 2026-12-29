"""What flies into the first thing on Today at each time of day (issue 274): the app does with `Arrival` what its rules say.
When each plays, and where every bird, butterfly, stroke of water and firefly is: ArrivalTests and FlockTests (Swift).
"""
from test_folded_cards import APP, CORE, HERE, _body, _code

TODAY = _code(APP / "TodayView.swift")
MOMENTS = _code(APP / "MomentCards.swift")
CARDS = _code(APP / "DashboardCards.swift")
VIEW = _code(APP / "ArrivalView.swift")


def test_each_card_gets_its_own_at_its_own_time_of_day():
    cards = _body(TODAY, "func dayCards(")
    for where, given in [
        ("NightPageCard(", "arrival: arrival(moment, at: .night, known: true,"),
        ("ScoreHero(", "arrival: arrival(moment, at: .morning, known: page.readiness.score != nil, reading: ring.isSyncing,"),
        ("StepsNowCard(", "arrival: arrival(moment, at: .day, known: stepsKnown, day: page.iso)"),
        ("YourDayCard(", "arrival: arrival(moment, at: .evening, known: stepsKnown, day: page.iso)"),
    ]:
        assert cards.index(where) < cards.index(given), given
    assert "let stepsKnown = stepsAsOf != nil && page.steps != nil" in cards
    # At night the day is the one the evening belongs to, so midnight doesn't bring the fireflies back.
    assert "day: evening(page, today: today, minute: minute, now: now))," in cards


def test_P2_nothing_flies_without_a_moment_so_none_in_privacy_mode_or_before_the_check_in():
    given = _body(TODAY, "private func arrival(")
    assert "guard let moment, moment == part, !ring.isDemo || ArrivalSample.isOn else { return nil }" in given
    assert "moves: !reduceMotion && !ProcessInfo.processInfo.isLowPowerModeEnabled," in given
    assert "inSight: nothingInFront && scenePhase == .active && !appCovered)" in given
    assert "guard isToday, live, !waiting, !privacyMode else { return nil }" in _body(TODAY, "func todayMoment(")
    # Where the birds land on Trends is the score.
    assert "!redactionReasons.contains(.placeholder)" in _body(VIEW, "struct NightBirds")


def test_the_number_is_hidden_only_while_something_flies_and_a_tap_shows_it():
    number = _body(MOMENTS, "private struct MomentNumber")
    assert ".arrives(arrival, arriving, number: value)" in number
    assert ".onTapGesture { arriving.finish(arrival) }" in number
    # VoiceOver has it at once: a hidden view says nothing, so the words are given here.
    assert ".accessibilityElement(children: .ignore)" in number
    assert '.accessibilityLabel("\\(label), \\(value)")' in number
    lead = _body(CARDS, "private func leadColumn(")
    assert ".arrives(landing, arriving, number:" in lead and lead.count(".opacity(shown)") == 3
    tap = _body(CARDS, "private func tapped(")
    assert "arriving.hides(landing) { arriving.finish(landing) } else { explain(s) }" in tap
    # At accessibility text sizes the first score is a row without birds, so it never waits.
    assert "typeSize.isAccessibilitySize ? nil : arrival" in CARDS
    hides = _body(VIEW, "func hides(")
    assert "guard let moment else { return false }" in hides
    assert "flight == nil ? moment.waits(played: played) : !landed" in hides
    night = _body(MOMENTS, "struct NightPageCard")
    assert ".arrives(arrival, arriving, number: nil)" in night and ".onTapGesture { arriving.finish(arrival) }" in night


def test_out_of_sight_or_in_low_power_mode_it_is_over():
    play = _body(VIEW, "private struct ArrivesModifier")
    assert "guard now.goesOn(since: start) else { return arriving.end() }" in play
    assert "now.starts(played: arriving.played) else { return }" in play
    assert "if ProcessInfo.processInfo.isLowPowerModeEnabled { arriving.end() }" in play
    # Noted when they know where to go, so an app that ends in the middle doesn't play it again.
    assert play.index("flight.aim(at: places,") < play.index("arriving.played = now.stamp") < play.index("arriving.landed = true")
    assert "if number != nil, places.isEmpty { return arriving.finish(moment) }" in play


def test_the_held_pictures_are_for_the_simulator_only():
    sample = _body(VIEW, "enum ArrivalSample")
    assert sample.index("#if DEBUG && targetEnvironment(simulator)") < sample.index('"demo.arrival"') < sample.index("#else")
    shots = (HERE / "tools" / "ios_screenshots.sh").read_text(encoding="utf-8")
    assert '-demo.arrival "$held"' in shots and "activity-birds" in shots and "why-readiness" in shots


def test_the_guides_say_what_flies():
    scores = (HERE / "docs" / "SCORES.md").read_text(encoding="utf-8")
    section = scores[scores.index("- **What flies in**"):].split("\n", 1)[0]
    for word in ("starlings", "butterflies", "water", "fireflies", "about 5 seconds", "at a tap", "VoiceOver", "Reduce Motion",
                 "Low Power Mode", "Privacy mode", "Same order all day"):
        assert word in section, word
    assert "something last flew into the first number on Today" in (HERE / "docs" / "PRIVACY.md").read_text(encoding="utf-8")
    assert (CORE / "Arrival.swift").exists()


def test_the_butterflies_are_drawn_whole_and_often_enough():
    flight = _body(VIEW, "final class SwarmFlight")
    # Their wings are shapes, not streaks along their way, and at 30 pictures a second shapes jump.
    assert "gap: arrival == .butterflies ? SwarmFlight.sixty : SwarmFlight.thirty)" in flight and "thirty = 0.03, sixty = 0.015" in flight
    # A left wing is a right one's mirror image: in one path the two leave holes where they cross.
    assert "let i = w.color * 2 + (side < 0 ? 0 : 1)" in flight
