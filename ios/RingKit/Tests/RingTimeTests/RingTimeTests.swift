// RingTimeTests: naive wall-clock time, day arithmetic, ISO text and BCD.
// Source of truth: docs/PROTOCOL.md §4 and the plan's package table. Expected numbers were computed with
// Python's datetime/calendar (the Mac's code uses the same conventions). Synthetic dates only.
import Foundation
import XCTest
@testable import RingTime

final class RingDayTests: XCTestCase {
    func testKnownDays() {
        // (text, days since 1970-01-01, Python weekday)
        let known: [(String, Int, Int)] = [
            ("1970-01-01", 0, 3), ("2000-02-29", 11016, 1), ("2026-11-15", 20772, 6),
            ("0001-01-01", -719_162, 0), ("9999-12-31", 2_932_896, 4), ("1969-12-31", -1, 2),
            ("2100-03-01", 47541, 0),
        ]
        for (text, days, weekday) in known {
            let day = RingDay(iso: text)
            XCTAssertEqual(day?.daysSince1970, days, text)
            XCTAssertEqual(day?.weekday, weekday, text)
            XCTAssertEqual(day?.iso, text)
            XCTAssertEqual(RingDay(daysSince1970: days)?.iso, text)
        }
    }

    func testComponents() {
        let day = RingDay(year: 2024, month: 2, day: 29)!
        XCTAssertEqual(day.year, 2024)
        XCTAssertEqual(day.month, 2)
        XCTAssertEqual(day.day, 29)
        XCTAssertEqual(day.description, "2024-02-29")
        XCTAssertEqual(day.timegm, Int64(day.daysSince1970) * 86_400)
    }

    func testInvalidDates() {
        XCTAssertNil(RingDay(year: 2023, month: 2, day: 29))
        XCTAssertNil(RingDay(year: 1900, month: 2, day: 29))     // not a leap year
        XCTAssertNotNil(RingDay(year: 2000, month: 2, day: 29))  // a leap year
        XCTAssertNil(RingDay(year: 2026, month: 13, day: 1))
        XCTAssertNil(RingDay(year: 2026, month: 0, day: 1))
        XCTAssertNil(RingDay(year: 2026, month: 4, day: 31))
        XCTAssertNil(RingDay(year: 2026, month: 1, day: 0))
        XCTAssertNil(RingDay(year: 0, month: 1, day: 1))
        XCTAssertNil(RingDay(year: 10000, month: 1, day: 1))
        XCTAssertNil(RingDay(daysSince1970: -719_163))
        XCTAssertNil(RingDay(daysSince1970: 2_932_897))
    }

    func testStrictParsing() {
        for bad in ["", "2026-11-5", "2026-1-15", "26-11-15", "2026/11/15", "2026-11-15T00:00", " 2026-11-15",
                    "2026-11-15 ", "２０２６-11-15", "2026-+1-15", "2026-11--1", "abcd-ef-gh", "2026-02-30"] {
            XCTAssertNil(RingDay(iso: bad), bad)
        }
    }

    func testDayArithmetic() {
        let day = RingDay(iso: "2026-03-01")!
        XCTAssertEqual(day.adding(days: -1)?.iso, "2026-02-28")
        XCTAssertEqual(RingDay(iso: "2024-03-01")!.adding(days: -1)?.iso, "2024-02-29")
        XCTAssertEqual(RingDay(iso: "2026-12-31")!.adding(days: 1)?.iso, "2027-01-01")
        XCTAssertEqual(day.adding(days: 0), day)
        XCTAssertEqual(day.adding(days: 365)?.iso, "2027-03-01")
        XCTAssertEqual(RingDay(iso: "2027-03-01")!.days(since: day), 365)
        XCTAssertEqual(day.days(since: RingDay(iso: "2027-03-01")!), -365)
        XCTAssertNil(RingDay(iso: "9999-12-31")!.adding(days: 1))
        XCTAssertNil(RingDay(iso: "0001-01-01")!.adding(days: -1))
        XCTAssertNil(day.adding(days: Int.max))
        XCTAssertNil(day.adding(days: Int.min))
        XCTAssertTrue(day < day.adding(days: 1)!)
    }

