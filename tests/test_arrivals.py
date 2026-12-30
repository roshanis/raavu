"""What flies into the first thing on Today at each time of day (issue 274): the app does with `Arrival` what its rules say.
When each plays, and where every bird, butterfly, stroke of water and firefly is: ArrivalTests and FlockTests (Swift).
"""
import re

from test_folded_cards import APP, CORE, HERE, _body, _code

TODAY = _code(APP / "TodayView.swift")
MOMENTS = _code(APP / "MomentCards.swift")
CARDS = _code(APP / "DashboardCards.swift")
VIEW = _code(APP / "ArrivalView.swift")


def test_each_card_gets_its_own_at_its_own_time_of_day():
    cards = _body(TODAY, "func dayCards(")
    for where, given in [
        ("NightPageCard(", "arrival: arrival(moment, at: .night, known: true, page: page)"),
        ("ScoreHero(", "arrival: arrival(moment, at: .morning, known: page.readiness.score != nil, reading: nightMayCome,"),
        ("StepsNowCard(", "arrival: arrival(moment, at: .day, known: stepsAsOf != nil, page: page)"),
        ("YourDayCard(", "arrival: arrival(moment, at: .evening, known: stepsAsOf != nil, page: page)"),
    ]:
        assert cards.index(where) < cards.index(given), given
    # The count and what flies into it go by one read, the page's own (testACountIsThereOnlyWithItsOwnRead).
    assert "let stepsAsOf = todaysStepsReadAt(page, today: today)" in cards
    assert "StepsNowCard(page: page, stepsReadAt: stepsAsOf," in cards and "YourDayCard(page: page, stepsReadAt: stepsAsOf," in cards
    assert "guard let read = dash.pageData.stepsReadAt," in _body(TODAY, "func todaysStepsReadAt(")
    # And last night may come until the page with it is there, not only until the sync is over.
    assert ("dash.pageData.waits(for: ring.phoneDataVersion, whole: ring.phoneDataIsWhole, syncing: ring.isSyncing, failed: dash.failed)"
            in _body(TODAY, "private var nightMayCome"))
    # The day comes from the clock the moment comes from: after midnight an evening and a night belong to the day before, and
    # a night page that stays open past 05:00 keeps its day (`Arrival.day`).
    given = _body(TODAY, "private func arrival(")
    assert "let held = DashboardDates.fixedNow ?? momentClock" in given and "now: DashboardDates.fixedNow ?? momentClock)" in cards
    assert "Arrival.day(page: page.iso, clockDay: clockDay, minuteOfDay: DashboardDates.nowMinute(held))" in given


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
    assert '.accessibilityLabel("\\(label), \\(value)" + (unit.map { " \\($0)" } ?? ""))' in number
    lead = _body(CARDS, "private func leadColumn(")
    assert ".arrives(landing, arriving, number:" in lead
    # All the words that say how good the score is wait with it.
    words = lead[lead.index("bandLine(s)"):lead.index(".waits(landing, with: arriving)")]
    assert "Text(line)" in words and "[lines.small, isBest ? AmbientLook.bestLine : nil]" in words
    tap = _body(CARDS, "private func tapped(")
    assert "arriving.hides(landing) { arriving.finish(landing) } else { explain(s) }" in tap
    # At accessibility text sizes the first score is a row without birds, so it never waits.
    assert "typeSize.isAccessibilitySize ? nil : arrival" in CARDS
    # When the number shows is `Landing`'s to say (ArrivalTests).
    assert "{ landing.hides(moment, played: played) }" in VIEW
    night = _body(MOMENTS, "struct NightPageCard")
    assert ".arrives(arrival, arriving, number: nil)" in night and ".onTapGesture { arriving.finish(arrival) }" in night


