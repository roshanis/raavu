import XCTest
@testable import RingDiaryCore

/// What flies into the first number on Today at each time of day (issue 274).
final class ArrivalTests: XCTestCase {
    private func moment(_ day: String = "2026-12-29", _ part: TodayMoment.Moment = .day, known: Bool = true,
                        reading: Bool = false, moves: Bool = true, asked: Bool = true, inSight: Bool = true) -> Arrival.Moment {
        Arrival.Moment(day: day, part: part, known: known, reading: reading, moves: moves, movesWhenAsked: asked, inSight: inSight)
    }

    /// A number like the app's own: two upright strokes, 100 points apart.
    private let places = [-50.0, 50.0].flatMap { x in (-27...27).map { SwarmPlace(x: x, y: Double($0)) } }

    func testEachTimeOfDayHasItsOwn() {
        XCTAssertEqual(TodayMoment.Moment.allCases.map(Arrival.init), [.starlings, .butterflies, .water, .fireflies])
    }

    func testOncePerPartOfTheDay() {
        XCTAssertTrue(moment().starts(played: ""))
        XCTAssertFalse(moment().starts(played: moment().stamp), "a second look")
        XCTAssertTrue(moment("2026-12-29", .evening).starts(played: moment().stamp), "the next part of the day")
        XCTAssertTrue(moment("2026-12-30", .morning).starts(played: moment("2026-12-29", .night).stamp), "the next day")
        // Back over a border between two parts, or west over midnight: that part had its own.
        XCTAssertFalse(moment("2026-12-29", .morning).starts(played: moment().stamp))
        XCTAssertFalse(moment("2026-12-28", .evening).starts(played: moment().stamp))
        // A wrongly set clock left a day in June, and an older version something else.
        XCTAssertTrue(moment().starts(played: "2027-06-01 2"))
        XCTAssertTrue(moment().starts(played: "2026-12-29"))
    }

    /// The number stays away from the first picture on, also while something is still in front of the page, and is there
    /// at once whenever nothing would move.
    func testTheNumberWaitsOnlyForSomethingThatPlays() {
        XCTAssertTrue(moment(inSight: false).waits(played: ""))
        XCTAssertFalse(moment(inSight: false).starts(played: ""))
        for shown in [moment(moves: false), moment(known: false), moment("")] {
            XCTAssertFalse(shown.waits(played: ""), "\(shown)")
        }
        XCTAssertFalse(moment().waits(played: moment().stamp))
    }

    /// In the morning the birds fly while last night is read, and stop looking for a number when the sync brought none.
    func testTheStarlingsFlyWhileLastNightIsRead() {
        let reading = moment("2026-12-29", .morning, known: false, reading: true)
        XCTAssertTrue(reading.starts(played: ""))
        XCTAssertTrue(moment("2026-12-29", .morning).goesOn(since: reading))
        XCTAssertFalse(moment("2026-12-29", .morning, known: false).goesOn(since: reading))
        XCTAssertFalse(moment(known: false, reading: true).starts(played: ""), "the afternoon's steps are there or not")
    }

    func testOutOfSightItIsOverAtOnce() {
        XCTAssertTrue(moment().goesOn(since: moment()))
        for over in [moment(inSight: false), moment(moves: false), moment("2026-12-28"), moment("2026-12-29", .evening)] {
            XCTAssertFalse(over.goesOn(since: moment()), "\(over)")
        }
    }

    /// About five seconds, and nobody waits longer for a number.
    func testTheNumberComesWithinFiveSeconds() {
        for arrival in [Arrival.starlings, .butterflies, .water] {
            XCTAssert((4...5.05).contains(arrival.lands), "\(arrival) \(arrival.lands)")
            XCTAssertGreaterThan(arrival.seconds, arrival.lands)
            XCTAssertLessThan(arrival.seconds, arrival.lands + 1.5)
        }
    }

    // MARK: what the view does with it

    /// One number on the page, as `ArrivesModifier` follows it: every change of the moment or the number, and the clock.
    private struct Page {
        var played = ""
        var landing = Landing()
        /// What each flight was sent into.
        var into: [String?] = []
        private(set) var hidden = false

        /// `seen`: whether the number is in sight, nil until it has its place on the page. `words`: whether one of the words is
        /// that wait with it. `settled`: nothing has changed for a moment.
        mutating func shows(_ moment: Arrival.Moment?, _ number: String?, seen: Bool? = true, words: Bool = false,
                            settled: Bool = true) {
            var now = moment
            now?.inSight = seen == true && moment?.inSight == true
            let orders = landing.sees(now, number: number, wordsOnly: seen == false && words && moment?.inSight == true,
                                      ready: seen != nil && settled, played: played)
            if orders.aim, let moment {
                into.append(number)
                played = moment.noted(played: played)
            }
            hidden = landing.hides(moment, played: played)
        }

        mutating func lands(_ moment: Arrival.Moment) {
            landing.land()
            hidden = landing.hides(moment, played: played)
        }
    }

    func testTheNumberShowsOnceTheyHaveLandedAndNeverAgainWaits() {
        var page = Page()
        page.shows(moment(), "1,240")
        XCTAssertTrue(page.hidden && page.landing.flies)
        page.lands(moment())
        XCTAssertTrue(!page.hidden && page.landing.flies, "the last ones melt away beside the number")
        page.landing.end()
        page.shows(moment(), "1,240")
        XCTAssertFalse(page.hidden || page.landing.flies)
        XCTAssertEqual(page.into, ["1,240"])
    }

    /// They would settle in a count that isn't there any more.
    func testASyncThatBringsAnotherNumberShowsItAtOnce() {
        var page = Page()
        page.shows(moment(), "1,240")
        page.shows(moment(), "5,789")
        XCTAssertFalse(page.hidden || page.landing.flies)
        page.shows(moment(), "5,802")
        XCTAssertFalse(page.hidden || page.landing.flies)
        XCTAssertEqual(page.into, ["1,240"], "once per part of the day")

        // In the morning they are in the air before there is a number, and fly into the first one.
        var morning = Page()
        let reading = moment("2026-12-29", .morning, known: false, reading: true)
        morning.shows(reading, "–")
        XCTAssertTrue(morning.hidden && morning.landing.flies)
        morning.shows(moment("2026-12-29", .morning, reading: true), "71")
        XCTAssertTrue(morning.hidden)
        morning.shows(moment("2026-12-29", .morning), "71")
        XCTAssertTrue(morning.hidden && morning.landing.flies, "the end of the sync alone changes nothing")
        morning.shows(moment("2026-12-29", .morning), "89")
        XCTAssertFalse(morning.hidden || morning.landing.flies)
        XCTAssertEqual(morning.into, ["71"])
    }

