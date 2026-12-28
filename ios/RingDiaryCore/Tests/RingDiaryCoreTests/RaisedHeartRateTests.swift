import Foundation
import XCTest
@testable import RingDiaryCore

final class RaisedHeartRateTests: XCTestCase {
    /// Made-up readings from 08:00, one every `gap` minutes. With a resting 60, 110 bpm is 40% of the reserve and 135 is 60%.
    private func day(_ bpm: [Double], gap: Int, from start: Int = 480) -> [RaisedHeartRate.Reading] {
        bpm.enumerated().map { .init(minuteOfDay: start + $0 * gap, bpm: $1) }
    }

    func testMinutesFollowTheLoggingInterval() throws {
        // The same 60 minutes, 40 of them raised and 20 of those high, read every 5 and every 10 minutes.
        let five = [Double](repeating: 72, count: 4) + [Double](repeating: 115, count: 4) + [Double](repeating: 140, count: 4)
        let ten = [72, 72, 115, 115, 140, 140].map(Double.init)
        for readings in [day(five, gap: 5), day(ten, gap: 10)] {
            let raised = try XCTUnwrap(RaisedHeartRate.compute(readings, restingHR: 60))
            XCTAssertEqual([raised.minutes, raised.highMinutes], [40, 20])
            XCTAssertEqual(raised.line, "Heart rate raised for 40\u{00A0}m, high for 20\u{00A0}m of it.")
        }
    }

    func testWhereRaisedAndHighBegin() throws {
        for (bpm, minutes, high) in [(109, 0, 0), (110, 10, 0), (134, 10, 0), (135, 10, 10)] {
            let raised = try XCTUnwrap(RaisedHeartRate.compute(day([Double(bpm), Double(bpm)], gap: 5), restingHR: 60))
            XCTAssertEqual([raised.minutes, raised.highMinutes], [minutes, high], "\(bpm)")
        }
    }

    func testReadingsFarApartGiveNoMinutes() {
        XCTAssertNil(RaisedHeartRate.compute([], restingHR: 60))
        XCTAssertNil(RaisedHeartRate.compute(day([150], gap: 5), restingHR: 60))
        XCTAssertNil(RaisedHeartRate.compute(day([72, 140, 140, 72], gap: 30), restingHR: 60))
        XCTAssertNil(RaisedHeartRate.compute(day([72, 140, 140, 72], gap: 11), restingHR: 60))
        XCTAssertNotNil(RaisedHeartRate.compute(day([72, 140, 140, 72], gap: 10), restingHR: 60))
    }

    func testTimeWithoutTheRingAddsNothing() throws {
        // Off from 08:15 to 12:00: the last reading before it still counts for 5 minutes only.
        let readings = day([72, 120, 120], gap: 5) + day([72, 72, 72], gap: 5, from: 720)
        XCTAssertEqual(try XCTUnwrap(RaisedHeartRate.compute(readings, restingHR: 60)).minutes, 10)
        // Two readings in one minute count once, and the day ends at midnight.
        let twice = day([120, 120, 120], gap: 5) + [.init(minuteOfDay: 485, bpm: 120)]
        XCTAssertEqual(try XCTUnwrap(RaisedHeartRate.compute(twice, restingHR: 60)).minutes, 15)
        XCTAssertEqual(try XCTUnwrap(RaisedHeartRate.compute(day([120, 120], gap: 5, from: 1433), restingHR: 60)).minutes, 7)
    }

    func testImpossibleReadingsAreLeftOut() throws {
        let odd: [RaisedHeartRate.Reading] = [.init(minuteOfDay: 481, bpm: .nan), .init(minuteOfDay: 482, bpm: 250),
                                              .init(minuteOfDay: 483, bpm: 0), .init(minuteOfDay: 2000, bpm: 150)]
        let raised = try XCTUnwrap(RaisedHeartRate.compute(day([72, 72, 72], gap: 5) + odd, restingHR: 60))
        XCTAssertEqual(raised.minutes, 0)
        XCTAssertNil(raised.line)
        XCTAssertNil(RaisedHeartRate.compute(day([120, 120], gap: 5), restingHR: .nan))
        XCTAssertNotNil(RaisedHeartRate.compute(day([120, 120], gap: 5), restingHR: 300))
    }

    func testTheLineNamesNoCauseAndNoScale() {
        let line = DailyTargetWording.line(raised: RaisedHeartRate(minutes: 65, highMinutes: 0), target: .forDay(readiness: 78))
        XCTAssertEqual(line, "Heart rate raised for 1\u{00A0}h\u{00A0}05\u{00A0}m. Steady day target: 9,000 steps. "
            + "The minutes are a rough estimate from the day's heart rate readings.")
        for word in ["load", "/ 21", "workout", "exercise", "\u{2014}"] { XCTAssertFalse(line.contains(word), word) }
    }
}