def test_the_view_does_what_the_rules_say():
    play = _body(VIEW, "private struct ArrivesModifier")
    # With every change of the moment, the number (a sync can bring another one) or its place on the screen.
    assert "return Step(moment: now, number: number, wordsOnly: arriving.wordsOnly && moment?.inSight == true," in play
    assert "ready: arriving.numberSeen != nil && room > 0, asks: arriving.asks)" in play
    assert ".task(id: step) { await play(step) }" in play
    # Not in sight before it is known to be: a number below the fold keeps its turn. As soon as a little of the number is in
    # sight they come, so nothing is there first and then goes away. Its words alone take off nothing.
    assert "fileprivate var wordsOnly: Bool { numberSeen == false && wordsSeen }" in VIEW and "static let sliver = 0.05" in VIEW
    assert ".onSight(ofShare: Arriving.sliver) { arriving.numberSeen = $0 }" in play
    assert ".onSight(ofShare: Arriving.sliver) { arriving.wordsSeen = $0 }" in VIEW
    assert "now?.inSight = arriving.numberSeen == true && moment?.inSight == true" in play
    assert "let settles = arriving.landing.settles(now.moment, wordsOnly: now.wordsOnly, now: .now)" in play
    # A page that is still moving settles first: the same step can take the number out of sight, and then there is a new one.
    ended, settled = play.index("ready: false)"), play.index("Task.sleep(for: .seconds(settles))")
    assert ended < settled < play.index("ready: true)") < play.index("flight.aim(at: places,")
    # Noted when they know where to go, so an app that ends in the middle doesn't play it again.
    noted = play.index("arriving.played = moment.noted(played: arriving.played)")
    assert play.index("flight.aim(at: places,") < noted < play.index("arriving.landing.land()")
    # With nowhere to go to, the number is there at once and never waits for a flight that doesn't come.
    assert "if arrival == .starlings ? score == nil : now.number != nil && places.isEmpty { return arriving.finish(moment) }" in play
    sees = _body(VIEW, "fileprivate func sees(")
    assert sees.index("next.sees(") < sees.index("if orders.end { flight = nil }") < sees.index("if orders.begin,")


def test_a_finger_held_on_the_number_lets_them_fly_again():
    # Readiness has a menu already: one more line there, for the score something flies into. The steps and the moon get one.
    menu = _body(CARDS, "private func scoreButton<")
    assert (menu.index(".contextMenu {") < menu.index('Button("About \\(s.title)")')
            < menu.index("if s.id == scores.first?.id { FlyAgainButton(moment: landing, arriving: arriving) }"))
    for card in ("private struct MomentNumber", "struct NightPageCard"):
        body = _body(MOMENTS, card)
        assert (body.index(".arrives(arrival, arriving,") < body.index(".onTapGesture { arriving.finish(arrival) }")
                < body.index(".contextMenu { FlyAgainButton(moment: arrival, arriving: arriving) }")), card
    # Whether the line is there, and what choosing it does, is `Landing`'s to say (ArrivalTests).
    line = _body(VIEW, "struct FlyAgainButton")
    assert "if arriving.offers(moment) { Button(Arrival.again) { arriving.again() } }" in line
    assert "{ landing.offers(moment, played: played) }" in VIEW and "landing.again()" in _body(VIEW, "func again()")
    # VoiceOver has the line among its actions: it reads the three scores as one, and doesn't stop at the moon.
    hero, night = _body(CARDS, "struct ScoreHero"), _body(MOMENTS, "struct NightPageCard")
    spoken = hero[hero.index(".accessibilityActions {"):]
    assert "FlyAgainButton(moment: landing, arriving: arriving)" in spoken[:spoken.index("if let line = dayLine")]
    assert ".accessibilityActions { FlyAgainButton(moment: arrival, arriving: arriving) }" in night
    # Gone from the screen, the view forgets what was asked for and hasn't begun, also where its task is cancelled first.
    assert ".onDisappear { arriving.leaves() }" in _body(VIEW, "private struct ArrivesModifier")
    # With each, the view looks at the moment anew. It is told to the one who draws it, for Low Power Mode.
    assert "asks += 1" in _body(VIEW, "func again()") and "let asks: Int" in _body(VIEW, "private struct ArrivesModifier")
    assert "flight = .arriving(Arrival(moment.part), asked: next.asked)" in _body(VIEW, "fileprivate func sees(")
    # With Reduce Motion on nothing moves, asked for or not.
    assert "movesWhenAsked: !reduceMotion," in _body(TODAY, "private func arrival(")