    /// RingTime's own arithmetic against Foundation's calendar.
    func testMatchesTheGregorianUTCCalendar() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        var days = -25_567  // 1900-01-01
        while days <= 47_481 {  // 2099-12-31
            let date = Date(timeIntervalSince1970: TimeInterval(days) * 86_400)
            let parts = calendar.dateComponents([.year, .month, .day, .weekday], from: date)
            let day = RingDay(daysSince1970: days)!
            XCTAssertEqual(day.year, parts.year)
            XCTAssertEqual(day.month, parts.month)
            XCTAssertEqual(day.day, parts.day)
            // Calendar: Sunday = 1 ... Saturday = 7. Python: Monday = 0 ... Sunday = 6.
            XCTAssertEqual(day.weekday, (parts.weekday! + 5) % 7)
            days += 37
        }
    }

    func testRoundTripOverTheWholeRange() {
        var days = RingCalendar.minDayNumber
        while days <= RingCalendar.maxDayNumber {
            let day = RingDay(daysSince1970: days)!
            XCTAssertEqual(RingDay(year: day.year, month: day.month, day: day.day), day)
            XCTAssertEqual(RingDay(iso: day.iso), day)
            days += 997
        }
    }

    func testBCDDate() {
        XCTAssertEqual(RingDay(bcdYear: 0x26, month: 0x11, day: 0x15)?.iso, "2026-11-15")
        XCTAssertNil(RingDay(bcdYear: 0x2A, month: 0x11, day: 0x15))   // nibble above 9
        XCTAssertNil(RingDay(bcdYear: 0x26, month: 0x13, day: 0x15))   // month 13
        XCTAssertNil(RingDay(bcdYear: 0x26, month: 0x02, day: 0x30))   // February 30
        XCTAssertEqual(RingDay(iso: "2026-11-15")?.bcdBytes, [0x26, 0x11, 0x15])
        XCTAssertNil(RingDay(iso: "1999-12-31")?.bcdBytes)
        XCTAssertNil(RingDay(iso: "2100-01-01")?.bcdBytes)
    }

    func testCodable() throws {
        let day = RingDay(iso: "2026-11-15")!
        let data = try JSONEncoder().encode([day])
        XCTAssertEqual(String(decoding: data, as: UTF8.self), "[\"2026-11-15\"]")
        XCTAssertEqual(try JSONDecoder().decode([RingDay].self, from: data), [day])
        XCTAssertThrowsError(try JSONDecoder().decode([RingDay].self, from: Data("[\"2026-11-31\"]".utf8)))
    }
}

final class WallMinuteTests: XCTestCase {
    func testKnownMinute() {
        let m = WallMinute(iso: "2026-11-15T22:07")!
        XCTAssertEqual(m.minutesSince1970, 29_913_007)
        XCTAssertEqual(m.timegm, 1_794_780_420)
        XCTAssertEqual(m.ringDay.iso, "2026-11-15")
        XCTAssertEqual(m.hour, 22)
        XCTAssertEqual(m.minute, 7)
        XCTAssertEqual(m.minuteOfDay, 22 * 60 + 7)
        XCTAssertEqual(m.iso, "2026-11-15T22:07")
        XCTAssertEqual(m.description, "2026-11-15T22:07")
        XCTAssertEqual(WallMinute(year: 2026, month: 11, day: 15, hour: 22, minute: 7), m)
        XCTAssertEqual(WallMinute(day: m.ringDay, minuteOfDay: 1327), m)
    }

    func testBeforeTheEpoch() {
        let m = WallMinute(iso: "1969-12-31T23:59")!
        XCTAssertEqual(m.minutesSince1970, -1)
        XCTAssertEqual(m.ringDay.iso, "1969-12-31")
        XCTAssertEqual(m.minuteOfDay, 1439)
        XCTAssertEqual(WallMinute(minutesSince1970: -1)?.iso, "1969-12-31T23:59")
        XCTAssertEqual(WallMinute(iso: "0001-01-01T00:00")?.iso, "0001-01-01T00:00")
        XCTAssertEqual(WallMinute(iso: "9999-12-31T23:59")?.adding(minutes: 1), nil)
    }

    func testStrictParsing() {
        for bad in ["", "2026-11-15", "2026-11-15T22:07:00", "2026-11-15 22:07", "2026-11-15T24:00",
                    "2026-11-15T23:60", "2026-11-15T2:07", "2026-11-15t22:07", "2026-11-15T22:07Z",
                    "2026-11-31T22:07", "2026-11-15T22-07", "2026-11-15T+2:07"] {
            XCTAssertNil(WallMinute(iso: bad), bad)
        }
        XCTAssertNil(WallMinute(day: RingDay(iso: "2026-11-15")!, hour: 24, minute: 0))
        XCTAssertNil(WallMinute(day: RingDay(iso: "2026-11-15")!, hour: -1, minute: 0))
        XCTAssertNil(WallMinute(day: RingDay(iso: "2026-11-15")!, minuteOfDay: 1440))
        XCTAssertNil(WallMinute(day: RingDay(iso: "2026-11-15")!, minuteOfDay: -1))
    }

