import XCTest
@testable import RingDiaryCore

/// The flock of starlings on the setup screens (issue 274).
final class FlockTests: XCTestCase {
    private func flown(_ flock: Flock, _ seconds: Double, gathering: Bool) -> Flock {
        var flock = flock
        for _ in 0..<Int(seconds * 30) { flock.fly(1.0 / 30, gathering: gathering) }
        return flock
    }

    private func fromMiddle(_ bird: Flock.Bird) -> Double { hypot(bird.x, bird.y) }

    func testTheSameFlockEveryTime() {
        let one = flown(Flock(count: 300, shape: .ring), 2, gathering: false)
        let two = flown(Flock(count: 300, shape: .ring), 2, gathering: false)
        XCTAssertEqual(one.birds, two.birds)
        XCTAssertNotEqual(one.birds, Flock(count: 300, shape: .ring).birds, "it moves")
    }

    func testTheRingIsFullOnceTheyHaveGathered() {
        let seconds = Flock.gatherSeconds + Flock.settleSeconds
        let flock = flown(flown(Flock(count: 1_600, shape: .ring), 4, gathering: false), seconds, gathering: true)
        XCTAssertEqual(flock.gathered, 1)
        for bird in flock.birds {
            XCTAssertEqual(fromMiddle(bird), 0.76, accuracy: 0.13)
            XCTAssertLessThan(hypot(bird.vx, bird.vy), 0.2, "still when the picture stops")
        }
        // All the way round: no quarter has much more or less than a quarter of them.
        for quarter in 0..<4 {
            let here = flock.birds.filter { Int((atan2($0.y, $0.x) + .pi) / (.pi / 2)) % 4 == quarter }.count
            XCTAssertEqual(Double(here), 400, accuracy: 70)
        }
    }

    func testTheMarkHasRaavusThreeRingsEachInItsColour() {
        var flock = Flock(count: 1_600, shape: .mark)
        flock.settle(gathered: true)
        guard case .arcs(let arcs) = Flock.Shape.mark else { return XCTFail("three rings") }
        XCTAssertEqual(arcs.map(\.share), [0.9, 0.75, 0.6], "as BrandMark draws them")
        for (i, arc) in arcs.enumerated() {
            let birds = flock.birds.filter { $0.tint == i }
            XCTAssertGreaterThan(birds.count, 150)
            for bird in birds {
                XCTAssertEqual(fromMiddle(bird), arc.radius, accuracy: arc.thickness / 2 + 0.001)
                // Clockwise from the top; the rest of the way round stays open.
                let round = (atan2(bird.y, bird.x) + .pi / 2 + 2 * .pi).truncatingRemainder(dividingBy: 2 * .pi) / (2 * .pi)
                XCTAssertLessThanOrEqual(round, arc.share + 0.001)
            }
        }
    }

    func testTheyFlyLooselyAndStayInThePicture() {
        for wide in [1.0, 1.6, 9.0] {
            var flock = Flock(count: 500, shape: .ring, wide: wide)
            for _ in 0..<(40 * 30) {
                flock.fly(1.0 / 30, gathering: false)
                for bird in flock.birds {
                    XCTAssertLessThan(abs(bird.y), 1.1)
                    XCTAssertLessThan(abs(bird.x), 1.1 * min(2, wide))
                }
            }
            XCTAssertEqual(flock.gathered, 0)
            let onTheRing = flock.birds.filter { abs(fromMiddle($0) - 0.76) < 0.1 }.count
            XCTAssertLessThan(onTheRing, 300, "a flock, not the ring")
        }
    }

    /// Like a real murmuration: one body without strays or holes, that crosses the whole picture and never stays the same.
    func testTheLooseFlockIsOneBodyThatFliesAcrossThePicture() {
        for wide in [1.0, 2.0] {
            var flock = Flock(count: 600, shape: .ring, wide: wide)
            var middles: [Double] = [], lengths: [Double] = []
            for _ in 0..<15 {
                flock = flown(flock, 0.8, gathering: false)
                let birds = flock.birds
                let alone = birds.filter { bird in
                    birds.filter { hypot($0.x - bird.x, $0.y - bird.y) < 0.16 }.count < 4
                }.count
                XCTAssertLessThan(alone, 15, "hardly any bird is by itself")
                let xs = birds.map(\.x).sorted()
                middles.append(xs[300])
                lengths.append(xs[570] - xs[30])
            }
            XCTAssertGreaterThan(middles.max()! - middles.min()!, 0.7 * wide, "from one side to the other")
            XCTAssertGreaterThan(lengths.max()!, 1.8 * lengths.min()!, "drawn out, then close together")
        }
    }