def test_nothing_is_drawn_that_nobody_sees():
    # One place draws all of them, on Today, over the step bar and on Trends, and asks the flock's own rule (FlockTests).
    swarm = _body(VIEW, "struct SwarmView")
    assert "lowPower: PowerMode.shared.isLow && !flight.asked," in swarm and "reduceMotion: reduceMotion," in swarm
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
    trends = _code(APP / "TrendsScreen.swift")
    assert ".environment(\\.pageInFront, inFront && !showDreams && !showExperiments && !sheetOpen)" in trends
    nights = _body(VIEW, "struct NightBirds")
    assert "let seen = inSight && pageInFront && scenePhase == .active && !appCovered && !reduceMotion" in nights
    assert nights.count("return flying = false") == 2, "nowhere to land, or nobody looking"


def test_words_stay_readable_where_something_flies():
    # What flies fades out right behind them. That takes both in one group, and nothing of the card with them.
    clear = _body(VIEW, "func staysClear(of flight: SwarmFlight?)")
    assert "if flight != nil {" in clear and ".blendMode(.destinationOut)" in clear
    number = _body(MOMENTS, "private struct MomentNumber")
    assert number.count(".staysClear(of: arriving.flight)") == 2
    assert number.rindex(".staysClear(") < number.index(".compositingGroup()")
    # The morning's starlings keep to the ring's own room, where there are no words but the number, which waits for them.
    lead = _body(CARDS, "private func leadColumn(")
    assert "case .starlings: StandingFlock.height" in _body(VIEW, "static func height(of arrival: Arrival)")
    assert "let room = ringed != nil || landing?.reading == true ? StandingFlock.height : nil" in lead
    assert ".frame(maxWidth: .infinity, minHeight: room, maxHeight: room)" in lead
    # The word under the evening's number is one of them.
    assert 'unit: stepsReadAt == nil ? nil : page.steps == 1 ? "step" : "steps", arrival: arrival)' in _body(MOMENTS, "struct YourDayCard")
    # Around the step bar: every line of the card's text.
    card = CARDS[CARDS.index("struct ActivityCard"):CARDS.index("private var stepPace")]
    text = card[card.index("VStack(alignment: .leading, spacing: Space.s)"):card.index(".accessibilityElement(children: .combine)")]
    assert text.count(".staysClear(of: birds)") == 6 and "wellPastLine.staysClear(of: birds)" in text
    assert text.rindex(".staysClear(") < text.index(".compositingGroup()")


def test_the_mornings_starlings_stay_as_a_ring_around_readiness():
    # Issue 290. The flight ends where the standing ring is, bird by bird (testTheStarlingsMakeARingAroundTheNumberAndStay),
    # if the two have the same birds, shape, colour, size and middle.
    lead = _body(CARDS, "private func leadColumn(")
    flock = _code(APP / "FlockView.swift")
    ring = _body(flock, "struct StandingFlock")
    flight = _body(VIEW, "static func arriving(")
    assert "Flock.standing(around: score).birds, colors: [color]" in ring and ".frame(width: Self.height, height: Self.height)" in ring
    assert "Flock(count: Flock.aroundScore," in flight and ".ring, colors: [Metric.readiness]" in flight
    assert "flock.aim(at: .ring(score: score))" in _body(VIEW, "func aim(at places")
    assert "StandingFlock(score: ringed, color: s.color).opacity(arriving.flight == nil ? 1 : 0)" in lead
    assert 'HeroScore(title: "Readiness", score: page.readiness.score, color: Metric.readiness,' in TODAY
    wide, behind = lead.index(".frame(maxWidth: .infinity, minHeight: room"), lead.index(".background {")
    assert wide < behind < lead.index(".arrives(landing, arriving,")
    # It hides with the number while they are on their way, and a sync's other score is flown around, not the old one.
    assert 'number: s.score.map(String.init) ?? "–", around: ringed)' in lead
    # One picture without a clock or a state: only another score or look draws it again.
    assert "Canvas {" in ring and "TimelineView" not in ring and "@State" not in ring
    # VoiceOver has the score's own words, and a tap goes to the score.
    assert ".accessibilityHidden(true)" in ring and ".allowsHitTesting(false)" in ring
    # "Why this score?" has the same ring.
    sheet = _code(APP / "ScorePointsSheet.swift")
    assert "count: Flock.aroundScore)" in sheet and ".frame(height: StandingFlock.height)" in sheet


