// RingReport: every day since the first one as one CSV file that any spreadsheet opens, with the meaning of every
// column written in the file itself. Source of truth: docs/EXPORT.md ("All your days in one file").
// One row per calendar day, the numbers the app shows for that day. Never a name, a ring name or address, or an
// identifier. The single readings through the day are not in it; those are in the phone's own backups.
import RingScores
import RingTime

/// One day of the file: the day's numbers, and what the person tapped for it.
public struct AllDaysRow: Equatable, Sendable {
    public var numbers: ReportDay
    /// Minutes per sleep stage in the night that ended on this day ("light", "deep", "rem", "awake").
    public var stages: [String: Int]
    public var stress: Double?
    public var distanceM: Int?
    public var activeHours: Int?
    public var sleep: Int?
    public var readiness: Int?
    public var activity: Int?
    public var tags: [String]
    public var felt: String?
    /// How much or how late, for a tag that an experiment asked about: "Alcohol: 2".
    public var tagAmounts: [String]

    public init(numbers: ReportDay, stages: [String: Int] = [:], stress: Double? = nil, distanceM: Int? = nil,
                activeHours: Int? = nil, sleep: Int? = nil, readiness: Int? = nil, activity: Int? = nil,
                tags: [String] = [], felt: String? = nil, tagAmounts: [String] = []) {
        self.numbers = numbers
        self.stages = stages
        self.stress = stress
        self.distanceM = distanceM
        self.activeHours = activeHours
        self.sleep = sleep
        self.readiness = readiness
        self.activity = activity
        self.tags = tags
        self.felt = felt
        self.tagAmounts = tagAmounts
    }

    /// The row of a day the dashboard has; a day without any reading is `AllDaysRow(numbers: ReportDay(date:))`.
    public init(_ day: DashboardDay) {
        let m = day.scores.metrics
        self.init(numbers: ReportDay(m),
                  stages: Dictionary(day.stageTotals.map { ($0.stage, $0.minutes) }, uniquingKeysWith: +),
                  stress: m.stressDay, distanceM: m.distanceM, activeHours: m.activeHours,
                  sleep: day.scores.sleep.score, readiness: day.scores.readiness.score, activity: day.scores.activity.score)
    }
}

public enum AllDaysExport {
    /// The layout's version, written at the end of the file. New columns only ever go at the end of a row, and no column
    /// is renamed, removed or given another meaning, so whatever reads an old file reads a new one (docs/EXPORT.md).
    public static let version = 1

    struct Column {
        let name: String
        /// What it is, with its unit, as written at the end of the file.
        let meaning: String
        let text: (AllDaysRow) -> String?
    }

    static let columns: [Column] = [
        Column(name: "date", meaning: "The day. A night belongs to the day it ended on.") { $0.numbers.date.iso },
        Column(name: "bed_start", meaning: "When the night began, local time: the ring's sleep record, or the time you corrected.") { $0.numbers.night?.start.iso.replacingT },
        Column(name: "bed_end", meaning: "When it ended.") { $0.numbers.night?.end.iso.replacingT },
        Column(name: "time_in_bed_min", meaning: "Minutes from bed_start to bed_end, time awake included.") { report(.sleep, 0, $0) },
        Column(name: "asleep_min", meaning: "Minutes asleep: light, deep and REM together.") { row in
            let minutes = ["light", "deep", "rem"].compactMap { stage($0, row) }.reduce(0, +)
            return minutes > 0 ? String(minutes) : nil
        },
        Column(name: "light_min", meaning: "Minutes of light sleep, as the ring estimates it.") { stage("light", $0).map { String($0) } },
        Column(name: "deep_min", meaning: "Minutes of deep sleep, as the ring estimates it.") { stage("deep", $0).map { String($0) } },
        Column(name: "rem_min", meaning: "Minutes of REM sleep, as the ring estimates it.") { stage("rem", $0).map { String($0) } },
        Column(name: "awake_min", meaning: "Minutes awake during the sleep record.") { stage("awake", $0).map { String($0) } },
        Column(name: "resting_hr_bpm", meaning: "Resting heart rate of the night, beats per minute.") { report(.restingHR, 0, $0) },
        Column(name: "hrv_ms", meaning: "Heart rate variability of the night, milliseconds.") { report(.hrv, 1, $0) },
        Column(name: "spo2_pct", meaning: "Blood oxygen of the night, percent.") { report(.spo2, 1, $0) },
        Column(name: "skin_temp_c", meaning: "Skin temperature of the night, degrees Celsius.") { report(.skinTemp, 2, $0) },
        Column(name: "stress", meaning: "The ring's own stress value over the day, 1 to 100.") { row in
            row.stress.flatMap { $0.isFinite && $0 > 0 ? ReportFormat.number($0, decimals: 0) : nil }
        },
        Column(name: "steps", meaning: "Steps from midnight to midnight.") { report(.steps, 0, $0) },
        Column(name: "distance_m", meaning: "Distance walked, in metres, as the ring estimates it.") { count($0.distanceM) },
        Column(name: "active_hours", meaning: "Hours of the day with at least 250 steps.") { count($0.activeHours) },
        Column(name: "sleep_score", meaning: "Raavu's Sleep score, 0 to 100.") { count($0.sleep) },
        Column(name: "readiness_score", meaning: "Raavu's Readiness score, 0 to 100.") { count($0.readiness) },
        Column(name: "activity_score", meaning: "Raavu's Activity score, 0 to 100.") { count($0.activity) },
        Column(name: "tags", meaning: "The Daily tags you tapped for the day, with ; between them, or Nothing to tag when you tapped that.") {
            $0.tags.isEmpty ? nil : $0.tags.joined(separator: "; ")
        },
        Column(name: "felt", meaning: "Your answer to the Morning check-in.") { $0.felt },
        Column(name: "tag_amounts", meaning: "How much or how late, for a tag that a personal experiment asked about, or No when it did not happen.") {
            $0.tagAmounts.isEmpty ? nil : $0.tagAmounts.joined(separator: "; ")
        },
    ]

