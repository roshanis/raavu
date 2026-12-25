// RingKitTests: the umbrella re-exports every module.
// Source of truth: each module's own (see ios/RingKit/README.md).
import XCTest
import RingKit

final class RingKitTests: XCTestCase {
    func testUmbrellaReExportsEveryModule() {
        // One name from each: RingProtocol, RingGuard, RingDecode, RingStore, RingIngest, RingScores (RingTime is below).
        let names: [Any.Type] = [RingPacket.self, GuardedWrite.self, RingDecoder.self, RingDatabase.self, RingIngestor.self,
                                 DayMetrics.self]
        XCTAssertEqual(names.count, 6)
        XCTAssertEqual(RingDay(year: 2026, month: 11, day: 15)?.iso, "2026-11-15")
    }
}
