// RingKitTests: whether the line after a sync that stopped early says to charge the ring first (`BatteryStats.isLow` on
// `RingHistory.newestBattery`). Made-up readings.
import XCTest
import RingKit
import RingScores
import RingTime

final class BatteryIsLowTests: XCTestCase {
    private let now = WallSecond(iso: "2026-04-14T20:00:00")!

    private func reading(_ percent: Int?, charging: Bool? = false, secondsAgo: Int64 = 0) -> RingBatteryReading {
        RingBatteryReading(second: WallSecond(secondsSince1970: now.secondsSince1970 - secondsAgo)!, percent: percent, charging: charging)
    }

    func testTheLevelTheChargerAndTheAgeDecide() {
        for percent in [0, 5, 25] { XCTAssertTrue(BatteryStats.isLow(reading(percent), now: now), "\(percent)%") }
        for percent in [26, 60, 100] { XCTAssertFalse(BatteryStats.isLow(reading(percent), now: now), "\(percent)%") }
        XCTAssertTrue(BatteryStats.isLow(reading(25, charging: nil), now: now), "it didn't say whether it was charging")
        XCTAssertFalse(BatteryStats.isLow(reading(25, charging: true), now: now))
        XCTAssertFalse(BatteryStats.isLow(reading(nil), now: now))
        XCTAssertFalse(BatteryStats.isLow(nil, now: now))
        XCTAssertTrue(BatteryStats.isLow(reading(25, secondsAgo: 12 * 3600), now: now))
        XCTAssertFalse(BatteryStats.isLow(reading(25, secondsAgo: 12 * 3600 + 1), now: now))
        XCTAssertFalse(BatteryStats.isLow(reading(25, secondsAgo: -1), now: now), "the phone's clock was set back since")
    }

    /// Whether it is low at `now`, with these readings stored and another ring chosen at `ringSince`.
    private func isLow(_ stored: [(at: String, percent: Int, charging: Bool)], ringSince: String? = nil) throws -> Bool {
        let history = try RingHistory.inMemory()
        for r in stored {
            try history.recordBattery(percent: r.percent, charging: r.charging, at: try XCTUnwrap(WallMinute(iso: r.at)), source: "sync")
        }
        return BatteryStats.isLow(try history.newestBattery(now: now.minute, ringSince: ringSince.flatMap(WallMinute.init(iso:))), now: now)
    }

    func testTheNewestStoredReadingOfTheRingInUseCounts() throws {
        XCTAssertFalse(try isLow([]))
        XCTAssertTrue(try isLow([("2026-04-14T12:00", 40, false), ("2026-04-14T19:00", 20, false)]))
        XCTAssertFalse(try isLow([("2026-04-14T12:00", 20, false), ("2026-04-14T19:00", 40, false)]))
        XCTAssertFalse(try isLow([("2026-04-14T12:00", 20, false), ("2026-04-14T19:00", 20, true)]), "on the charger by then")
        XCTAssertTrue(try isLow([("2026-04-14T08:00", 20, false)]))
        XCTAssertFalse(try isLow([("2026-04-14T07:59", 20, false)]))
        XCTAssertFalse(try isLow([("2026-04-10T19:00", 20, false)]))
        // The clock was set back after a charge: the older low reading doesn't take the place of the newest one.
        XCTAssertFalse(try isLow([("2026-04-14T19:00", 20, false), ("2026-04-14T21:00", 90, false)]))
        // The low reading is the ring's before.
        XCTAssertFalse(try isLow([("2026-04-14T18:00", 20, false)], ringSince: "2026-04-14T18:01"))
        XCTAssertTrue(try isLow([("2026-04-14T18:00", 90, false), ("2026-04-14T18:01", 20, false)], ringSince: "2026-04-14T18:01"))
    }
}