    /// A night's numbers go with its sleep record: no stages for a record that is left out (`ReportNight.validMinutes`).
    private static func stage(_ name: String, _ row: AllDaysRow) -> Int? {
        guard row.numbers.night != nil, let minutes = row.stages[name], minutes >= 0 else { return nil }
        return minutes
    }

    private static func count(_ value: Int?) -> String? { value.flatMap { $0 >= 0 ? String($0) : nil } }

    /// The same rounding and the same "no reading" as the export of the report's days (`DataExport`).
    private static func report(_ metric: ReportMetric, _ decimals: Int, _ row: AllDaysRow) -> String? {
        guard let v = row.numbers.value(metric), v.isFinite, metric == .steps ? v >= 0 : v > 0 else { return nil }
        return ReportFormat.number(v, decimals: decimals)
    }

    /// The lines after the days: what the file is and what each column means.
    static func readme(made: WallMinute, first: RingDay, last: RingDay) -> [String] {
        ["About this file",
         "Every day from \(first.iso) to \(last.iso), one row each. Made by Raavu on this phone on \(made.iso.replacingT).",
         "An empty cell means that there is no reading or no score for that day. It never means zero.",
         "A night under 3 hours or over 16 hours has no sleep times and no minutes here. Its other readings and its scores are there.",
         "The last day may not have been over yet, so its steps, distance, active hours and Activity score can be low.",
         "These are wellness estimates from a consumer ring, not medical measurements.",
         "The scores are worked out from the readings each time, so a newer Raavu can give an earlier day another score.",
         "Your ring's single readings through the day are in Raavu's backups (ring.db, an SQLite database). What you dreamt is not in this file.",
         "File layout \(version). Later files keep these columns, with the same names and meanings, and only add new ones at the end.",
         "What the columns mean"]
    }

    /// The whole file: the column names, a row per day (oldest first), an empty line, then the explanation. The names come
    /// first so that a spreadsheet can sort and chart the days at once; a program reads up to the empty line.
    public static func csv(_ rows: [AllDaysRow], made: WallMinute) -> String? {
        guard let first = rows.first?.numbers.date, let last = rows.last?.numbers.date else { return nil }
        var lines = [columns.map(\.name).joined(separator: ",")]
        lines += rows.map { row in columns.map { cell($0.text(row) ?? "") }.joined(separator: ",") }
        lines.append("")
        lines += readme(made: made, first: first, last: last).map(cell)
        lines += columns.map { cell($0.name) + "," + cell($0.meaning) }
        return lines.joined(separator: "\r\n") + "\r\n"
    }

    /// One cell: quoted when it has to be, and never something a spreadsheet would run as a formula. By Unicode scalar,
    /// as the programs that read it do: a comma with an accent after it is one `Character`, and still a comma.
    static func cell(_ text: String) -> String {
        var t = text.unicodeScalars
        if let c = t.first, "=+-@\t\r".unicodeScalars.contains(c) { t.insert("'", at: t.startIndex) }
        guard t.contains(where: { ",\"\n\r".unicodeScalars.contains($0) }) else { return String(t) }
        var out = "\"".unicodeScalars
        for c in t { out.append(contentsOf: c == "\"" ? [c, c] : [c]) }
        out.append("\"")
        return String(out)
    }

    /// "Raavu all days to 2026-12-24.csv".
    public static func fileName(last: RingDay) -> String { "Raavu all days to \(last.iso).csv" }
}

private extension String {
    /// "2026-12-24T08:15" as "2026-12-24 08:15", which spreadsheets read as a time. With the "T" it stays text in Excel.
    var replacingT: String { split(separator: "T").joined(separator: " ") }
}
