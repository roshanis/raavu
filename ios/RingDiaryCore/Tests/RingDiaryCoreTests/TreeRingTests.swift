import XCTest
@testable import RingDiaryCore

/// Made-up nights only.
final class TreeRingTests: XCTestCase {
    /// The day `i` days after 1 January 2026.
    private func iso(_ i: Int) -> String { IsoDay.iso(IsoDay.days("2026-01-01")! + i)! }

    private func nights(_ n: Int, _ night: (Int) -> (Int?, Int?)) -> [TreeNight] {
        (0..<n).map { TreeNight(iso: iso($0), asleep: night($0).0, readiness: night($0).1) }
    }

    /// The tags for these nights: a day's tags go with the night after it.
    private func before(_ nights: some Sequence<Int>) -> Set<String> { Set(nights.map { iso($0 - 1) }) }

    func testARingForEveryNightWithSleep() throws {
        XCTAssertNil(TreeRing(nights(13) { _ in (420, 80) }))
        XCTAssertNil(TreeRing(nights(20) { ($0 < 7 ? nil : 420, 80) }))
        XCTAssertNil(TreeRing(nights(20) { ($0 < 7 ? 0 : 420, 80) }))
        XCTAssertEqual(TreeRing(nights(20) { ($0 < 6 ? nil : 420, nil) })?.rings.count, 14)
        let year = try XCTUnwrap(TreeRing(nights(400) { ($0 < 40 ? 700 : 420, 80) }))
        XCTAssertEqual(year.rings.count, 365)
        XCTAssertEqual(try XCTUnwrap(year.rings.last).radius, 1, accuracy: 1e-9)
    }

    /// Width and shade are about the person's own middle night and score, so the same pattern gives the same picture.
    func testOnlyWhatIsUnusualForYouShows() throws {
        func tree(sleep: Int, score: Int) throws -> TreeRing {
            try XCTUnwrap(TreeRing(nights(30) { i in
                (i == 10 ? sleep * 12 / 10 : i == 20 ? sleep * 8 / 10 : sleep, i == 10 ? score + 10 : i == 20 ? score - 10 : score)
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
        let t = try XCTUnwrap(TreeRing(nights(40) { i in (i % 3 == 0 ? 1 : i % 3 == 1 ? 960 : 420, i % 2 == 0 ? 0 : 100) },
                                       travelDays: before(stride(from: 0, to: 40, by: 5))))
        XCTAssertTrue(t.rings.allSatisfy { $0.width > 0 && (0...1).contains($0.shade) })
        XCTAssertTrue(t.outlines(points: 90).joined().allSatisfy { $0.x.isFinite && $0.y.isFinite })
    }

    func testAStretchOfTravelIsOneKnot() throws {
        let t = try XCTUnwrap(TreeRing(nights(100) { _ in (420, 80) }, travelDays: before([Int](20...27) + [60])))
        XCTAssertEqual(t.knots.map(\.radius), [t.rings[23].radius, t.rings[60].radius])
        XCTAssertTrue(TreeRingWording.spoken(t).hasSuffix("100 rings, one for each night and 2 knots for travel."))
        let often = try XCTUnwrap(TreeRing(nights(100) { _ in (420, 80) }, travelDays: before(stride(from: 0, to: 100, by: 4))))
        XCTAssertEqual(often.knots.count, TreeRing.maximumKnots)
        XCTAssertEqual(TreeRing(nights(100) { _ in (420, 80) })?.knots, [])
    }

    /// The tags decide where a trip ends, not the rings. A day without any reading isn't among the nights at all.
    func testANightWithoutTheRingOnATrip() throws {
        func tree(without: Set<Int>, travel: [Int]) throws -> TreeRing {
            try XCTUnwrap(TreeRing(nights(60) { _ in (420, 80) }.enumerated().filter { !without.contains($0.offset) }.map(\.element),
                                   travelDays: before(travel)))
        }
        // The nights are read 30 at a time: 29 and 30 are on either side of that border too.
        for gap in [14, 29, 30] {
            XCTAssertEqual(try tree(without: [gap], travel: [gap - 1, gap, gap + 1]).knots.count, 1, "\(gap)")
            XCTAssertEqual(try tree(without: [gap], travel: [gap - 1, gap + 1]).knots.count, 2, "\(gap)")
        }
        XCTAssertEqual(try tree(without: [14], travel: [14]).knots, [], "no ring to put it on")
        // The longest trips are the longest in days, also when the ring was worn for one night of them.
        let short = [2, 5, 8, 11, 14, 17].flatMap { [$0, $0 + 1] }
        let t = try tree(without: Set(31...39), travel: short + [Int](30...39))
        XCTAssertEqual(t.knots.count, TreeRing.maximumKnots)
        XCTAssertTrue(t.knots.contains { $0.radius == t.rings[30].radius })
    }

    /// The lines never leave the picture, never cross the middle, and are the same every time.
    func testOutlines() throws {
        let t = try XCTUnwrap(TreeRing(nights(365) { i in (420 + (i * 37) % 90 - 45, 80 + (i * 13) % 20 - 10) }, travelDays: before(120...130)))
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
