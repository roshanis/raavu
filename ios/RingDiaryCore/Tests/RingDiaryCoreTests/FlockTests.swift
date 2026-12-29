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
        quarter.fly(Flock.longestGap, gathering: true)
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
}