    /// A sync that ends without a score, Low Power Mode, another tab, a tap, Privacy mode: nothing stays hidden.
    func testEveryWayOutShowsTheNumber() {
        let ways: [Arrival.Moment?] = [nil, moment(moves: false), moment(known: false), moment(inSight: false)]
        for way in ways {
            var page = Page()
            page.shows(moment(), "1,240")
            page.shows(way, "1,240")
            XCTAssertFalse(page.hidden || page.landing.flies, "\(String(describing: way))")
            page.shows(moment(), "1,240")
            XCTAssertFalse(page.hidden || page.landing.flies, "and on the way back")
        }
        var morning = Page()
        morning.shows(moment("2026-12-29", .morning, known: false, reading: true), "–")
        morning.shows(moment("2026-12-29", .morning, known: false), "–")
        XCTAssertFalse(morning.hidden || morning.landing.flies, "no score")
        XCTAssertEqual(morning.played, "", "so the birds have their turn once there is one")
    }

    /// Below the fold, or before the number has its place on the screen, the day's one turn isn't used up. And whatever waits
    /// there comes into sight waiting: a number that somebody has seen never goes away for something that flies into it.
    func testOutOfSightItKeepsItsTurnAndIsNotThereBeforeTheyCome() {
        var page = Page()
        for seen in [nil, false] as [Bool?] {
            page.shows(moment(), "1,240", seen: seen)
            XCTAssertTrue(page.hidden)
            XCTAssertFalse(page.landing.flies)
        }
        page.shows(moment(inSight: false), "1,240", seen: true)
        XCTAssertTrue(page.hidden, "behind App lock's cover, another tab or a sheet")
        XCTAssertEqual(page.played, "")
        page.shows(moment(), "1,240")
        XCTAssertTrue(page.hidden && page.landing.flies)
        XCTAssertEqual(page.into, ["1,240"])
        page.shows(moment(), "1,240", seen: false)
        XCTAssertFalse(page.hidden || page.landing.flies, "scrolled away, it is over")
        page.shows(moment(), "1,240")
        XCTAssertFalse(page.hidden || page.landing.flies, "and the number is there on the way back")

        // Scrolled past, or a sheet opened, while last night is read: the score comes meanwhile, and waits for the birds.
        for away in [(moment("2026-12-29", .morning), false), (moment("2026-12-29", .morning, inSight: false), true)] {
            var morning = Page()
            let reading = moment("2026-12-29", .morning, known: false, reading: true)
            morning.shows(reading, "–")
            morning.shows(away.0, "71", seen: away.1)
            XCTAssertTrue(morning.hidden && !morning.landing.flies)
            XCTAssertEqual(morning.played, "")
            morning.shows(moment("2026-12-29", .morning), "71")
            XCTAssertTrue(morning.hidden && morning.landing.flies)
            XCTAssertEqual(morning.into, ["71"])
        }
    }

    /// Reduce Motion or Low Power Mode is turned off while the page is open: the score that stands there stays.
    func testANumberSomebodyHasSeenStaysWhenThingsMayMoveAgain() {
        var page = Page()
        page.shows(moment(moves: false), "1,240", seen: nil)
        page.shows(moment(moves: false), "1,240")
        XCTAssertFalse(page.hidden)
        for _ in 0..<2 {
            page.shows(moment(), "1,240")
            XCTAssertFalse(page.hidden || page.landing.flies)
            page.shows(moment(), "1,310")
            XCTAssertFalse(page.hidden || page.landing.flies, "nor does the next count wait")
            page.landing.end()
        }
        XCTAssertEqual(page.played, "", "no flight, and nothing noted")
        page.shows(moment("2026-12-29", .evening), "1,310")
        XCTAssertTrue(page.hidden && page.landing.flies, "the next part of the day has its own")

        // Nobody saw it below the fold or behind a sheet, and a dash is no number.
        for unseen in [(moment(moves: false), false), (moment(moves: false, inSight: false), true),
                       (moment(known: false, moves: false), true)] {
            var page = Page()
            page.shows(unseen.0, unseen.0.known ? "1,240" : "–", seen: unseen.1)
            page.shows(moment(), "1,240")
            XCTAssertTrue(page.hidden && page.landing.flies, "\(unseen)")
        }
        // Turned on in the middle of a flight, and off again.
        var morning = Page()
        morning.shows(moment("2026-12-29", .morning, known: false, reading: true), "–")
        morning.shows(moment("2026-12-29", .morning, moves: false), "71")
        morning.shows(moment("2026-12-29", .morning), "71")
        XCTAssertFalse(morning.hidden || morning.landing.flies)
    }

    /// Scrolled down until only words under the number are in sight, where nobody could see a flight: the words come without
    /// one, and the part of the day isn't noted as played.
    func testWordsAloneInSightDontWait() {
        var morning = Page()
        let reading = moment("2026-12-29", .morning, known: false, reading: true), read = moment("2026-12-29", .morning)
        morning.shows(reading, "–")
        XCTAssertTrue(morning.landing.flies)
        morning.shows(reading, "–", seen: false, words: true)
        XCTAssertFalse(morning.landing.flies, "over with the number out of sight")
        morning.shows(read, "84", seen: false, words: true)
        XCTAssertFalse(morning.hidden || morning.landing.flies)
        XCTAssertEqual(morning.played, "")
        morning.shows(read, "84")
        XCTAssertFalse(morning.hidden || morning.landing.flies, "scrolled back, everything stands there")
        XCTAssertEqual(morning.into, [])

        // In front of a sheet, or not long enough to be read: whoever scrolls up to the number passes its words first.
        for passed in [moment("2026-12-29", .morning, inSight: false), read] {
            var page = Page()
            if passed.inSight {
                XCTAssertEqual(page.landing.sees(read, number: "84", wordsOnly: true, ready: false, played: ""), Landing.Orders())
            } else {
                page.shows(passed, "84", seen: false, words: true)
            }
            XCTAssertTrue(page.landing.hides(read, played: ""))
            page.shows(read, "84")
            XCTAssertTrue(page.hidden && page.landing.flies)
        }
        XCTAssert((0.3...0.8).contains(Arrival.wordsWait), "long enough to scroll past them, too short to wonder")

        // In the middle of a flight into a number: over, and all of it is there.
        var page = Page()
        page.shows(read, "84")
        page.shows(read, "84", seen: false, words: true)
        XCTAssertFalse(page.hidden || page.landing.flies)
    }

