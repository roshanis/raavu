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

    /// A sync that reads only the steps makes the card's "As of" newer than the heart rate, so today names its own time.
    func testTodayNamesTheTimeOfTheLastReading() throws {
        let raised = try XCTUnwrap(RaisedHeartRate.compute(day([72, 115, 115, 140, 72], gap: 10, from: 555), restingHR: 60))
        XCTAssertEqual(raised.lastMinute, 595)
        XCTAssertEqual(DailyTargetWording.line(raised: raised, target: .forDay(readiness: 78), soFar: true),
                       "Heart rate raised for 30\u{00A0}m by 09:55, high for 10\u{00A0}m of it. Steady day target: 9,000 steps. "
                       + "The minutes are a rough estimate from the day's heart rate readings.")
        XCTAssertEqual(raised.line(soFar: false), "Heart rate raised for 30\u{00A0}m, high for 10\u{00A0}m of it.")
        XCTAssertNil(try XCTUnwrap(RaisedHeartRate.compute(day([72, 72], gap: 10), restingHR: 60)).line(soFar: true))
    }

    /// Right after midnight, right before it, and after readings that can't be a heart rate.
    func testTheTimeNamedIsThatOfTheLastRealReading() throws {
        func lastMinute(_ readings: [RaisedHeartRate.Reading]) throws -> Int? {
            try XCTUnwrap(RaisedHeartRate.compute(readings, restingHR: 60)).lastMinute
        }
        XCTAssertEqual(try lastMinute(day([120, 120, 72], gap: 5, from: 0)), 10)
        XCTAssertEqual(try lastMinute(day([72, 120, 120], gap: 5, from: 1425)), 1435)
        XCTAssertEqual(try lastMinute(day([72, 120, 120, 0, 255], gap: 5, from: 600)), 610)
        XCTAssertEqual(try lastMinute(day([72, 120, 120, 120], gap: 5, from: 1430)), 1435, "1440 is the next day's")
    }

    func testWhereRaisedAndHighBegin() throws {
        for (bpm, minutes, high) in [(109, 0, 0), (110, 10, 0), (134, 10, 0), (135, 10, 10)] {
            let raised = try XCTUnwrap(RaisedHeartRate.compute(day([72, Double(bpm), Double(bpm)], gap: 5), restingHR: 60))
            XCTAssertEqual([raised.minutes, raised.highMinutes], [minutes, high], "\(bpm)")
        }
        // The person's own resting heart rate moves both: from 70, 110 bpm is under 40% of the reserve.
        XCTAssertEqual(try XCTUnwrap(RaisedHeartRate.compute(day([72, 110, 110], gap: 5), restingHR: 70)).minutes, 0)
    }

    func testReadingsFarApartGiveNoMinutes() {
        XCTAssertNil(RaisedHeartRate.compute([], restingHR: 60))
        XCTAssertNil(RaisedHeartRate.compute(day([150], gap: 5), restingHR: 60))
        XCTAssertNil(RaisedHeartRate.compute(day([72, 140, 140, 72], gap: 30), restingHR: 60))
        XCTAssertNil(RaisedHeartRate.compute(day([72, 140, 140, 72], gap: 11), restingHR: 60))
        XCTAssertNotNil(RaisedHeartRate.compute(day([72, 140, 140, 72], gap: 10), restingHR: 60))
    }

    private func minutes(_ readings: [RaisedHeartRate.Reading]) throws -> [Int] {
        let raised = try XCTUnwrap(RaisedHeartRate.compute(readings, restingHR: 60))
        return [raised.minutes, raised.highMinutes]
    }

    private func at(_ readings: (Int, Double)...) -> [RaisedHeartRate.Reading] {
        readings.map { .init(minuteOfDay: 480 + $0.0, bpm: $0.1) }
    }

    func testTimeWithoutTheRingAddsNothing() throws {
        // Off from 08:15 to 12:00, with a raised heart rate before and after: 08:05 to 08:10 and 12:00 to 12:05 count.
        let readings = day([72, 72, 120], gap: 5) + day([120, 120, 72], gap: 5, from: 720)
        XCTAssertEqual(try minutes(readings), [10, 0])
        // Codex on PR 273: a missed reading at 08:10 made 15 minutes out of two high readings, 10 minutes.
        XCTAssertEqual(try minutes(at((-5, 72), (0, 140), (5, 140), (15, 72))), [10, 10])
        XCTAssertEqual(try minutes(at((0, 72), (10, 140), (15, 72))), [5, 5])
        // A first day with two readings, and one more after four hours off.
        XCTAssertEqual(try minutes(at((0, 120), (5, 120), (245, 72))), [5, 0])
    }

    /// Codex on PR 273: at 08:11, a reading from 08:10 had counted until 08:20.
    func testNothingCountsBeyondTheLastReadingOrBeforeTheFirst() throws {
        XCTAssertEqual(try minutes(at((0, 140), (10, 72))), [0, 0])
        // Two readings 10 minutes apart can also be 5-minute ones with one missed between them: 5, until a third one comes.
        XCTAssertEqual(try minutes(at((0, 72), (10, 140))), [5, 5])
        XCTAssertEqual(try minutes(at((0, 72), (10, 140), (20, 72))), [10, 10])
        for count in 2...12 {
            XCTAssertEqual(try minutes(day([Double](repeating: 140, count: count), gap: 5)), [5 * (count - 1), 5 * (count - 1)])
        }
        // The whole day raised is the day from its first reading to its last.
        XCTAssertEqual(try minutes(day([Double](repeating: 140, count: 288), gap: 5, from: 0)), [1435, 1435])
    }

    /// Codex on PR 273: a missed reading at 08:10 gave the one at 08:15 its time too, until the next one came.
    func testAMissedReadingAddsNothing() throws {
        XCTAssertEqual(try minutes(at((-5, 72), (0, 72), (5, 72), (15, 140))), [5, 5])
        XCTAssertEqual(try minutes(at((-5, 72), (0, 72), (5, 72), (15, 140), (20, 72))), [5, 5])
        XCTAssertEqual(try minutes(at((-5, 72), (0, 72), (5, 72), (15, 140), (25, 72))), [5, 5])
        // Two hours without the ring, then one missed: the long gap says nothing about the interval.
        XCTAssertEqual(try minutes(at((-120, 72), (0, 72), (10, 140))), [5, 5])
        // Read every 5 minutes with one missed, at every moment of the hour: 5 for each reading after the first.
        for missed in 1...10 {
            for last in 2...11 {
                let readings = day([Double](repeating: 140, count: last + 1), gap: 5).filter { $0.minuteOfDay != 480 + 5 * missed }
                XCTAssertEqual(try minutes(readings), [5 * (readings.count - 1), 5 * (readings.count - 1)], "\(missed) of \(last)")
            }
        }
    }

    func testAnIntervalChangedDuringTheDay() throws {
        // 30 high minutes read every 10, then usual ones every 5. The other way round, the first wider gap counts for 5.
        XCTAssertEqual(try minutes(at((-10, 72), (0, 140), (10, 140), (20, 140), (30, 72), (35, 72), (40, 72), (45, 72), (50, 72))), [30, 30])
        XCTAssertEqual(try minutes(at((0, 72), (5, 72), (10, 140), (15, 140), (25, 140), (35, 140), (45, 72))), [25, 25])
        // Two high readings half an hour apart are two moments. They add nothing to the minutes read every 5 after them.
        XCTAssertEqual(try minutes(at((0, 140), (30, 140), (60, 72), (65, 72), (70, 120), (75, 72), (80, 72))), [5, 0])
    }

    func testTwoReadingsInOneMinuteCountOnceAndTheLowerOneCounts() throws {
        XCTAssertEqual(try minutes(at((0, 72), (5, 120), (5, 120), (10, 120))), [10, 0])
        for pair in [(72.0, 140.0), (140.0, 72.0)] {
            XCTAssertEqual(try minutes(at((0, 72), (5, pair.0), (5, pair.1), (10, 72))), [0, 0])
        }
    }

    func testImpossibleReadingsAreLeftOut() throws {
        let odd: [RaisedHeartRate.Reading] = [.init(minuteOfDay: 481, bpm: .nan), .init(minuteOfDay: 482, bpm: 250),
                                              .init(minuteOfDay: 483, bpm: 0), .init(minuteOfDay: 2000, bpm: 150)]
        let raised = try XCTUnwrap(RaisedHeartRate.compute(day([72, 72, 72], gap: 5) + odd, restingHR: 60))
        XCTAssertEqual(raised.minutes, 0)
        XCTAssertNil(raised.line)
        for resting in [Double.nan, .infinity, 0, -5] {
            XCTAssertNil(RaisedHeartRate.compute(day([120, 120], gap: 5), restingHR: resting), "\(resting)")
        }
        XCTAssertNotNil(RaisedHeartRate.compute(day([120, 120], gap: 5), restingHR: 300))
    }

    func testTheLineNamesNoCauseAndNoScale() {
        let line = DailyTargetWording.line(raised: RaisedHeartRate(minutes: 65, highMinutes: 0), target: .forDay(readiness: 78))
        XCTAssertEqual(line, "Heart rate raised for 1\u{00A0}h\u{00A0}05\u{00A0}m. Steady day target: 9,000 steps. "
            + "The minutes are a rough estimate from the day's heart rate readings.")
        for word in ["load", "/ 21", "workout", "exercise", "\u{2014}"] { XCTAssertFalse(line.contains(word), word) }
    }
}