def test_P2_a_covered_score_has_no_ring():
    # How tight it is tells the score.
    ringed = _body(CARDS, "private func ringed(")
    assert "redactionReasons.contains(.placeholder) ? nil : s.score" in ringed
    assert CARDS.count("StandingFlock(") == 1


def test_a_page_hears_of_every_sheet_that_a_card_opens():
    for page in (TODAY, _code(APP / "TrendsScreen.swift")):
        assert ".onPreferenceChange(SheetOpenKey.self) { sheetOpen = $0 }" in page
    assert "newDream == nil && !sheetOpen" in _body(TODAY, "private var nothingInFront")
    app = _code(APP / "RingDiaryApp.swift")
    # One closed sheet doesn't hide another card's open one.
    assert "value = nextValue() || value" in app and "transformPreference(SheetOpenKey.self) { $0 = $0 || isOpen }" in app
    # Pages of their own, or on the Ring tab or before there is a ring: nothing flies on those.
    elsewhere = {"AllDaysPage.swift", "DoctorReportPage.swift", "DreamDiaryPage.swift", "HealthSection.swift", "TodayView.swift"}
    for path in sorted(APP.glob("*.swift")):
        code = _code(path)
        sheets = re.findall(r"\.sheet\((?:item|isPresented): \$(\w+)", code)
        if path.name in elsewhere or not re.search(r"\.sheet\(", code):
            continue
        told = " ".join(re.findall(r"\.opensSheet\((.*)\)", code))
        for state in sheets:
            assert re.search(rf"\b{state}\b", told), f"{path.name}: {state}"
    # Today's own sheets are in `nothingInFront` by name.
    assert "!asking && shownRevision == nil && newDream == nil" in TODAY


def test_a_score_is_never_there_before_its_starlings():
    phone = _body(TODAY, "func phoneContent(")
    # While the dashboard is read, a moment, the page says so and shows no score from the summary.
    reading = phone.index("} else if ring.phoneSummary != nil, ring.dashboardStore != nil, !dash.busy, !dash.failed {")
    summary = phone.index("} else if let s = ring.phoneSummary {")
    assert reading < summary and "LoadingCards(" in phone[reading:summary] and "summaryCards(" not in phone[reading:summary]
    # Where the summary has to stand in for longer, its score stays: nothing flies into it that morning.
    assert "if shows { summaryDay = day }" in phone[summary:]
    # A dash or yesterday's score takes nothing from today's first one.
    assert "let scored = s.latest.map { $0.date == day && $0.readiness != nil } ?? false" in phone[summary:]
    assert ".onChange(of: scored && !waiting && !privacyMode, initial: true)" in phone[summary:]
    assert "if part == .morning, summaryDay == page.iso { now.moves = false }" in _body(TODAY, "private func arrival(")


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
    # The ring that stays, in the user's words and in the guides.
    assert "The starlings stay: their ring stands around Readiness" in section
    assert "From 63 to 100 the ring gets tighter with every point" in section   # FlockTests
    assert "A ring of starlings stands around the number" in (HERE / "docs" / "IPHONE.md").read_text(encoding="utf-8")
    assert "a ring of starlings stands around Readiness, tight for a high score and loose for a low one" in (HERE / "README.md").read_text(encoding="utf-8")
    assert "that had its flight into the first number on Today, or skipped it" in (HERE / "docs" / "PRIVACY.md").read_text(encoding="utf-8")
    assert (CORE / "Arrival.swift").exists()


def test_the_butterflies_are_drawn_whole_and_often_enough():
    flight = _body(VIEW, "final class SwarmFlight")
    # Their wings are shapes, not streaks along their way, and at 30 pictures a second shapes jump.
    assert "gap: arrival == .butterflies ? SwarmFlight.sixty : SwarmFlight.thirty, asked:" in flight and "thirty = 0.03, sixty = 0.015" in flight
    # A left wing is a right one's mirror image: in one path the two leave holes where they cross.
    assert "let i = w.color * 2 + (side < 0 ? 0 : 1)" in flight
