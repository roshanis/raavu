import XCTest
@testable import RingDiaryCore

final class OvernightChangeTests: XCTestCase {
    private typealias R = OvernightChange.Reading
    private let none = OvernightChange.Reading(value: nil, usual: nil)
    private let day = "2026-11-29"
    /// Nights ending on the days right before `day`, the last one the day before; usual 420 = 7 h.
    private let nights = OvernightChangeTests.nights([400, 410, 420, 420, 420, 430, 440])

    private static func nights(_ minutes: [Int?], lastDaysBack: Int = 1) -> [OvernightChange.Night] {
        let end = 29 - lastDaysBack
        return minutes.enumerated().compactMap { i, m in
            let d = end - (minutes.count - 1 - i)
            let iso = d >= 1 ? String(format: "2026-11-%02d", d) : String(format: "2026-10-%02d", 31 + d)
            return OvernightChange.Night(iso: iso, asleepMinutes: m)
        }
    }

    func testLongerSleepAndALowSideRestingHeartRate() {
        let s = OvernightChange.sentence(day: day, asleepMinutes: 452, nights: nights,
                                         restingHR: R(value: 53.5, usual: 53...57), hrv: R(value: 46, usual: 41...50),
                                         temperature: R(value: 36.5, usual: 36.3...36.7))
        XCTAssertEqual(s, "You slept 32 minutes longer than your usual. "
                          + "Your resting heart rate was on the lower side of your usual range.")
    }

    func testAReadingOutsideItsRangeComesFirst() {
        let s = OvernightChange.sentence(day: day, asleepMinutes: 340, nights: nights,
                                         restingHR: R(value: 59, usual: 53...57), hrv: R(value: 39, usual: 41...50),
                                         temperature: R(value: 36.5, usual: 36.3...36.7))
        XCTAssertEqual(s, "You slept 1 hour 20 minutes less than your usual. "
                          + "Your resting heart rate was above your usual range and your HRV was below it. "
                          + "Both are usually the less good direction.")
        let hrv = OvernightChange.readingLine(restingHR: R(value: 55, usual: 53...57), hrv: R(value: 39, usual: 41...50),
                                              temperature: none)
        XCTAssertEqual(hrv, "Your HRV was below your usual range.")
    }

    /// Every mix of resting heart rate and HRV above, in and below their ranges. A lower resting heart rate
    /// and a higher HRV are the better direction, so the two never share one "above" or "below".
    func testEveryMixOfRestingHeartRateAndHRV() {
        let low = R(value: 51, usual: 53...57), mid = R(value: 55, usual: 53...57), high = R(value: 59, usual: 53...57)
        let hrvLow = R(value: 39, usual: 41...50), hrvMid = R(value: 45.5, usual: 41...50), hrvHigh = R(value: 52, usual: 41...50)
        let want: [(rhr: R, hrv: R, line: String)] = [
            (high, hrvHigh, "Your HRV was above your usual range, usually the better direction. Your resting heart rate was above it too, usually the less good direction."),
            (low, hrvLow, "Your resting heart rate was below your usual range, usually the better direction. Your HRV was below it too, usually the less good direction."),
            (low, hrvHigh, "Your resting heart rate was below your usual range and your HRV was above it. Both are usually the better direction."),
            (high, hrvLow, "Your resting heart rate was above your usual range and your HRV was below it. Both are usually the less good direction."),
            (high, hrvMid, "Your resting heart rate was above your usual range."),
            (low, hrvMid, "Your resting heart rate was below your usual range."),
            (mid, hrvHigh, "Your HRV was above your usual range."),
            (mid, hrvLow, "Your HRV was below your usual range."),
            (mid, hrvMid, "Your overnight readings were in your usual range."),
        ]
        for (rhr, hrv, line) in want {
            XCTAssertEqual(OvernightChange.readingLine(restingHR: rhr, hrv: hrv, temperature: none), line)
        }
    }

    /// Skin temperature gets a sentence of its own after the other two, and no better or less good direction.
    func testSkinTemperatureIsNeverJoinedToTheOthers() {
        let warm = R(value: 37.1, usual: 36.3...36.7), cool = R(value: 36.1, usual: 36.3...36.7)
        let hrvHigh = R(value: 52, usual: 41...50)
        XCTAssertEqual(OvernightChange.readingLine(restingHR: none, hrv: hrvHigh, temperature: warm),
                       "Your HRV was above your usual range. Your skin temperature was above your usual range.")
        XCTAssertEqual(OvernightChange.readingLine(restingHR: R(value: 59, usual: 53...57), hrv: none, temperature: cool),
                       "Your resting heart rate was above your usual range. Your skin temperature was below your usual range.")
        XCTAssertEqual(OvernightChange.readingLine(restingHR: R(value: 51, usual: 53...57), hrv: hrvHigh, temperature: cool),
                       "Your resting heart rate was below your usual range and your HRV was above it. "
                       + "Both are usually the better direction. Your skin temperature was below your usual range.")
        XCTAssertEqual(OvernightChange.readingLine(restingHR: R(value: 55, usual: 53...57), hrv: none, temperature: warm),
                       "Your skin temperature was above your usual range.")
    }

