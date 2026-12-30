// RingTime: naive wall-clock time, shared by every RingKit module.
// Source of truth: docs/PROTOCOL.md §4 (the ring keeps a naive wall clock) and the plan's package table:
// naive wall-clock minutes, a Gregorian calendar at secondsFromGMT 0, "YYYY-MM-DDTHH:MM", never Calendar.current.
//
// The ring has no time zone. Every timestamp in the database is a naive local wall time, stored as
// "YYYY-MM-DDTHH:MM" (Python's datetime.isoformat(timespec="minutes")). RingTime does its date arithmetic
// with plain integers (proleptic Gregorian calendar), so no result ever depends on the device's
// time zone, locale or calendar settings.
import Foundation

/// Gregorian calendar arithmetic with plain integers. Never `Calendar.current` for ring times.
public enum RingCalendar {
    /// The earliest and latest days RingTime represents. The same range as Python's `datetime`.
    public static let minYear = 1
    public static let maxYear = 9999

    static let minDayNumber = daysFromCivil(year: 1, month: 1, day: 1)          // -719162
    static let maxDayNumber = daysFromCivil(year: 9999, month: 12, day: 31)     // 2932896

    /// Whether `year` is a Gregorian leap year.
    public static func isLeapYear(_ year: Int) -> Bool {
        (year % 4 == 0 && year % 100 != 0) || year % 400 == 0
    }

    /// The number of days in `month` (1...12) of `year`, or 0 for a month outside 1...12.
    public static func daysInMonth(year: Int, month: Int) -> Int {
        switch month {
        case 1, 3, 5, 7, 8, 10, 12: return 31
        case 4, 6, 9, 11: return 30
        case 2: return isLeapYear(year) ? 29 : 28
        default: return 0
        }
    }

    // MARK: - Integer civil-date arithmetic (days since 1970-01-01, proleptic Gregorian)

    /// Days from 1970-01-01 to the given date. The inputs must already be valid.
    static func daysFromCivil(year: Int, month: Int, day: Int) -> Int {
        let y = month <= 2 ? year - 1 : year
        let era = floorDiv(y, 400)
        let yearOfEra = y - era * 400                                        // 0...399
        let shiftedMonth = month > 2 ? month - 3 : month + 9                 // March = 0
        let dayOfYear = (153 * shiftedMonth + 2) / 5 + day - 1               // 0...365
        let dayOfEra = yearOfEra * 365 + yearOfEra / 4 - yearOfEra / 100 + dayOfYear
        return era * 146_097 + dayOfEra - 719_468
    }

    /// The date `days` after 1970-01-01.
    static func civilFromDays(_ days: Int) -> (year: Int, month: Int, day: Int) {
        let z = days + 719_468
        let era = floorDiv(z, 146_097)
        let dayOfEra = z - era * 146_097                                     // 0...146096
        let yearOfEra = (dayOfEra - dayOfEra / 1460 + dayOfEra / 36524 - dayOfEra / 146_096) / 365
        let dayOfYear = dayOfEra - (365 * yearOfEra + yearOfEra / 4 - yearOfEra / 100)
        let shiftedMonth = (5 * dayOfYear + 2) / 153
        let day = dayOfYear - (153 * shiftedMonth + 2) / 5 + 1
        let month = shiftedMonth < 10 ? shiftedMonth + 3 : shiftedMonth - 9
        let year = yearOfEra + era * 400 + (month <= 2 ? 1 : 0)
        return (year, month, day)
    }

    /// Division rounding toward negative infinity.
    static func floorDiv(_ a: Int, _ b: Int) -> Int {
        let q = a / b
        return (a % b != 0 && (a < 0) != (b < 0)) ? q - 1 : q
    }

    /// The remainder that goes with `floorDiv`: always in 0..<b for a positive b.
    static func floorMod(_ a: Int, _ b: Int) -> Int {
        a - floorDiv(a, b) * b
    }
}

// MARK: - Strict ASCII parsing helpers

enum ISOText {
    /// The value of `count` ASCII digits starting at `start`, or nil if any byte is not a digit.
    static func digits(_ bytes: [UInt8], _ start: Int, _ count: Int) -> Int? {
        bytes.withUnsafeBufferPointer { digits($0, start, count) }
    }

    static func digits(_ bytes: UnsafeBufferPointer<UInt8>, _ start: Int, _ count: Int) -> Int? {
        guard start >= 0, count > 0, start + count <= bytes.count else { return nil }
        var value = 0
        for i in start..<(start + count) {
            let b = bytes[i]
            guard b >= 0x30, b <= 0x39 else { return nil }
            value = value * 10 + Int(b - 0x30)
        }
        return value
    }

    static func byte(_ bytes: [UInt8], _ index: Int, is expected: UInt8) -> Bool {
        index < bytes.count && bytes[index] == expected
    }

    static func byte(_ bytes: UnsafeBufferPointer<UInt8>, _ index: Int, is expected: UInt8) -> Bool {
        index < bytes.count && bytes[index] == expected
    }

    /// Runs `body` over the UTF-8 bytes of `text` without heap allocation for contiguous strings.
    static func withUTF8Bytes<R>(_ text: String, _ body: (UnsafeBufferPointer<UInt8>) -> R) -> R {
        if let result = text.utf8.withContiguousStorageIfAvailable(body) {
            return result
        }
        var copy = text
        return copy.withUTF8(body)
    }

    /// Zero-padded decimal text of a non-negative value.
    static func pad(_ value: Int, _ width: Int) -> String {
        let text = String(value)
        return text.count >= width ? text : String(repeating: "0", count: width - text.count) + text
    }
}
