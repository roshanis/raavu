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
        ("NightPageCard(", "arrival: arrival(moment, at: .night, known: true, page: page)"),
        ("ScoreHero(", "arrival: arrival(moment, at: .morning, known: page.readiness.score != nil, reading: ring.isSyncing,"),
        ("StepsNowCard(", "arrival: arrival(moment, at: .day, known: stepsKnown, page: page)"),
        ("YourDayCard(", "arrival: arrival(moment, at: .evening, known: stepsKnown, page: page)"),
    ]:
        assert cards.index(where) < cards.index(given), given
    assert "let stepsKnown = stepsAsOf != nil && page.steps != nil" in cards
    # The day comes from the clock the moment comes from: after midnight an evening and a night belong to the day before, and
    # a night page that stays open past the wake-up time keeps its day (`Arrival.day`).
    given = _body(TODAY, "private func arrival(")
    assert "let held = DashboardDates.fixedNow ?? momentClock" in given and "now: DashboardDates.fixedNow ?? momentClock)" in cards
    assert "Arrival.day(page: page.iso, clockDay: clockDay, minuteOfDay: DashboardDates.nowMinute(held)," in given


def test_P2_nothing_flies_without_a_moment_so_none_in_privacy_mode_or_before_the_check_in():
    given = _body(TODAY, "private func arrival(")
    assert "guard let moment, moment == part, !ring.isDemo || ArrivalSample.isOn else { return nil }" in given
    assert "moves: !reduceMotion && !PowerMode.shared.isLow," in given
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
    # When the number shows is `Landing`'s to say (ArrivalTests).
    assert "{ landing.hides(moment, seen: seen, played: played) }" in VIEW
    night = _body(MOMENTS, "struct NightPageCard")
    assert ".arrives(arrival, arriving, number: nil)" in night and ".onTapGesture { arriving.finish(arrival) }" in night


def test_the_view_does_what_the_rules_say():
    play = _body(VIEW, "private struct ArrivesModifier")
    # With every change of the moment, the number (a sync can bring another one) or its place on the screen.
    assert "return Step(moment: now, number: number, ready: arriving.seen != nil && room > 0)" in play
    assert ".task(id: step) { await play(step) }" in play
    # Not in sight before it is known to be: a number below the fold keeps its turn. The digits stand below the first quarter
    # of their line, so none of them is ever seen before something flies.
    assert "fileprivate var seen: Bool?" in VIEW and ".onSight(ofShare: 0.25) { arriving.seen = $0 }" in play
    assert "now?.inSight = arriving.seen == true && moment?.inSight == true" in play
    # Noted when they know where to go, so an app that ends in the middle doesn't play it again.
    assert play.index("flight.aim(at: places,") < play.index("arriving.played = moment.stamp") < play.index("arriving.landing.land()")
    assert "if now.number != nil, places.isEmpty { return arriving.finish(moment) }" in play
    sees = _body(VIEW, "fileprivate func sees(")
    assert sees.index("next.sees(") < sees.index("if orders.end { flight = nil }") < sees.index("if orders.begin,")


def test_nothing_is_drawn_that_nobody_sees():
    # One place draws all of them, on Today, over the step bar and on Trends, and asks the flock's own rule (FlockTests).
    swarm = _body(VIEW, "struct SwarmView")
    assert "lowPower: PowerMode.shared.isLow," in swarm and "reduceMotion: reduceMotion," in swarm
    assert "seen: inSight && pageInFront && scenePhase == .active && !appCovered, done: false)" in swarm
    assert "@State private var inSight = false" in swarm and ".onSight(ofShare: 0.05) { inSight = $0 }" in swarm
    assert swarm.index("if flight.held || motion == .flying {") < swarm.index("TimelineView(")
    assert VIEW.count("TimelineView(") == 1 and "SwarmView(flight: birds)" in CARDS
    # Low Power Mode is watched: a page that is open hears of it.
    flock = _code(APP / "FlockView.swift")
    assert "forName: .NSProcessInfoPowerStateDidChange" in _body(flock, "final class PowerMode")
    for page in (TODAY, CARDS, VIEW):
        assert "isLowPowerModeEnabled" not in page
    # Nor behind another tab, a page or a sheet.
    assert ".environment(\\.pageInFront, nothingInFront)" in TODAY
    assert "TrendsScreen(dash: dash, inFront: tab == .trends && !showingNews)" in TODAY
    assert ".environment(\\.pageInFront, inFront && !showDreams && !showExperiments)" in _code(APP / "TrendsScreen.swift")
    nights = _body(VIEW, "struct NightBirds")
    assert "let seen = inSight && pageInFront && scenePhase == .active && !appCovered && !reduceMotion" in nights
    assert nights.count("return flying = false") == 2, "nowhere to land, or nobody looking"


def test_the_held_pictures_are_for_the_simulator_only():
    sample = _body(VIEW, "enum ArrivalSample")
    assert sample.index("#if DEBUG && targetEnvironment(simulator)") < sample.index('"demo.arrival"') < sample.index("#else")
    shots = (HERE / "tools" / "ios_screenshots.sh").read_text(encoding="utf-8")
    assert '-demo.arrival "$held"' in shots and "activity-birds" in shots and "why-readiness" in shots
    # The Mac's own bash (3.2) ends "$( ... )" at the first ")" of a `case` in it: run 1155 took 80 pictures too many.
    assert "$(case" not in shots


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