    func testArithmetic() {
        let m = WallMinute(iso: "2026-03-01T00:10")!
        XCTAssertEqual(m.adding(minutes: -11)?.iso, "2026-02-28T23:59")
        XCTAssertEqual(m.adding(minutes: 15 * 95)?.iso, "2026-03-01T23:55")
        XCTAssertEqual(m.adding(days: -7)?.iso, "2026-02-22T00:10")
        XCTAssertEqual(m.adding(days: 1)?.minutes(since: m), 1440)
        XCTAssertNil(m.adding(minutes: Int.max))
        XCTAssertNil(m.adding(days: Int.max / 100))
        XCTAssertEqual(RingDay(iso: "2026-03-01")!.midnight.iso, "2026-03-01T00:00")
        XCTAssertTrue(m.ringDay.midnight < m)
        // 15-minute activity slot k starts at 00:00 + 15k (PROTOCOL.md §6.1).
        XCTAssertEqual(RingDay(iso: "2026-03-01")!.midnight.adding(minutes: 15 * 95)?.iso, "2026-03-01T23:45")
    }

    func testInstantConversion() {
        // 2026-11-16T04:00:17Z is 22:00 the evening before at UTC-6.
        let instant = Date(timeIntervalSince1970: 1_794_801_617)
        XCTAssertEqual(WallMinute(instant: instant, secondsFromGMT: 0)?.iso, "2026-11-16T04:00")
        XCTAssertEqual(WallMinute(instant: instant, secondsFromGMT: -6 * 3600)?.iso, "2026-11-15T22:00")
        XCTAssertEqual(WallMinute(instant: instant, timeZone: TimeZone(secondsFromGMT: 19_800)!)?.iso,
                       "2026-11-16T09:30")
        let wall = WallMinute(iso: "2026-11-15T22:00")!
        XCTAssertEqual(wall.instant(secondsFromGMT: -6 * 3600).timeIntervalSince1970, 1_794_801_600)
        XCTAssertNil(WallMinute(instant: Date(timeIntervalSince1970: .infinity), secondsFromGMT: 0))
        XCTAssertNil(WallMinute(instant: Date(timeIntervalSince1970: .nan), secondsFromGMT: 0))
        // A fraction of a second before the epoch is still 1969-12-31T23:59.
        XCTAssertEqual(WallMinute(instant: Date(timeIntervalSince1970: -0.5), secondsFromGMT: 0)?.iso,
                       "1969-12-31T23:59")
    }

    func testCodable() throws {
        let m = WallMinute(iso: "2026-11-15T06:30")!
        let data = try JSONEncoder().encode([m])
        XCTAssertEqual(String(decoding: data, as: UTF8.self), "[\"2026-11-15T06:30\"]")
        XCTAssertEqual(try JSONDecoder().decode([WallMinute].self, from: data), [m])
        XCTAssertThrowsError(try JSONDecoder().decode([WallMinute].self, from: Data("[\"2026-11-15\"]".utf8)))
    }

    func testOrderMatchesTextOrder() {
        // Within 0001...9999 the text sorts like the value, which the database relies on.
        let texts = ["2025-12-31T23:59", "2026-01-01T00:00", "2026-01-01T00:01", "2026-01-10T09:00",
                     "2026-10-01T00:00"]
        let minutes = texts.map { WallMinute(iso: $0)! }
        XCTAssertEqual(minutes.sorted(), minutes)
        XCTAssertEqual(texts.sorted(), texts)
    }
}

final class WallSecondTests: XCTestCase {
    func testParseAndFormat() {
        XCTAssertEqual(WallSecond(iso: "2026-11-15T22:07:09")?.iso, "2026-11-15T22:07:09")
        XCTAssertEqual(WallSecond(iso: "2026-11-15T22:07")?.iso, "2026-11-15T22:07:00")
        XCTAssertEqual(WallSecond(iso: "2026-11-15T22:07:09")?.minute.iso, "2026-11-15T22:07")
        XCTAssertEqual(WallSecond(iso: "2026-11-15T22:07:09")?.second, 9)
        for bad in ["2026-11-15T22:07:60", "2026-11-15T22:07:5", "2026-11-15T22:07:09.5", "2026-11-15T22:07-09"] {
            XCTAssertNil(WallSecond(iso: bad), bad)
        }
        XCTAssertEqual(WallSecond(iso: "1969-12-31T23:59:59")?.secondsSince1970, -1)
        XCTAssertEqual(WallSecond(secondsSince1970: -1)?.second, 59)
    }

    func testSecondZeroOfAMinute() {
        // every minute, the first and the last of the range included, is a second at :00
        for text in ["0001-01-01T00:00", "1969-12-31T23:59", "1970-01-01T00:00", "2026-11-15T22:07", "9999-12-31T23:59"] {
            let minute = WallMinute(iso: text)!
            let second = WallSecond(minute: minute)
            XCTAssertEqual(second, WallSecond(minute: minute, second: 0), text)
            XCTAssertEqual(second.minute, minute, text)
            XCTAssertEqual(second.second, 0, text)
            XCTAssertEqual(second.iso, text + ":00", text)
            XCTAssertNotNil(WallSecond(secondsSince1970: second.secondsSince1970), text)
        }
    }