    /// Reduce Motion or Low Power Mode shows the words at once, so turning it off right after that doesn't hide them again. And
    /// a sync that ends while they wait doesn't make them wait longer.
    func testWordsThatWereThereStayAndNoneWaitsTwice() {
        var page = Page()
        page.shows(moment(moves: false), "84", seen: false, words: true, settled: false)
        XCTAssertFalse(page.hidden)
        page.shows(moment(), "84", seen: false, words: true, settled: false)
        XCTAssertFalse(page.hidden)
        page.shows(moment(), "84")
        XCTAssertFalse(page.hidden || page.landing.flies, "and so does the number above them")

        var landing = Landing()
        let start = Date(timeIntervalSince1970: 1_798_500_000)
        let reading = moment("2026-12-29", .morning, reading: true), read = moment("2026-12-29", .morning)
        func settles(_ moment: Arrival.Moment, words: Bool = true, after seconds: Double) -> Double {
            landing.settles(moment, wordsOnly: words, now: start + seconds)
        }
        XCTAssertEqual(settles(moment(known: false), after: -2), Arrival.wordsWait)
        XCTAssertEqual(settles(reading, after: 0), Arrival.wordsWait, "from when the number is known")
        XCTAssertEqual(settles(read, after: 0.375), Arrival.wordsWait - 0.375, accuracy: 1e-6)
        XCTAssertEqual(settles(read, after: 3), 0)
        XCTAssertEqual(settles(read, after: -60), Arrival.wordsWait, "the phone's clock was set back")
        XCTAssertEqual(settles(read, words: false, after: 4), Arrival.settles)
        XCTAssertEqual(settles(read, after: 5), Arrival.wordsWait, "scrolled away and back")
    }

    /// A sync says that the steps are read a moment before they are on the page, or the page has them first. Either way no count
    /// shows that then goes away for the butterflies or the water.
    func testACountIsThereOnlyWithItsOwnRead() {
        let read = Date(timeIntervalSince1970: 1_798_570_000)
        let before = PageData(version: 1), after = PageData(version: 2, stepsReadAt: read)
        func show(_ page: inout Page, _ steps: Int?, _ data: PageData, _ part: TodayMoment.Moment) -> String {
            let count = TodayMoment.stepsValue(steps: steps, read: data.stepsReadAt != nil)
            page.shows(moment("2026-12-29", part, known: data.stepsReadAt != nil), count)
            return page.hidden ? "" : count
        }
        for part in [TodayMoment.Moment.day, .evening] {
            for (early, steps) in [(nil, 1_240), (1_240, 1_240), (nil, nil), (nil, 0), (0, 0)] as [(Int?, Int?)] {
                var page = Page()
                XCTAssertEqual(show(&page, early, before, part), "–", "whatever the ring has told the app meanwhile")
                XCTAssertEqual(show(&page, steps, after, part), "")
                XCTAssertTrue(page.landing.flies)
                XCTAssertEqual(page.into, [steps == 1_240 ? "1,240" : "0"], "a measured zero is a number, too")
                page.lands(moment("2026-12-29", part))
                page.landing.end()
                XCTAssertEqual(show(&page, 5_072, PageData(version: 3, stepsReadAt: read + 60), part), "5,072")
            }
        }
    }

    /// The sync is over a moment before the page has its score. The starlings stay in the air for it, and leave when the page has
    /// none or can't be read.
    func testTheStarlingsStayUntilThePageWithTheScoreIsThere() {
        func reading(_ page: Int, _ newest: Int, whole: Bool, syncing: Bool = false, failed: Bool = false) -> Bool {
            PageData(version: page).waits(for: newest, whole: whole, syncing: syncing, failed: failed)
        }
        for ending in [84, nil] as [Int?] {
            var page = Page()
            let steps = [reading(1, 1, whole: false, syncing: true), reading(1, 1, whole: false), reading(1, 2, whole: true)]
            for on in steps {
                page.shows(moment("2026-12-29", .morning, known: false, reading: on), "–")
                XCTAssertTrue(page.hidden && page.landing.flies)
            }
            let over = reading(2, 2, whole: true)
            XCTAssertFalse(over)
            page.shows(moment("2026-12-29", .morning, known: ending != nil, reading: over), ending.map(String.init) ?? "–")
            XCTAssertEqual(page.landing.flies, ending != nil)
            XCTAssertEqual(page.into, ending == nil ? [] : ["84"])
        }
        XCTAssertFalse(reading(1, 2, whole: true, failed: true))
        XCTAssertTrue(reading(1, 2, whole: false, syncing: true, failed: true), "the next sync may bring it")
        XCTAssertFalse(PageData(version: 2).isLast(2, whole: false))
    }

    /// What is on the screen and waits always has something on its way, whatever comes in whatever order.
    func testNothingInSightWaitsForNothing() {
        var random = Seeded(state: 274)
        let numbers = ["1,240", "5,789", "–"], days = ["2026-12-28", "2026-12-29"]
        var page = Page(), flights = 0, again = 0, stood = "", still = 0
        var before = (now: moment(), number: "–", seen: false, words: false)
        for i in 0..<20_000 {
            let known = random.next() < 0.7
            var seen = random.next() < 0.7, words = random.next() < 0.6, number = numbers[Int(random.next() * 3) % 3]
            let part = TodayMoment.Moment.allCases[Int(random.next() * 4) % 4]
            var now = Arrival.Moment(day: days[Int(random.next() * 2) % 2], part: part, known: known, reading: random.next() < 0.5,
                                     moves: random.next() < 0.9, movesWhenAsked: random.next() < 0.95, inSight: random.next() < 0.8)
            if random.next() < 0.05 { (page, stood) = (Page(), "") }
            // Somebody asks to see it again, now and then also where the menu wouldn't let them.
            // Most often nothing else changes before they fly.
            if random.next() < 0.1 {
                page.landing.again()
                if random.next() < 0.8 { (now, number, seen, words) = before }
            }
            if random.next() < 0.3, page.landing.flies { page.landing.land() }
            let settled = random.next() < 0.7
            page.shows(now, number, seen: seen, words: words, settled: settled)
            before = (now, number, seen, words)
            if page.landing.flies { flights += 1 }
            if page.landing.flies, page.landing.asked { again += 1 }
            if !page.landing.flies, page.landing.asked {
                XCTAssertTrue(!settled && now.known && seen && now.inSight, "\(i): what couldn't fly is forgotten")
            }
            if page.hidden, settled, seen, now.inSight { XCTAssertTrue(page.landing.flies, "\(i)") }
            if page.hidden, settled, !seen, words, now.inSight { XCTAssertFalse(now.known, "\(i): words without a flight in sight") }
            if page.hidden, now.stamp == stood, !page.landing.asked { XCTFail("\(i): it stood there and went away") }
            stood = now.known && now.inSight && (seen || words) && !page.hidden ? now.stamp : ""
            still += stood.isEmpty || now.moves ? 0 : 1
        }
        XCTAssertGreaterThan(flights, 1_000)
        XCTAssertGreaterThan(again, 300)
        XCTAssertGreaterThan(still, 300)
    }