    func testEverythingInTheMiddle() {
        let s = OvernightChange.sentence(day: day, asleepMinutes: 425, nights: nights,
                                         restingHR: R(value: 55, usual: 53...57), hrv: R(value: 45.5, usual: 41...50),
                                         temperature: R(value: 36.69, usual: 36.3...36.7))
        XCTAssertEqual(s, "You slept about as long as your usual. Your overnight readings were in your usual range.")
        XCTAssertEqual(OvernightChange.readingLine(restingHR: R(value: 55, usual: 53...57), hrv: none, temperature: none),
                       "Your resting heart rate was in your usual range.")
    }

    func testTooLittleHistorySaysNothing() {
        XCTAssertNil(OvernightChange.sentence(day: day, asleepMinutes: 452, nights: Array(nights.suffix(6)),
                                              restingHR: none, hrv: none, temperature: none))
        XCTAssertNil(OvernightChange.sentence(day: day, asleepMinutes: nil, nights: nights, restingHR: R(value: 55, usual: nil),
                                              hrv: R(value: nil, usual: 41...50), temperature: none))
        // A reading with a range still gets its sentence without a sleep usual.
        XCTAssertEqual(OvernightChange.sentence(day: day, asleepMinutes: 452, nights: [], restingHR: none,
                                                hrv: R(value: 49.5, usual: 41...50), temperature: none),
                       "Your HRV was on the higher side of your usual range.")
    }

    func testOnlyTheLast28CalendarDaysAndRealNightsCount() {
        let old = Self.nights(Array(repeating: 600, count: 20) + Array(repeating: 420, count: 28))
        XCTAssertEqual(OvernightChange.sleepLine(day: day, asleepMinutes: 420, nights: old),
                       "You slept about as long as your usual.")
        XCTAssertNil(OvernightChange.sleepLine(day: day, asleepMinutes: 420,
                                               nights: Self.nights([0, nil, 0, 420, 420, 420, 420, 420, 420])))
        XCTAssertEqual(OvernightChange.sleepLine(day: day, asleepMinutes: 434, nights: nights),
                       "You slept about as long as your usual.")
        XCTAssertEqual(OvernightChange.sleepLine(day: day, asleepMinutes: 435, nights: nights),
                       "You slept 15 minutes longer than your usual.")
        // The day itself and later days never count.
        let withToday = nights + [OvernightChange.Night(iso: day, asleepMinutes: 900),
                                  OvernightChange.Night(iso: "2026-11-30", asleepMinutes: 900)]
        XCTAssertEqual(OvernightChange.sleepLine(day: day, asleepMinutes: 452, nights: withToday),
                       "You slept 32 minutes longer than your usual.")
    }

    func testAGapNeverPullsInANightFrom29DaysBack() {
        // Six nights inside the 28 days, one 29 days back: still too few, whatever order they come in.
        let six = Array(nights.suffix(6))
        let day29 = OvernightChange.Night(iso: "2026-10-31", asleepMinutes: 420)
        XCTAssertNil(OvernightChange.sleepLine(day: day, asleepMinutes: 452, nights: [day29] + six))
        XCTAssertNil(OvernightChange.sleepLine(day: day, asleepMinutes: 452, nights: six + [day29]))
        // The same night one day later (28 days back) counts.
        let day28 = OvernightChange.Night(iso: "2026-11-01", asleepMinutes: 420)
        XCTAssertNotNil(OvernightChange.sleepLine(day: day, asleepMinutes: 452, nights: six + [day28]))
        XCTAssertNil(OvernightChange.sleepLine(day: "not a day", asleepMinutes: 452, nights: nights))
    }

    func testDurations() {
        XCTAssertEqual(OvernightChange.duration(32), "32 minutes")
        XCTAssertEqual(OvernightChange.duration(60), "1 hour")
        XCTAssertEqual(OvernightChange.duration(61), "1 hour 1 minute")
        XCTAssertEqual(OvernightChange.duration(130), "2 hours 10 minutes")
    }

    func testWordingStaysWellness() {
        let places: [R] = [R(value: 50, usual: 53...57), R(value: 53.2, usual: 53...57), R(value: 55, usual: 53...57),
                           R(value: 56.9, usual: 53...57), R(value: 60, usual: 53...57), none]
        for a in places { for b in places { for c in places {
            for asleep in [300, 420, 520] {
                guard let s = OvernightChange.sentence(day: day, asleepMinutes: asleep, nights: nights, restingHR: a, hrv: b,
                                                       temperature: c) else { continue }
                let lower = s.lowercased()
                for banned in ["normal", "diagnos", "treat", "healthy", "sick", "ill", "fever", "risk", "—"] {
                    XCTAssertFalse(lower.contains(banned), s)
                }
                XCTAssertTrue(s.hasSuffix("."), s)
            }
        } } }
    }
}