    /// Nobody jumps or brakes, also not in the first pictures.
    func testTheLooseFlockMovesSmoothly() {
        var flock = Flock(count: 800, shape: .ring, wide: 2)
        func speed(_ flock: Flock) -> Double { flock.birds.reduce(0) { $0 + hypot($1.vx, $1.vy) } / 800 }
        let start = speed(flock)
        for picture in 0..<(20 * 30) {
            let before = flock.birds
            flock.fly(1.0 / 30, gathering: false)
            let far = zip(before, flock.birds).map { hypot($0.x - $1.x, $0.y - $1.y) }.max()!
            XCTAssertLessThan(far, 0.12, "picture \(picture)")
            if picture < 6 { XCTAssertEqual(speed(flock), start, accuracy: 0.15 * start) }
        }
    }

    /// Dark waves run through the loose flock, and are gone once the shape stands.
    func testDarkWavesRunThroughTheFlock() {
        var flock = Flock(count: 1_000, shape: .ring)
        var turned = Set<Int>()
        for _ in 0..<60 {
            flock.fly(1.0 / 30, gathering: false)
            let turning = flock.birds.indices.filter { flock.birds[$0].look == .turning }
            XCTAssertGreaterThan(turning.count, 60)
            XCTAssertLessThan(turning.count, 450, "a wave, not all of them")
            turned.formUnion(turning)
        }
        XCTAssertGreaterThan(turned.count, 900, "within two seconds it has reached nearly all")
        flock.settle(gathered: true)
        XCTAssertFalse(flock.birds.contains { $0.look == .turning })
        XCTAssertGreaterThan(flock.birds.filter { $0.look == .near }.count, 700)
    }

    func testTheyLetGoOfTheShapeAgain() {
        var flock = Flock(count: 200, shape: .ring)
        flock.settle(gathered: true)
        XCTAssertEqual(flock.gathered, 1)
        XCTAssertEqual(flown(flock, 2, gathering: false).gathered, 0)
    }

    /// The app was away, the clock was set back, or a picture came twice.
    func testOddGapsBetweenPicturesDoNoHarm() {
        let start = Flock(count: 200, shape: .ring)
        for gap: Double in [0, -5, Double.nan, Double.infinity, -Double.infinity] {
            var flock = start
            flock.fly(gap, gathering: true)
            XCTAssertEqual(flock.birds, start.birds, "\(gap)")
        }
        var away = start, quarter = start
        away.fly(86_400, gathering: true)
        quarter.fly(Swarm.longestGap, gathering: true)
        XCTAssertEqual(away.birds, quarter.birds, "it goes on from where it was")
        XCTAssertLessThan(away.gathered, 0.1)
    }

    /// A slow phone draws fewer pictures, and the shape is still there on time.
    func testFewPicturesASecondReachTheShapeAtTheSameTime() {
        var slow = Flock(count: 200, shape: .ring)
        for _ in 0..<Int((Flock.gatherSeconds + Flock.settleSeconds) * 5) { slow.fly(0.2, gathering: true) }
        XCTAssertEqual(slow.gathered, 1)
        for bird in slow.birds { XCTAssertEqual(fromMiddle(bird), 0.76, accuracy: 0.13) }
    }

    func testEmptyAndOddFlocks() {
        XCTAssertTrue(Flock(count: 0, shape: .ring).birds.isEmpty)
        XCTAssertTrue(Flock(count: -3, shape: .mark).birds.isEmpty)
        XCTAssertEqual(Flock(count: 1_000_000, shape: .ring).birds.count, 4_000)
        for flock in [Flock(count: 20, shape: .arcs([])), Flock(count: 20, shape: .ring, tints: 0, wide: .nan)] {
            XCTAssertTrue(flown(flock, 1, gathering: true).birds.allSatisfy { $0.x.isFinite && $0.y.isFinite && $0.tint == 0 })
        }
        XCTAssertEqual(Set(Flock(count: 30, shape: .ring, tints: 3).birds.map(\.tint)), [0, 1, 2])
    }