    // MARK: somebody asks to see it again

    /// "Fly again" in the number's menu: as often as somebody likes, and by itself still once.
    func testTheyFlyAgainWhenSomebodyAsks() {
        for part in TodayMoment.Moment.allCases {
            let now = moment("2026-12-29", part), number = part == .night ? nil : "84"
            var page = Page()
            XCTAssertFalse(page.landing.offers(now, played: ""), "the first one is still to come")
            for flight in 1...3 {
                page.shows(now, number)
                XCTAssertTrue(page.hidden && page.landing.flies)
                XCTAssertFalse(page.landing.offers(now, played: page.played), "in the air")
                page.lands(now)
                XCTAssertFalse(page.hidden)
                page.landing.end()
                page.shows(now, number)
                XCTAssertFalse(page.hidden || page.landing.flies || page.landing.asked, "nothing more by itself")
                XCTAssertEqual(page.into.count, flight)
                XCTAssertTrue(page.landing.offers(now, played: page.played))
                page.landing.again()
                // Its menu closes first, and the number stands there meanwhile.
                XCTAssertEqual(page.landing.settles(now, wordsOnly: false, now: .now), Arrival.menuCloses)
                page.shows(now, number, settled: false)
                XCTAssertFalse(page.hidden || page.landing.flies)
            }
            XCTAssertEqual(page.played, now.stamp)
        }
        XCTAssert((0.3...0.8).contains(Arrival.menuCloses), "long enough for the menu, too short to wonder")
    }

    /// In Low Power Mode, and on a morning whose score the summary had shown, nothing flies by itself, but whoever asks sees it.
    /// With Reduce Motion on, nothing moves at all.
    func testAskedForTheyFlyInLowPowerModeToo() {
        let saving = moment(moves: false)
        var page = Page()
        page.shows(saving, "1,240")
        XCTAssertFalse(page.hidden || page.landing.flies)
        XCTAssertTrue(page.landing.offers(saving, played: page.played))
        page.landing.again()
        page.shows(saving, "1,240")
        XCTAssertTrue(page.hidden && page.landing.flies && page.landing.asked)
        page.shows(moment(), "1,240")
        page.shows(saving, "1,240")
        XCTAssertTrue(page.hidden && page.landing.flies, "turned off and on again on the way")
        XCTAssertEqual(page.into, ["1,240"])
        XCTAssertEqual(page.played, saving.stamp, "and that was this afternoon's")

        // One that began by itself is over when Low Power Mode comes on, also after another one was asked for.
        page.lands(saving)
        page.landing.end()
        page.shows(moment("2026-12-29", .evening), "1,310")
        XCTAssertTrue(page.landing.flies && !page.landing.asked)
        page.landing.again()
        page.shows(moment("2026-12-29", .evening, moves: false), "1,310")
        XCTAssertFalse(page.hidden || page.landing.flies || page.landing.asked)

        let reduced = moment(moves: false, asked: false)
        XCTAssertFalse(page.landing.offers(reduced, played: page.played))
        page.landing.again()
        page.shows(reduced, "1,240")
        XCTAssertFalse(page.hidden || page.landing.flies)
        // Turned on while one that was asked for is in the air.
        var other = Page()
        other.shows(saving, "1,240")
        other.landing.again()
        other.shows(saving, "1,240")
        XCTAssertTrue(other.landing.flies)
        other.shows(reduced, "1,240")
        XCTAssertFalse(other.hidden || other.landing.flies)
    }

    /// The menu has no such line where there is nothing to fly into, or nobody to see it.
    func testThereIsNothingToAskForWithoutANumberInSight() {
        let page = Page()
        for none in [nil, moment(known: false), moment(moves: false, asked: false), moment(inSight: false),
                     moment("2026-12-29", .morning, known: false, reading: true)] as [Arrival.Moment?] {
            XCTAssertFalse(page.landing.offers(none, played: moment("2026-12-29", .night).stamp), "\(String(describing: none))")
        }
    }

    /// Out of the app, to another tab or into Privacy mode while the menu closes, also for less time than the page takes to
    /// settle: nothing takes off when nobody expects it.
    func testWhatCantFlyNowDoesNotTakeOffLater() {
        for away in [nil, moment(inSight: false), moment(known: false), moment(moves: false, asked: false)] as [Arrival.Moment?] {
            for settled in [true, false] {
                var page = Page()
                page.shows(moment(moves: false), "1,240")
                page.landing.again()
                page.shows(moment(moves: false), "1,240", settled: false)
                XCTAssertTrue(page.landing.asked)
                page.shows(away, "1,240", settled: settled)
                XCTAssertFalse(page.hidden || page.landing.asked, "\(String(describing: away))")
                page.shows(moment(), "1,240")
                XCTAssertFalse(page.hidden || page.landing.flies, "\(String(describing: away))")
            }
        }
        // The view was gone before it could look again.
        var page = Page()
        page.shows(moment(moves: false), "1,240")
        page.landing.again()
        page.landing.leaves()
        page.shows(moment(moves: false), "1,240")
        XCTAssertFalse(page.hidden || page.landing.flies)
        // One in the air is over by its own rules.
        page.landing.again()
        page.shows(moment(moves: false), "1,240")
        page.landing.leaves()
        XCTAssertTrue(page.landing.flies && page.landing.asked)
    }

    /// Who asks means the number that stands there. When a sync brings another one while the menu closes, or the next part of the
    /// day comes, that one doesn't go away for it.
    func testAskedForWithOneNumberTheyDoNotFlyIntoAnother() {
        for settled in [true, false] {
            var page = Page()
            page.shows(moment(moves: false), "1,240")
            page.landing.again()
            page.shows(moment(moves: false), "1,240", settled: false)
            page.shows(moment(moves: false), "1,310", settled: settled)
            XCTAssertFalse(page.hidden || page.landing.flies || page.landing.asked)
            page.shows(moment(moves: false), "1,310")
            XCTAssertFalse(page.hidden || page.landing.flies)
            XCTAssertEqual(page.into, [])
            XCTAssertTrue(page.landing.offers(moment(moves: false), played: page.played), "it can be asked for anew")

            page.landing.again()
            page.shows(moment("2026-12-29", .evening, moves: false), "1,310", settled: settled)
            XCTAssertFalse(page.hidden || page.landing.flies || page.landing.asked)
        }
    }

