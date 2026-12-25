// RingReport: plain daily numbers as a small, versioned JSON file and a CSV file, for a spreadsheet or an
// AI tool the person chooses. Source of truth: docs/EXPORT.md.
// The same days as the report for the doctor (`DoctorReport`), but never a name, a ring name or address,
// an identifier of any kind, or a raw reading: one row per day, fixed field names, at most 90 days.
import RingTime

public enum DataExport {
    /// The format's name and version, written at the top of the JSON file. A change that renames, removes or
    /// changes the meaning of a field gets a new version; a new field added at the end does not.
    public static let format = "raavu-daily-export"
    public static let version = 1
    /// The longest export: the longest report (90 days).
    public static let maxDays = 90
    /// Each file is refused above this size (a 90-day file is about 25 KB).
    public static let maxBytes = 256 * 1024

    public enum Problem: Error, Equatable {
        case tooManyDays(Int)
        case tooBig(Int)
    }

    /// One column: its field name, its unit and how it is read from a report day.
    public struct Field: Sendable {
        public let name: String
        public let unit: String?
        public let decimals: Int
        let metric: ReportMetric?
    }

    /// Every field, in file order. `date` is always first; a missing reading is null in JSON and empty in CSV,
    /// never zero.
    public static let fields: [Field] = [
        Field(name: "date", unit: nil, decimals: 0, metric: nil),
        Field(name: "bed_start", unit: nil, decimals: 0, metric: nil),
        Field(name: "bed_end", unit: nil, decimals: 0, metric: nil),
        Field(name: "time_in_bed_min", unit: "min", decimals: 0, metric: .sleep),
        Field(name: "resting_hr_bpm", unit: "beats/minute", decimals: 0, metric: .restingHR),
        Field(name: "hrv_ms", unit: "ms", decimals: 1, metric: .hrv),
        Field(name: "spo2_pct", unit: "%", decimals: 1, metric: .spo2),
        Field(name: "skin_temp_c", unit: "\u{00B0}C", decimals: 2, metric: .skinTemp),
        Field(name: "steps", unit: "steps/day", decimals: 0, metric: .steps),
    ]

    /// The lines at the top of the JSON file that say what the numbers are.
    public static let notes = [
        "Wellness estimates from a consumer smart ring, not medical measurements.",
        "One row per calendar day. Night values belong to the night that ended on that day.",
        "null means no reading that day; it never means zero.",
        "time_in_bed_min is the night from start to end, including time awake: the ring's sleep record, or the times the person corrected. Only nights of 3 to 16 hours are in it.",
    ]

    /// The text of one field on one day, or nil when there is no reading.
    static func text(_ field: Field, _ day: ReportDay) -> String? {
        switch field.name {
        case "date": return day.date.iso
        case "bed_start": return day.night?.start.iso
        case "bed_end": return day.night?.end.iso
        default:
            guard let metric = field.metric, let v = day.value(metric), v.isFinite else { return nil }
            // A body reading or time in bed of 0 or below is no reading (S6, D6): empty, never a zero. Steps of
            // 0 are a real count; below 0 they are not.
            if metric == .steps ? v < 0 : v <= 0 { return nil }
            return ReportFormat.number(v, decimals: field.decimals)
        }
    }

    static func checked(_ report: DoctorReport) throws -> [ReportDay] {
        guard report.days.count <= maxDays else { throw Problem.tooManyDays(report.days.count) }
        return report.days
    }

    static func capped(_ text: String) throws -> String {
        let size = text.utf8.count
        guard size <= maxBytes else { throw Problem.tooBig(size) }
        return text
    }

    /// The JSON file. The report's name, if one was typed for the doctor, is never written.
    public static func json(_ report: DoctorReport) throws -> String {
        let days = try checked(report)
        let units: [(String, JSONText)] = fields.compactMap { f in f.unit.map { (f.name, .string($0)) } }
        let rows: [JSONText] = days.map { day in
            .object(fields.map { f in
                guard let t = text(f, day) else { return (f.name, .null) }
                return (f.name, f.metric == nil ? .string(t) : .number(t))
            })
        }
        let doc: JSONText = .object([
            ("format", .string(format)),
            ("version", .number(String(version))),
            ("made", .string(report.made.iso)),
            ("first_day", .string(report.window.firstDay.iso)),
            ("last_day", .string(report.window.lastDay.iso)),
            ("notes", .array(notes.map { .string($0) })),
            ("units", .object(units)),
            ("days", .array(rows)),
        ])
        return try capped(doc.text())
    }

    /// The CSV file: a header of the field names, then one line per day, oldest first. No value needs quoting
    /// (dates, times and plain numbers only).
    public static func csv(_ report: DoctorReport) throws -> String {
        let days = try checked(report)
        var lines = [fields.map(\.name).joined(separator: ",")]
        for day in days {
            lines.append(fields.map { text($0, day) ?? "" }.joined(separator: ","))
        }
        return try capped(lines.joined(separator: "\n") + "\n")
    }

    /// "Ring data 2026-10-21 to 2026-11-19": the start of both file names.
    public static func fileStem(_ report: DoctorReport) -> String {
        "Ring data \(report.window.firstDay.iso) to \(report.window.lastDay.iso)"
    }
}