    func testItMovesOnlyWhileSomeoneSeesItAndTheShapeIsNotDone() {
        XCTAssertEqual(Flock.motion(reduceMotion: false, lowPower: false, seen: true, done: false), .flying)
        XCTAssertEqual(Flock.motion(reduceMotion: false, lowPower: false, seen: false, done: false), .held)
        XCTAssertEqual(Flock.motion(reduceMotion: false, lowPower: false, seen: true, done: true), .held)
        for seen in [true, false] {
            XCTAssertEqual(Flock.motion(reduceMotion: true, lowPower: false, seen: seen, done: false), .still)
            XCTAssertEqual(Flock.motion(reduceMotion: false, lowPower: true, seen: seen, done: false), .still)
        }
    }

    /// Around the Readiness score: closer together on a high one, and there is always room for the number.
    func testTheRingIsTightForAHighScoreAndLooseForALowOne() {
        func width(_ score: Int) -> (inner: Double, outer: Double) {
            var flock = Flock(count: 500, shape: .ring(score: score))
            flock.settle(gathered: true)
            let out = flock.birds.map { hypot($0.x, $0.y) }
            return (out.min() ?? 0, out.max() ?? 0)
        }
        let widths = [100, 82, 54, 0].map(width)
        for (tight, loose) in zip(widths, widths.dropFirst()) {
            XCTAssertLessThanOrEqual(tight.outer - tight.inner, loose.outer - loose.inner + 1e-9)
        }
        XCTAssertLessThan(widths[1].outer - widths[1].inner, 0.6 * (widths[2].outer - widths[2].inner))
        for score in [-5, 0, 54, 82, 100, 120] {
            XCTAssertGreaterThan(width(score).inner, 0.45, "\(score)")
            XCTAssertLessThanOrEqual(width(score).outer, 1, "\(score)")
        }
    }

    /// What the guides say about it: tighter with every point from 63 up, and the same ring for every score below.
    func testTheRingGetsTighterFromSixtyThreeUp() {
        for score in 63...100 { XCTAssertNotEqual(Flock.Shape.ring(score: score), .ring(score: score - 1), "\(score)") }
        for score in 0...62 { XCTAssertEqual(Flock.Shape.ring(score: score), .ring(score: 0), "\(score)") }
    }

    /// Another range on Trends: the birds leave the old nights from where they are, and land on the new ones.
    func testTheyFlyFromOneShapeToAnother() {
        let week = (0..<7).map { SwarmPlace(x: Double($0) * 0.5 - 1.5, y: 0.3) }
        let month = (0..<30).map { SwarmPlace(x: Double($0) * 0.1 - 1.45, y: -0.3) }
        var flock = Flock(count: 600, shape: .clusters(at: week, size: 0.05), wide: 2)
        flock.settle(gathered: true)
        let before = flock.birds
        XCTAssertTrue(before.allSatisfy { abs($0.y - 0.3) < 0.06 })
        flock.aim(at: .clusters(at: month, size: 0.05))
        XCTAssertEqual(flock.birds.map(\.x), before.map(\.x), "nobody jumps")
        let flight = Flock.Flight.nights
        var elapsed = 0.0
        while elapsed < flight.lands {
            flock.fly(1.0 / 30, gathering: flight.gathers(at: elapsed))
            elapsed += 1.0 / 30
        }
        XCTAssertGreaterThan(flock.birds.filter { abs($0.y + 0.3) < 0.08 }.count, 580)
        let nights = Set(flock.birds.map { Int((($0.x + 1.45) / 0.1).rounded()) })
        XCTAssertTrue(nights.isSuperset(of: 0..<30), "every night has its birds")
    }

    func testAnEmptyShapeIsNoCrash() {
        for shape in [Flock.Shape.places([]), .arcs([]), .clusters(at: [], size: 1)] {
            var flock = Flock(count: 10, shape: shape)
            flock.fly(0.1, gathering: true)
            XCTAssertTrue(flock.birds.allSatisfy { $0.x.isFinite && $0.y.isFinite })
        }
    }
}