    /// The ways out are the same as the first time: a tap, another number, out of sight.
    func testOneThatWasAskedForEndsLikeTheFirst() {
        for (out, number) in [(moment(), "5,789"), (moment(inSight: false), "1,240"), (moment("2026-12-30"), "1,240")] {
            var page = Page()
            page.played = moment("2026-12-30", .night).stamp
            page.shows(moment(), "1,240")
            page.landing.again()
            page.shows(moment(), "1,240")
            XCTAssertTrue(page.landing.flies)
            page.shows(out, number)
            XCTAssertFalse(page.hidden || page.landing.flies || page.landing.asked, "\(out)")
        }
        var page = Page()
        page.shows(moment(moves: false), "1,240")
        page.landing.again()
        page.shows(moment(moves: false), "1,240")
        page.landing.end()   // a tap
        page.shows(moment(moves: false), "1,240")
        XCTAssertFalse(page.hidden || page.landing.flies)
    }

    /// After a flight west the afternoon comes a second time. Seen again there, it doesn't give the evening a second turn.
    func testAskingTakesNothingFromALaterPartAndGivesItNothing() {
        let evening = moment("2026-12-29", .evening).stamp
        XCTAssertEqual(moment().noted(played: evening), evening)
        XCTAssertEqual(moment("2026-12-28", .night).noted(played: evening), evening)
        XCTAssertEqual(moment().noted(played: moment("2026-12-29", .morning).stamp), moment().stamp)
        XCTAssertEqual(moment().noted(played: ""), moment().stamp)
        // Asked for in Low Power Mode, this afternoon's has been seen. The evening's still comes by itself.
        let asked = moment(moves: false).noted(played: "")
        XCTAssertFalse(moment().starts(played: asked))
        XCTAssertTrue(moment("2026-12-29", .evening).starts(played: asked))
    }

    /// The same card goes on to the next day or the next part: the old flight ends and the new one starts in one go.
    func testANewDayOnTheSameCardHasItsOwn() {
        for next in [moment("2026-12-30"), moment("2026-12-29", .evening)] {
            var page = Page()
            page.shows(moment(), "1,240")
            let orders = page.landing.sees(next, number: "87", ready: true, played: page.played)
            XCTAssertEqual(orders, Landing.Orders(end: true, begin: true, aim: true))
            XCTAssertTrue(page.landing.hides(next, played: next.stamp))
        }
    }

    /// Which of these looks at Today, each a day and a minute of it, something flies at.
    private func flights(at looks: [(day: String, minute: Int)], wake: Int, need: Int) -> [Int] {
        var page = Page(), flew: [Int] = []
        for (i, look) in looks.enumerated() {
            guard let part = TodayMoment.moment(minuteOfDay: look.minute, wakeMinute: wake, needMinutes: need),
                  let day = Arrival.day(page: look.day, clockDay: look.day, minuteOfDay: look.minute) else {
                XCTFail("\(look)")
                continue
            }
            let before = page.into.count
            page.landing.end()
            page.shows(Arrival.Moment(day: day, part: part, known: true, moves: true, movesWhenAsked: true, inSight: true), "1,240")
            if page.into.count > before { flew.append(i) }
        }
        return flew
    }

    /// Wake-up time 10:00 and nine hours of sleep: at 01:00 the page still says "This evening".
    func testAnEveningAfterMidnightBelongsToTheDayBefore() {
        XCTAssertEqual(TodayMoment.moment(minuteOfDay: 60, wakeMinute: 600, needMinutes: 540), .evening)
        let looks = [("2026-12-28", 19 * 60), ("2026-12-29", 60), ("2026-12-29", 120), ("2026-12-29", 610),
                     ("2026-12-29", 700), ("2026-12-29", 19 * 60)]
        XCTAssertEqual(flights(at: looks, wake: 600, need: 540), [0, 2, 3, 4, 5], "all but the second look at the same evening")
        // A night page left open keeps the clock it was opened with, and so its day.
        XCTAssertEqual(Arrival.day(page: "2026-12-29", clockDay: "2026-12-29", minuteOfDay: 299), "2026-12-28")
        XCTAssertNil(Arrival.day(page: "2026-12-29", clockDay: "2026-12-28", minuteOfDay: 1_439),
                     "the page has turned, and its clock has not been read yet")
    }

    /// Up at 05:10 with the wake-up time at 07:30: the starlings come with the first "Good morning", though yesterday had its
    /// own, and not again after 07:30.
    func testAMorningBeforeTheWakeUpTimeHasItsOwnStarlings() {
        let looks = [("2026-12-28", 8 * 60), ("2026-12-28", 23 * 60 + 40), ("2026-12-29", 4 * 60 + 50), ("2026-12-29", 5 * 60 + 10),
                     ("2026-12-29", 6 * 60), ("2026-12-29", 7 * 60 + 45), ("2026-12-29", 12 * 60)]
        XCTAssertEqual(looks.map { TodayMoment.moment(minuteOfDay: $0.1, wakeMinute: 450, needMinutes: 480) },
                       [.morning, .evening, .night, .morning, .morning, .morning, .day])
        XCTAssertEqual(flights(at: looks, wake: 450, need: 480), [0, 1, 2, 3, 6])
        XCTAssertEqual(Arrival.day(page: "2026-12-29", clockDay: "2026-12-29", minuteOfDay: 300), "2026-12-29")
    }

    /// The number shows by the clock, so whatever lands has to be there after a picture that came late, too.
    func testTheyMakeUpForAPictureThatCameLate() {
        XCTAssertEqual(Arrival.pieces(of: 0.02), [0.02])
        XCTAssertEqual(Arrival.pieces(of: 1.5), [Double](repeating: 0.25, count: 6))
        XCTAssertEqual(Arrival.pieces(of: 0.6).reduce(0, +), 0.6, accuracy: 1e-9)
        for gap in [0, -3, Double.nan, .infinity, -.infinity] { XCTAssertTrue(Arrival.pieces(of: gap).isEmpty, "\(gap)") }
        XCTAssertEqual(Arrival.pieces(of: .greatestFiniteMagnitude), Arrival.pieces(of: 86_400), "no phone was away that long")
        // However late it is, the clock is right, and only the last seconds are flown.
        for gap in [6.1, 12, 86_400] {
            let pieces = Arrival.pieces(of: gap)
            XCTAssertEqual(pieces.reduce(0, +), gap, accuracy: 1e-6)
            XCTAssertEqual(pieces.count, 25)
        }
        var water = Water(places: places, width: 350), swarm = Butterflies(places: places, width: 350)
        for gap in [2.0, 1.5, 1.5] + [Double](repeating: 1.0 / 30, count: 3) {
            Arrival.pieces(of: gap).forEach { water.flow($0); swarm.fly($0) }
        }
        XCTAssertTrue(water.strokes.allSatisfy { $0.strength == 0 }, "gone when the number shows")
        XCTAssertGreaterThan(swarm.all.filter { distance($0.x, $0.y) < 2 }.count, 1_180)
    }