    func testBCDClock() {
        let s = WallSecond(iso: "2026-11-15T22:07:09")!
        XCTAssertEqual(s.bcdBytes, [0x26, 0x11, 0x15, 0x22, 0x07, 0x09])
        XCTAssertEqual(WallSecond(bcd: [0x26, 0x11, 0x15, 0x22, 0x07, 0x09]), s)
        XCTAssertNil(WallSecond(bcd: [0x26, 0x11, 0x15, 0x24, 0x00, 0x00]))   // hour 24
        XCTAssertNil(WallSecond(bcd: [0x26, 0x11, 0x15, 0x22, 0x0A, 0x00]))   // nibble above 9
        XCTAssertNil(WallSecond(bcd: [0x26, 0x11, 0x15, 0x22, 0x07]))         // too short
        XCTAssertNil(WallSecond(iso: "2100-01-01T00:00:00")?.bcdBytes)
    }

    func testInstant() {
        let instant = Date(timeIntervalSince1970: 1_794_801_617.9)
        let s = WallSecond(instant: instant, timeZone: TimeZone(secondsFromGMT: -6 * 3600)!)
        XCTAssertEqual(s?.iso, "2026-11-15T22:00:17")
        XCTAssertEqual(s?.instant(secondsFromGMT: -6 * 3600).timeIntervalSince1970, 1_794_801_617)
    }
}

final class BCDTests: XCTestCase {
    func testEveryByte() {
        for byte in 0...255 {
            let b = UInt8(byte)
            let high = byte >> 4, low = byte & 0x0F
            if high <= 9 && low <= 9 {
                XCTAssertEqual(BCD.decode(b), high * 10 + low)
                XCTAssertEqual(BCD.encode(high * 10 + low), b)
                XCTAssertTrue(BCD.isValid(b))
            } else {
                XCTAssertNil(BCD.decode(b))
                XCTAssertFalse(BCD.isValid(b))
            }
        }
        XCTAssertNil(BCD.encode(-1))
        XCTAssertNil(BCD.encode(100))
        XCTAssertEqual(BCD.encode(59), 0x59)
    }
}

final class CalendarRuleTests: XCTestCase {
    func testLeapYearsAndMonthLengths() {
        XCTAssertTrue(RingCalendar.isLeapYear(2024))
        XCTAssertTrue(RingCalendar.isLeapYear(2000))
        XCTAssertFalse(RingCalendar.isLeapYear(2100))
        XCTAssertFalse(RingCalendar.isLeapYear(2026))
        XCTAssertEqual((1...12).map { RingCalendar.daysInMonth(year: 2026, month: $0) },
                       [31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31])
        XCTAssertEqual(RingCalendar.daysInMonth(year: 2026, month: 13), 0)
    }

    func testFloorDivision() {
        XCTAssertEqual(RingCalendar.floorDiv(-1, 1440), -1)
        XCTAssertEqual(RingCalendar.floorMod(-1, 1440), 1439)
        XCTAssertEqual(RingCalendar.floorDiv(1440, 1440), 1)
        XCTAssertEqual(RingCalendar.floorMod(0, 7), 0)
        XCTAssertEqual(RingCalendar.floorDiv(-1440, 1440), -1)
    }

    /// PR 162, Codex: the age of a battery reading must not include the phone's UTC offset. A reading at
    /// 10:00 on the wall clock, looked at when the wall clock says 22:00, is 720 minutes old everywhere.
    func testAgeOfAWallMinuteIsTheSameInEveryTimeZone() throws {
        let reading = try XCTUnwrap(WallMinute(iso: "2026-12-15T10:00"))
        var gmt = Calendar(identifier: .gregorian)
        for name in ["UTC", "Australia/Brisbane", "America/Chicago"] {
            let zone = try XCTUnwrap(TimeZone(identifier: name))
            gmt.timeZone = zone
            // The instant at which this zone's wall clock reads 2026-12-15 22:00.
            let now = try XCTUnwrap(gmt.date(from: DateComponents(year: 2026, month: 12, day: 15, hour: 22)))
            XCTAssertEqual(reading.age(at: now, timeZone: zone), 720, name)
            // A reading later than now is negative, for the caller to refuse.
            let early = try XCTUnwrap(gmt.date(from: DateComponents(year: 2026, month: 12, day: 15, hour: 9, minute: 30)))
            XCTAssertEqual(reading.age(at: early, timeZone: zone), -30, name)
        }
    }
}
