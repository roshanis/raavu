import XCTest
@testable import RingDiaryCore

/// Made-up nights only.
final class TreeRingTests: XCTestCase {
    private func nights(_ n: Int, _ night: (Int) -> (Int?, Int?, Bool)) -> [TreeNight] {
        (0..<n).map { i in
            let (asleep, readiness, travel) = night(i)
            return TreeNight(iso: String(format: "2026-%02d-%02d", i / 28 + 1, i % 28 + 1), asleep: asleep,
                             readiness: readiness, travel: travel)
        }
    }

    func testARingForEveryNightWithSleep() throws {
        XCTAssertNil(TreeRing(nights(13) { _ in (420, 80, false) }))
        XCTAssertNil(TreeRing(nights(20) { ($0 < 7 ? nil : 420, 80, false) }))
        XCTAssertNil(TreeRing(nights(20) { ($0 < 7 ? 0 : 420, 80, false) }))
        XCTAssertEqual(TreeRing(nights(20) { ($0 < 6 ? nil : 420, nil, false) })?.rings.count, 14)
        let year = try XCTUnwrap(TreeRing(nights(400) { ($0 < 40 ? 700 : 420, 80, false) }))
        XCTAssertEqual(year.rings.count, 365)
        XCTAssertEqual(try XCTUnwrap(year.rings.last).radius, 1, accuracy: 1e-9)
    }

    /// Width and shade are about the person's own middle night and score, so the same pattern gives the same picture.
    func testOnlyWhatIsUnusualForYouShows() throws {
        func tree(sleep: Int, score: Int) throws -> TreeRing {
            try XCTUnwrap(TreeRing(nights(30) { i in
                (i == 10 ? sleep * 12 / 10 : i == 20 ? sleep * 8 / 10 : sleep, i == 10 ? score + 10 : i == 20 ? score - 10 : score, false)
            }))
        }
        let t = try tree(sleep: 400, score: 80)
        XCTAssertGreaterThan(t.rings[10].width, 1.5 * t.rings[0].width)
        XCTAssertLessThan(t.rings[20].width, 0.5 * t.rings[0].width)
        XCTAssertEqual([t.rings[0].shade, t.rings[10].shade, t.rings[20].shade], [0.5, 0.75, 0.25])
        XCTAssertEqual(t, try tree(sleep: 500, score: 60))
        for (before, after) in zip(t.rings, t.rings.dropFirst()) { XCTAssertGreaterThan(after.radius, before.radius) }
    }

    /// No input can give a ring without width, or a point that can't be drawn.
    func testExtremeNights() throws {
        let t = try XCTUnwrap(TreeRing(nights(40) { i in (i % 3 == 0 ? 1 : i % 3 == 1 ? 960 : 420, i % 2 == 0 ? 0 : 100, i % 5 == 0) }))
        XCTAssertTrue(t.rings.allSatisfy { $0.width > 0 && (0...1).contains($0.shade) })
        XCTAssertTrue(t.outlines(points: 90).joined().allSatisfy { $0.x.isFinite && $0.y.isFinite })
    }

    func testAStretchOfTravelIsOneKnot() throws {
        let t = try XCTUnwrap(TreeRing(nights(100) { (420, 80, (20...27).contains($0) || $0 == 60) }))
        XCTAssertEqual(t.knots.map(\.radius), [t.rings[23].radius, t.rings[60].radius])
        XCTAssertTrue(TreeRingWording.spoken(t).hasSuffix("100 rings, one for each night and 2 knots for travel."))
        let often = try XCTUnwrap(TreeRing(nights(100) { (420, 80, $0 % 4 == 0) }))
        XCTAssertEqual(often.knots.count, TreeRing.maximumKnots)
        XCTAssertEqual(TreeRing(nights(100) { _ in (420, 80, false) })?.knots, [])
    }

    /// A night without the ring ends the trip only when its day has no Travel tag; a day that isn't there has none.
    func testANightWithoutTheRingBetweenTwoTrips() throws {
        func knots(taggedGap: Bool, missing: Bool = false) throws -> Int {
            var all = nights(30) { ($0 == 14 ? nil : 420, 80, $0 == 13 || $0 == 15 || (taggedGap && $0 == 14)) }
            if missing { all.remove(at: 14) }
            let t = try XCTUnwrap(TreeRing(all))
            XCTAssertEqual(t.rings.count, 29)
            return t.knots.count
        }
        XCTAssertEqual(try knots(taggedGap: false), 2)
        XCTAssertEqual(try knots(taggedGap: false, missing: true), 2)
        XCTAssertEqual(try knots(taggedGap: true), 1)
    }

    /// The lines never leave the picture, never cross the middle, and are the same every time.
    func testOutlines() throws {
        let t = try XCTUnwrap(TreeRing(nights(365) { i in (420 + (i * 37) % 90 - 45, 80 + (i * 13) % 20 - 10, (120...130).contains(i)) }))
        let lines = t.outlines()
        XCTAssertEqual(lines, t.outlines())
        XCTAssertEqual(lines.count, 365)
        for p in lines.joined() { XCTAssertLessThan((p.x * p.x + p.y * p.y).squareRoot(), 1.2) }
        for (ring, line) in zip(t.rings, lines) {
            XCTAssertTrue(line.allSatisfy { ($0.x * $0.x + $0.y * $0.y).squareRoot() > ring.radius * 0.5 })
        }
    }

    func testTheWordsClaimNothing() {
        XCTAssertEqual(TreeRingWording.early(5), "Your picture starts at 14 nights. You have 5.")
        for text in [TreeRingWording.explanation, TreeRingWording.privacy] {
            XCTAssertFalse(text.lowercased().contains("health"), text)
        }
    }
}