    /// Longer steps make up for a late picture, and end where the short ones do.
    func testMakingUpForALatePictureTakesAThirdOfTheWork() {
        func steps(_ seconds: Double) -> [Double] {
            var all: [Double] = []
            Swarm.steps(seconds) { all.append($0) }
            return all
        }
        XCTAssertEqual(steps(1.0 / 30).count, 2)
        XCTAssertEqual(steps(0.2).count, 12)
        XCTAssertEqual(steps(0.25).count, 5)
        XCTAssertEqual(steps(0.25).reduce(0, +), 0.25, accuracy: 1e-9)
        // A sheet over the step bar for four seconds, in the middle of the flight.
        var late = Flock(count: 300, shape: .bar(long: 3.6, thick: 0.1), wide: 2), steady = late
        for gap in [1.0, 4, 1] {
            Arrival.pieces(of: gap).forEach { late.fly($0, gathering: true) }
            for _ in 0..<Int(gap * 30) { steady.fly(1.0 / 30, gathering: true) }
        }
        let apart = zip(late.birds, steady.birds).map { hypot($0.x - $1.x, $0.y - $1.y) }.max() ?? .infinity
        XCTAssertLessThan(apart, 0.01)
    }

    /// The moon has gone out by the clock, also when one picture was very late: nothing is left to vanish at once.
    func testALatePictureAtNightSkipsNothing() {
        for gap in [12.0, 20, 30] {
            var late = Fireflies(width: 350, height: 264, moon: 70), steady = late
            Arrival.pieces(of: gap).forEach { late.fly($0) }
            for _ in 0..<Int(gap * 30) { steady.fly(1.0 / 30) }
            let apart = zip(late.all, steady.all).map { hypot($0.x - $1.x, $0.y - $1.y) }.max() ?? .infinity
            XCTAssertLessThan(apart, 1, "after \(gap) seconds")
            XCTAssertTrue(zip(late.all, steady.all).allSatisfy { abs($0.light - $1.light) < 0.02 }, "after \(gap) seconds")
            Arrival.pieces(of: Fireflies.seconds - gap).forEach { late.fly($0) }
            XCTAssertLessThan(late.all.filter { $0.light >= 0.03 }.count, 5)
        }
    }

    /// Places that are no numbers, and a clock far past the end of any flight.
    func testNothingTurnsIntoSomethingThatIsNoNumber() {
        let odd = places + [SwarmPlace(x: 1, y: .infinity), SwarmPlace(x: .nan, y: 0)]
        var swarm = Butterflies(places: odd, width: 350), water = Water(places: odd, width: 350)
        var flock = Flock(count: 200, shape: .places(odd), wide: 2)
        for _ in 0..<800 {
            swarm.fly(0.25)
            water.flow(0.25)
            flock.fly(0.25, gathering: true)
        }
        XCTAssertTrue(swarm.all.allSatisfy { distance($0.x, $0.y) < 2 && $0.tilt.isFinite })
        XCTAssertTrue(water.strokes.allSatisfy { $0.x.isFinite && $0.y.isFinite })
        XCTAssertTrue(flock.birds.allSatisfy { distance($0.x, $0.y) < 2 })
        XCTAssertTrue(Butterflies(places: [SwarmPlace(x: .nan, y: 0)], width: 350).all.isEmpty)
        XCTAssertEqual(Swarm.after(1e6, soft: 0.35), 1e6)
        XCTAssertEqual(Swarm.after(10.4, soft: 0.35), 10.4, accuracy: 1e-9, "without a jump where it changes over")
        XCTAssertEqual(Swarm.after(10.6, soft: 0.35), 10.6, accuracy: 1e-9)
    }

    // MARK: the swarms

    private func distance(_ x: Double, _ y: Double) -> Double { places.map { hypot($0.x - x, $0.y - y) }.min() ?? .infinity }

    func testThePlacesAreWhatIsDrawn() {
        // Three pixels wide, two high: the left column and the lower right corner.
        let drawn = SwarmPlace.drawn(in: [255, 0, 40, 200, 0, 128], width: 3)
        XCTAssertEqual(drawn, [SwarmPlace(x: -1, y: -0.5), SwarmPlace(x: -1, y: 0.5), SwarmPlace(x: 1, y: 0.5)])
        XCTAssertTrue(SwarmPlace.drawn(in: [], width: 3).isEmpty)
        XCTAssertTrue(SwarmPlace.drawn(in: [255], width: 0).isEmpty)
        // Every place gets some of a swarm, the last one too.
        XCTAssertEqual(Set((0..<400).map { SwarmPlace.one(of: places, for: $0).y }).count, 55)
    }

    /// The morning's ring: the page takes the flight away and puts the standing one in its place, and nobody may see that.
    /// `unit`: half the picture's height, in points.
    func testTheStarlingsMakeARingAroundTheNumberAndStay() {
        let unit = 110.0, flight = Flock.Flight.ring
        XCTAssertEqual(Arrival.starlings.lands, flight.lands)
        XCTAssertEqual(Arrival.starlings.seconds, flight.seconds)
        // Right away, and after a while in the air, as long as last night was being read.
        for (score, waited) in [(82, 0.0), (100, 11.3), (40, 47)] {
            var flock = Flock(count: Flock.aroundScore, shape: .places([]), wide: 1.5), elapsed = 0.0
            for _ in 0..<Int(waited * 30) { flock.fly(1.0 / 30, gathering: false) }
            flock.aim(at: .ring(score: score))
            var inTheNumber = 0
            while elapsed < flight.seconds {
                flock.fly(1.0 / 30, gathering: flight.gathers(at: elapsed))
                elapsed += 1.0 / 30
                if elapsed >= flight.lands { inTheNumber = max(inTheNumber, flock.birds.filter { hypot($0.x, $0.y) < 0.4 }.count) }
            }
            XCTAssertLessThan(inTheNumber, 24, "the number shows once there is room for it")
            let stands = Flock.standing(around: score)
            XCTAssertEqual(stands.birds.count, flock.birds.count)
            let off = zip(flock.birds, stands.birds).map { hypot($0.x - $1.x, $0.y - $1.y) * unit }
            XCTAssertLessThan(off.max() ?? .infinity, 1, "points")
            XCTAssertLessThan(off.reduce(0, +) / Double(off.count), 0.1, "points")
            XCTAssertEqual(flock.birds.map(\.look), stands.birds.map(\.look))
            XCTAssertEqual(flock.birds.map(\.tint), stands.birds.map(\.tint))
            XCTAssertTrue(stands.birds.allSatisfy { $0.vx == 0 && $0.vy == 0 })
        }
        XCTAssertEqual(Flock.standing(around: 82).birds, Flock.standing(around: 82).birds)
        XCTAssertEqual(flight.strength(at: flight.lands, flown: flight.lands), 1)
        XCTAssertEqual(flight.strength(at: flight.seconds + 60, flown: flight.seconds + 60), 1, "they don't fade away")
        XCTAssertEqual(Flock.Flight.steps.strength(at: Flock.Flight.steps.seconds, flown: 20), 0, "over the step bar they do")
    }

