// RingKitTests: corrected sleep times reach every read of a night, and no stored row changes.
// Source of truth: SleepTimes.swift. Synthetic rows only.
import XCTest
import RingKit

final class SleepTimesTests: XCTestCase {
    private func m(_ text: String) -> WallMinute { WallMinute(iso: text)! }
    private let day = RingDay(iso: "2026-11-02")!

    /// Two hours on the couch read as light sleep, then a real night.
    private var couch: RingStore.SleepSession {
        RingStore.SleepSession(start: m("2026-11-01T21:00"), end: m("2026-11-02T07:00"), stages: [
            RingStore.SleepStage(start: m("2026-11-01T21:00"), stage: "light", minutes: 90),
            RingStore.SleepStage(start: m("2026-11-01T22:30"), stage: "awake", minutes: 30),
            RingStore.SleepStage(start: m("2026-11-01T23:00"), stage: "deep", minutes: 120),
            RingStore.SleepStage(start: m("2026-11-02T01:00"), stage: "light", minutes: 270),
            RingStore.SleepStage(start: m("2026-11-02T05:30"), stage: "rem", minutes: 60),
            RingStore.SleepStage(start: m("2026-11-02T06:30"), stage: "awake", minutes: 30),
        ])
    }

    func testEveryReadGetsTheCorrectedNightAndTheRowsStay() throws {
        let history = try RingHistory.inMemory()
        try history.database.upsertSleep([couch])
        let before = try history.metrics(for: day)
        history.sleepTimes[day] = SleepCorrection(start: m("2026-11-01T23:00"), end: m("2026-11-02T06:30"))

        let night = try XCTUnwrap(try history.sleepRecord(for: day))
        XCTAssertEqual([night.start.iso, night.end.iso], ["2026-11-01T23:00", "2026-11-02T06:30"])
        XCTAssertEqual(night.stages.map(\.stage), ["deep", "light", "rem"])
        XCTAssertEqual(try history.metrics(for: day).sleep, night)
        XCTAssertEqual(try history.report(for: day).scores.metrics.sleep, night)
        XCTAssertEqual(try history.dashboardDay(for: day).night, night)
        XCTAssertEqual(try history.dashboardDays(through: day, count: 2).last?.night, night)
        XCTAssertEqual(try history.healthRows(window: day...day).nights[day]?.start, night.start)
        XCTAssertEqual(try history.healthRows(window: day...day).nights[day]?.stages.count, 3)

        XCTAssertEqual(try history.recordedNight(for: day), couch)
        XCTAssertEqual(try history.database.sleepForDay(day), couch)
        history.sleepTimes[day] = nil
        XCTAssertEqual(try history.metrics(for: day), before)
    }

    /// Sleep debt and regularity read the nights themselves.
    func testSleepDebtUsesTheCorrectedNights() throws {
        let history = try RingHistory.inMemory()
        for back in 0..<8 {
            let d = day.adding(days: -back)!
            let start = d.adding(days: -1)!.midnight.adding(minutes: 22 * 60)!
            try history.database.upsertSleep([RingStore.SleepSession(start: start, end: start.adding(minutes: 540)!, stages: [
                RingStore.SleepStage(start: start, stage: "light", minutes: 540)])])
        }
        let before = try history.sleepBalance(for: day, ownNeed: 480).debtMinutes
        for back in 0..<7 {
            let d = day.adding(days: -back)!
            history.sleepTimes[d] = SleepCorrection(start: d.midnight)
        }
        let after = try history.sleepBalance(for: day, ownNeed: 480).debtMinutes
        XCTAssertGreaterThan(try XCTUnwrap(after), try XCTUnwrap(before))
    }

    func testACorrectionOnlyCuts() {
        func cut(_ start: String?, _ end: String?) -> RingStore.SleepSession {
            SleepCorrection(start: start.map(m), end: end.map(m)).applied(to: couch)
        }
        XCTAssertEqual(cut("2026-11-01T20:00", "2026-11-02T08:00"), couch, "never longer than the ring's night")
        XCTAssertEqual(cut("2026-11-02T06:30", nil), couch, "almost nothing would be left")
        XCTAssertEqual(cut("2026-11-03T01:00", nil), couch, "another night")
        // In the middle of a stage, after a later sync moved the stages.
        let middle = cut("2026-11-02T00:00", nil)
        XCTAssertEqual(middle.stages.first, RingStore.SleepStage(start: m("2026-11-02T00:00"), stage: "deep", minutes: 60))
        XCTAssertEqual(middle.end, couch.end)
        // Only the start was corrected, so a lie-in that a later sync adds still counts.
        var longer = couch
        longer.end = m("2026-11-02T08:00")
        XCTAssertEqual(SleepCorrection(start: m("2026-11-01T23:00")).applied(to: longer).end, longer.end)
    }

    func testTheTimesOnOffer() {
        let c = SleepCorrection.choices(for: couch)
        XCTAssertEqual(c.starts.map(\.iso), ["2026-11-01T21:00", "2026-11-01T22:30", "2026-11-01T23:00", "2026-11-02T01:00", "2026-11-02T05:30"])
        XCTAssertEqual(c.ends.map(\.iso), ["2026-11-02T01:00", "2026-11-02T05:30", "2026-11-02T06:30", "2026-11-02T07:00"])
    }

    func testTheFile() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("sleep-times-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        XCTAssertEqual(try SleepTimes.read(url), SleepTimes())
        var times = SleepTimes()
        times[day] = SleepCorrection(start: m("2026-11-01T23:00"))
        times[day.adding(days: 1)!] = SleepCorrection()
        XCTAssertEqual(times.nights.count, 1, "a correction of nothing is none")
        try times.write(to: url)
        XCTAssertEqual(try SleepTimes.read(url), times)
        for bad in ["", "{}", #"{"kind":"raavu-sleep-times","schema":2,"nights":{}}"#] {
            try Data(bad.utf8).write(to: url)
            XCTAssertThrowsError(try SleepTimes.read(url), bad)
        }
    }
}
