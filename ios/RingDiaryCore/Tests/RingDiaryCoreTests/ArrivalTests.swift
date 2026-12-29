import XCTest
@testable import RingDiaryCore

/// What flies into the first number on Today at each time of day (issue 274).
final class ArrivalTests: XCTestCase {
    private func moment(_ day: String = "2026-12-29", _ part: TodayMoment.Moment = .day, known: Bool = true,
                        reading: Bool = false, moves: Bool = true, inSight: Bool = true) -> Arrival.Moment {
        Arrival.Moment(day: day, part: part, known: known, reading: reading, moves: moves, inSight: inSight)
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

    func testTheStarlingsLandOnTheNumber() {
        let unit = 80.0, flight = Flock.Flight.number
        var flock = Flock(count: 400, shape: .places(places.map { SwarmPlace(x: $0.x / unit, y: $0.y / unit) }), wide: 2)
        var elapsed = 0.0
        while elapsed < flight.lands {
            flock.fly(1.0 / 30, gathering: flight.gathers(at: elapsed))
            elapsed += 1.0 / 30
        }
        let landed = flock.birds.filter { distance($0.x * unit, $0.y * unit) < 3 }.count
        XCTAssertGreaterThan(landed, 390)
        XCTAssertEqual(flight.strength(at: flight.lands, flown: flight.lands), 1)
        XCTAssertEqual(flight.strength(at: flight.seconds, flown: flight.seconds), 0)
    }

    func testTheButterfliesSettleBeforeTheNumberShows() {
        var swarm = Butterflies(places: places, width: 350)
        XCTAssertEqual(swarm.all.count, 340)
        let wings = swarm.all.compactMap(\.wings)
        XCTAssertEqual(wings.count, 64)
        XCTAssertFalse(wings.indices.contains { i in wings.dropFirst(i + 1).contains(wings[i]) }, "no two alike")
        XCTAssertEqual(Set(wings.map(\.color)).count, Butterflies.colors)
        XCTAssertTrue(swarm.all.allSatisfy { $0.x > 180 }, "none is there from nowhere: they all come in from the right")
        for _ in 0..<Int(Butterflies.lands * 60) { swarm.fly(1.0 / 60) }
        XCTAssertGreaterThan(swarm.all.filter { distance($0.x, $0.y) < 2 }.count, 330, "settled")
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
        var before = swarm.all, alike: [Double] = [], middle = 0.0
        for picture in 1...Int(Butterflies.lands * 60) {
            swarm.fly(1.0 / 60)
            let ways = zip(before, swarm.all).map { SwarmPlace(x: $1.x - $0.x, y: $1.y - $0.y) }
            let time = Double(picture) / 60
            for (i, way) in ways.enumerated() {
                XCTAssertLessThan(hypot(way.x, way.y), 6, "\(i) at \(time)")
                XCTAssertLessThan(abs(swarm.all[i].tilt - before[i].tilt), 0.12, "\(i) at \(time)")
                XCTAssertLessThan(abs(swarm.all[i].open - before[i].open), 0.07, "\(i) at \(time)")
                XCTAssertLessThan(abs(swarm.all[i].y), 100)
            }
            if time > 0.5, time < Butterflies.flies {
                middle += swarm.all.reduce(0) { $0 + $1.x } / Double(swarm.all.count) < 100 ? 1.0 / 60 : 0
                if picture % 15 == 0 { alike.append(sameWay(swarm.all, ways)) }
            }
            before = swarm.all
        }
        // The first ones, each its own way, came to 0.35; the starlings come to 0.5.
        XCTAssertGreaterThan(alike.reduce(0, +) / Double(alike.count), 0.8, "neighbours fly the same way")
        XCTAssertGreaterThan(alike.min() ?? 0, 0.5)
        XCTAssertGreaterThan(middle, 0.4, "a turn over the number before they settle")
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
        XCTAssertGreaterThan(most, 1_400)
        let last = water.strokes.filter { $0.strength > 0 }
        XCTAssertTrue(last.allSatisfy { distance($0.x, $0.y) < 3 }, "what is left stands in the number")
        water.flow(0.1)
        XCTAssertTrue(water.strokes.allSatisfy { $0.strength == 0 })
    }

    func testItRunsInFromTheLeft() {
        var water = Water(places: places, width: 350)
        water.flow(0.2)
        XCTAssertTrue(water.strokes.contains { $0.strength > 0 })
        XCTAssertTrue(water.strokes.filter { $0.strength > 0 }.allSatisfy { $0.x < -90 })
    }

    func testTheFirefliesMakeAMoonAndGoOut() {
        var swarm = Fireflies(width: 360, height: 260, moon: 70)
        XCTAssertTrue(swarm.all.allSatisfy { $0.light == 0 }, "dark first")
        func fly(to second: Double, from: Double) { for _ in 0..<Int((second - from) * 20) { swarm.fly(0.05) } }
        fly(to: 11, from: 0)
        XCTAssertGreaterThan(swarm.all.filter { $0.light > 0.2 }.count, 600)
        for f in swarm.all {
            XCTAssertLessThan(hypot(f.x, f.y), 78, "in the moon")
            XCTAssertGreaterThan(hypot(f.x - 0.42 * 70, f.y + 0.2 * 70), 56, "and it is a thin one")
        }
        fly(to: 25, from: 11)
        let left = swarm.all.filter { $0.light > 0 }.count
        XCTAssert((100...620).contains(left), "one by one: \(left)")
        fly(to: Fireflies.seconds + 0.5, from: 25)
        XCTAssertTrue(swarm.all.allSatisfy { $0.light == 0 })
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
        XCTAssertTrue(lights.all.allSatisfy { $0.x.isFinite && $0.y.isFinite && (0...1.01).contains($0.light) })
        XCTAssertTrue(Butterflies(places: [], width: 350).all.isEmpty)
        XCTAssertTrue(Water(places: [], width: 350).strokes.isEmpty)
    }
}