    func testTheButterfliesSettleBeforeTheNumberShows() {
        var swarm = Butterflies(places: places, width: 350)
        XCTAssertEqual(swarm.all.count, 1_200)
        let wings = swarm.all.compactMap(\.wings)
        XCTAssertEqual(wings.count, 64)
        XCTAssertFalse(wings.indices.contains { i in wings.dropFirst(i + 1).contains(wings[i]) }, "no two alike")
        XCTAssertEqual(Set(wings.map(\.color)).count, Butterflies.colors)
        XCTAssertTrue(swarm.all.allSatisfy { $0.x > 180 }, "none is there from nowhere: they all come in from the right")
        for _ in 0..<Int(Butterflies.lands * 60) { swarm.fly(1.0 / 60) }
        XCTAssertGreaterThan(swarm.all.filter { distance($0.x, $0.y) < 2 }.count, 1_180, "settled")
        XCTAssertEqual(swarm.strength, 1)
        let before = swarm.all
        swarm.fly(1.0 / 60)
        XCTAssertTrue(zip(before, swarm.all).allSatisfy { hypot($0.x - $1.x, $0.y - $1.y) < 0.15 }, "and still")
        for _ in 0..<75 { swarm.fly(1.0 / 60) }
        XCTAssertEqual(swarm.strength, 0)
    }

    /// "Afternoon is still not smooth": they hovered, each its own way, and jumped into the number.
    func testTheButterfliesFlyAsOneAndNeverJump() {
        var swarm = Butterflies(places: places, width: 350)
        var before = swarm.all, alike: [Double] = [], middle = 0.0, narrowest = Double.infinity, turning = Set<Int>()
        for picture in 1...Int(Butterflies.lands * 60) {
            swarm.fly(1.0 / 60)
            let ways = zip(before, swarm.all).map { SwarmPlace(x: $1.x - $0.x, y: $1.y - $0.y) }
            let time = Double(picture) / 60
            for (i, way) in ways.enumerated() {
                XCTAssertLessThan(hypot(way.x, way.y), 6, "\(i) at \(time)")
                XCTAssertLessThan(abs(swarm.all[i].tilt - before[i].tilt), 0.12, "\(i) at \(time)")
                XCTAssertLessThan(abs(swarm.all[i].open - before[i].open), 0.07, "\(i) at \(time)")
                // The words above the number end 49 points over its middle, and the ones below it begin 57 points under it.
                XCTAssert((-52...57).contains(swarm.all[i].y), "\(i) at \(time): \(swarm.all[i].y), behind the words")
            }
            let x = swarm.all.reduce(0) { $0 + $1.x } / Double(swarm.all.count)
            let apart = swarm.all.reduce(0) { $0 + ($1.x - x) * ($1.x - x) } / Double(swarm.all.count)
            narrowest = min(narrowest, apart.squareRoot())
            if time > 0.5, time < Butterflies.flies {
                middle += x < 100 ? 1.0 / 60 : 0
                turning.formUnion(swarm.all.indices.filter { swarm.all[$0].tint == 1 })
                if picture % 30 == 0 {
                    alike.append(sameWay(swarm.all, ways))
                    XCTAssertLessThan(swarm.all.filter { $0.tint == 1 }.count, 480, "a wave, and never all at once")
                }
            }
            before = swarm.all
        }
        // The first ones, each its own way, came to 0.35; the starlings come to 0.5.
        XCTAssertGreaterThan(alike.reduce(0, +) / Double(alike.count), 0.8, "neighbours fly the same way")
        XCTAssertGreaterThan(alike.min() ?? 0, 0.5)
        XCTAssertGreaterThan(middle, 0.4, "a turn over the number before they settle")
        // Told to settle by where they were and not by where they would be, they crossed in one knot, 16 points wide.
        XCTAssertGreaterThan(narrowest, 18, "nobody has to cross the others")
        XCTAssertGreaterThan(turning.count, 1_100, "a darker wave runs through all of them")
        XCTAssertFalse(swarm.all.contains { $0.tint == 1 }, "and is over when they have settled")
    }

    /// How alike the ways of neighbours are: 1 for the same way, 0 for each its own.
    private func sameWay(_ all: [Butterflies.Butterfly], _ ways: [SwarmPlace]) -> Double {
        var sum = 0.0, count = 0.0
        for i in stride(from: 0, to: all.count, by: 4) {
            let near = all.indices.filter { $0 != i }.map { ($0, hypot(all[$0].x - all[i].x, all[$0].y - all[i].y)) }
            for (j, _) in near.sorted(by: { $0.1 < $1.1 }).prefix(5) {
                let both = hypot(ways[i].x, ways[i].y) * hypot(ways[j].x, ways[j].y)
                guard both > 0 else { continue }
                sum += (ways[i].x * ways[j].x + ways[i].y * ways[j].y) / both
                count += 1
            }
        }
        return sum / max(1, count)
    }

    /// "Number is only seen after water is gone."
    func testTheWaterIsGoneWhenTheNumberShows() {
        var water = Water(places: places, width: 350)
        var most = 0
        for _ in 0..<Int(Water.lands * 30) - 1 {
            water.flow(1.0 / 30)
            most = max(most, water.strokes.filter { $0.strength > 0.5 }.count)
            for s in water.strokes where s.strength > 0 {
                XCTAssertEqual(hypot(s.dx, s.dy), 1, accuracy: 1e-9)
                XCTAssertLessThan(abs(s.y), 85)
            }
        }
        XCTAssertEqual(most, 2_600)
        let last = water.strokes.filter { $0.strength > 0 }
        XCTAssertTrue(last.allSatisfy { distance($0.x, $0.y) < 3 }, "what is left stands in the number")
        water.flow(0.1)
        XCTAssertTrue(water.strokes.allSatisfy { $0.strength == 0 })
    }

    /// It isn't there from nowhere, on any phone, and a turn of the bed never brings a part of it across the page early.
    func testItRunsInFromTheLeft() {
        for width in [320.0, 350, 440] {
            var water = Water(places: places, width: width), front = -Double.infinity
            water.flow(0.01)
            XCTAssertTrue(water.strokes.allSatisfy { $0.x < -width / 2 }, "\(width)")
            for _ in 0..<45 {
                water.flow(1.0 / 30)
                let now = water.strokes.map(\.x).max() ?? 0
                XCTAssertGreaterThan(now, front)
                XCTAssertLessThan(now - max(front, -width / 2), 14, "one stream, not a second one")
                front = now
            }
            XCTAssertGreaterThan(front, 0)
            XCTAssertTrue(water.strokes.contains { $0.x < -width / 2 }, "and more of it to come")
            XCTAssertTrue(Butterflies(places: places, width: width).all.allSatisfy { $0.x > width / 2 }, "from the right")
        }
    }

