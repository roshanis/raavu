// RingReportTests: a synthetic report. Made-up numbers from a fixed seed; never a real person's readings.
import RingReport
import RingTime

enum ReportSample {
    /// Synthetic days for `window`: most days have every reading, some have none, a few miss one kind,
    /// and the last 10 days have no SpO2 (so a gap and a part-empty chart show up).
    static func days(_ window: ReportWindow, seed: UInt64 = 7) -> [ReportDay] {
        var rng = seed &* 6364136223846793005 &+ 1442695040888963407
        func next() -> Double {   // 0 ..< 1, a plain linear congruential generator
            rng = rng &* 6364136223846793005 &+ 1442695040888963407
            return Double(rng >> 11) / Double(1 << 53)
        }
        let all = window.days
        return all.enumerated().map { index, day in
            let skip = next()
            if skip < 0.08 { return ReportDay(date: day) }   // ring off or not synced
            let bedtime = 22 * 60 + 40 + Int(next() * 80)       // 22:40 to 24:00
            let length = 6 * 60 + 20 + Int(next() * 110)        // 6 h 20 to 8 h 10
            let start = day.adding(days: -1)?.midnight.adding(minutes: bedtime)
            let end = start?.adding(minutes: length)
            let night = (start != nil && end != nil) ? ReportNight(start: start!, end: end!) : nil
            let drift = Double(index) / Double(max(all.count - 1, 1))
            let spo2: Double? = index >= all.count - 10 ? nil : 95 + next() * 3
            return ReportDay(
                date: day,
                night: next() < 0.06 ? nil : night,
                restingHR: (54 + next() * 6 + drift * 2).rounded(),
                hrv: 38 + next() * 16,
                spo2: spo2,
                skinTempC: next() < 0.05 ? nil : 33.2 + next() * 1.0,
                steps: Int(5200 + next() * 6500))
        }
    }

    /// A whole synthetic report made at 08:15 on `lastDay`.
    static func report(lastDay: RingDay, length: ReportLength, name: String? = "Sample Person",
                              seed: UInt64 = 7) -> DoctorReport {
        let window = ReportWindow(lastDay: lastDay, length: length)
        let made = lastDay.midnight.adding(minutes: 8 * 60 + 15) ?? lastDay.midnight
        return DoctorReport(window: window, made: made, name: name, days: days(window, seed: seed))
    }
}