    /// Light on the water runs along the stream, and is gone in the number.
    func testLightRunsAlongTheWater() {
        var water = Water(places: places, width: 350), lit = Set<Int>()
        for _ in 0..<60 {
            water.flow(1.0 / 30)
            let now = water.strokes.indices.filter { water.strokes[$0].tint == 2 }
            XCTAssertLessThan(now.count, 1_100)
            lit.formUnion(now)
        }
        XCTAssertGreaterThan(lit.count, 2_000)
        for _ in 0..<85 { water.flow(1.0 / 30) }
        XCTAssertFalse(water.strokes.contains { $0.tint == 2 })
    }

    func testTheFirefliesMakeAMoonAndGoOut() {
        var swarm = Fireflies(width: 360, height: 260, moon: 70)
        XCTAssertTrue(swarm.all.allSatisfy { $0.light == 0 }, "dark first")
        func fly(to second: Double, from: Double) { for _ in 0..<Int((second - from) * 20) { swarm.fly(0.05) } }
        fly(to: 11, from: 0)
        XCTAssertGreaterThan(swarm.all.filter { $0.light > 0.2 }.count, 1_700)
        for f in swarm.all {
            XCTAssertLessThan(hypot(f.x, f.y), 78, "in the moon")
            XCTAssertGreaterThan(hypot(f.x - 0.42 * 70, f.y + 0.2 * 70), 56, "and it is a thin one")
        }
        for second in 11..<18 {
            fly(to: Double(second + 1), from: Double(second))
            XCTAssertTrue(swarm.all.allSatisfy { (0...1).contains($0.light) }, "\(second)")
        }
        fly(to: 25, from: 18)
        let left = swarm.all.filter { $0.light > 0 }.count
        XCTAssert((250...1_550).contains(left), "one by one: \(left)")
        fly(to: Fireflies.seconds + 0.5, from: 25)
        XCTAssertTrue(swarm.all.allSatisfy { $0.light == 0 })
    }

    /// They come up from below as one, and light runs through them: those next to each other light up nearly together.
    func testTheFirefliesRiseAsOneAndLightInWaves() {
        var swarm = Fireflies(width: 360, height: 264, moon: 70)
        XCTAssertTrue(swarm.all.allSatisfy { $0.y > 70 }, "low down, and still dark")
        var before = swarm.all, low = [0.0, 0.0], high = low
        for picture in 1...150 {
            swarm.fly(1.0 / 30)
            for (i, f) in swarm.all.enumerated() {
                XCTAssertLessThan(hypot(f.x - before[i].x, f.y - before[i].y), 6.5, "\(i) at \(picture)")
                XCTAssertLessThan(abs(f.x), 180)
                // The words "Good night" begin 102 points under the middle of the picture, and it ends 30 points farther down.
                if f.light >= 0.03 { XCTAssertLessThan(f.y, 106, "\(i) at \(picture): out of an edge and not out of the dark") }
                if (84..<102).contains(f.y) { low[0] += 1; low[1] += f.light >= 0.03 ? 1 : 0 }
                if (20..<38).contains(f.y) { high[0] += 1; high[1] += f.light >= 0.03 ? 1 : 0 }
            }
            before = swarm.all
        }
        XCTAssertLessThan(low[1] / low[0], 0.35, "only a few light up so low")
        XCTAssertGreaterThan(high[1] / high[0], 0.95)
        var near = 0.0, any = 0.0, count = 0.0
        for i in stride(from: 0, to: swarm.all.count, by: 6) {
            let f = swarm.all[i]
            let next = swarm.all.indices.filter { $0 != i }.min { hypot(swarm.all[$0].x - f.x, swarm.all[$0].y - f.y)
                < hypot(swarm.all[$1].x - f.x, swarm.all[$1].y - f.y) } ?? i
            near += abs(swarm.all[next].light - f.light)
            any += abs(swarm.all[(i + 907) % swarm.all.count].light - f.light)
            count += 1
        }
        XCTAssertLessThan(near, any * 0.6)
        XCTAssertGreaterThan(any / count, 0.1, "bright and dim at the same time")
        XCTAssertLessThan(swarm.all.reduce(0) { $0 + $1.y } / Double(swarm.all.count), 60, "up in the sky")
    }

    /// The same on every phone, and nothing odd after the app was away, or for an empty number.
    func testTheyAreTheSameEveryTimeAndTakeAnyGap() {
        var one = Butterflies(places: places, width: 350), two = one
        one.fly(0.2)
        two.fly(0.2)
        XCTAssertEqual(one.all.map(\.x), two.all.map(\.x))
        var water = Water(places: places, width: 350), lights = Fireflies(width: 360, height: 260, moon: 70)
        for gap in [0, -1, Double.nan, .infinity, 1e9, 60] as [Double] {
            one.fly(gap)
            water.flow(gap)
            lights.fly(gap)
        }
        XCTAssertTrue(one.all.allSatisfy { $0.x.isFinite && $0.y.isFinite && abs($0.x) < 700 })
        XCTAssertTrue(water.strokes.allSatisfy { $0.x.isFinite && $0.y.isFinite })
        XCTAssertTrue(lights.all.allSatisfy { $0.x.isFinite && $0.y.isFinite && (0...1).contains($0.light) })
        for side in [0, -5, Double.nan, .infinity, -.infinity] {
            var one = Butterflies(places: places, width: side), water = Water(places: places, width: side)
            var lights = Fireflies(width: side, height: side, moon: side)
            for _ in 0..<30 {
                one.fly(0.1)
                water.flow(0.1)
                lights.fly(0.1)
            }
            XCTAssertTrue(one.all.allSatisfy { $0.x.isFinite && $0.y.isFinite && $0.tilt.isFinite }, "\(side)")
            XCTAssertTrue(water.strokes.allSatisfy { $0.x.isFinite && $0.y.isFinite && $0.dx.isFinite }, "\(side)")
            XCTAssertTrue(lights.all.allSatisfy { $0.x.isFinite && $0.y.isFinite && $0.light.isFinite }, "\(side)")
        }
        XCTAssertTrue(Butterflies(places: [], width: 350).all.isEmpty)
        XCTAssertTrue(Water(places: [], width: 350).strokes.isEmpty)
    }
}
