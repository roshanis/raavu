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

    func testTheMorningNoteSaysWhoseTimesTheyAre() throws {
        let history = try RingHistory.inMemory()
        try history.database.upsertSleep([couch])
        func note() throws -> String { try history.report(for: day).noteText }
        XCTAssertTrue(try note().hasPrefix("Your ring's sleep record last night was "))
        history.sleepTimes[day] = SleepCorrection(start: m("2026-11-01T23:00"))
        XCTAssertTrue(try note().hasPrefix("By the times you corrected, last night was 8h 00m, from 23:00 to 07:00."))
        XCTAssertEqual(try history.reports(through: day, count: 2).last?.noteText, try note())
        history.sleepTimes[day] = SleepCorrection(end: m("2026-11-01T23:30"))
        XCTAssertTrue(try note().hasPrefix("By the times you corrected, last night was only a short stretch (21:00 to 23:30)."))
        // Chosen for another night: the ring's own times are shown.
        history.sleepTimes[day] = SleepCorrection(start: m("2026-11-02T08:00"))
        XCTAssertTrue(try note().hasPrefix("Your ring's sleep record last night was "))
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

    /// The sheet was open while a sync brought another block for the day: midnight, chosen on 22:00 to 01:00, is before it.
    func testATimeChosenForAnotherNightIsRefused() {
        func night(_ start: String, _ end: String) -> RingStore.SleepSession {
            let minutes = m(end).minutes(since: m(start))
            return RingStore.SleepSession(start: m(start), end: m(end),
                                          stages: [RingStore.SleepStage(start: m(start), stage: "light", minutes: minutes)])
        }
        let midnight = SleepCorrection(start: m("2026-11-02T00:00"))
        XCTAssertTrue(midnight.isInside(night("2026-11-01T22:00", "2026-11-02T01:00")))
        XCTAssertTrue(midnight.isInside(night("2026-11-01T22:00", "2026-11-02T03:00")), "the same night, longer")
        XCTAssertTrue(midnight.fits(night("2026-11-02T02:00", "2026-11-02T06:00")))
        XCTAssertFalse(midnight.isInside(night("2026-11-02T02:00", "2026-11-02T06:00")))
        XCTAssertFalse(SleepCorrection(end: m("2026-11-02T06:30")).isInside(night("2026-11-02T02:00", "2026-11-02T06:00")))
    }

    /// Stage codes the ring sends that the app doesn't know are no sleep: a night of only those has no score, and Apple
    /// Health would lose it.
    func testACutLeavesSomeSleep() {
        let night = RingStore.SleepSession(start: m("2026-11-01T22:00"), end: m("2026-11-02T01:30"), stages: [
            RingStore.SleepStage(start: m("2026-11-01T22:00"), stage: "light", minutes: 120),
            RingStore.SleepStage(start: m("2026-11-02T00:00"), stage: "0x07", minutes: 90),
        ])
        let late = SleepCorrection(start: m("2026-11-02T00:00"))
        XCTAssertEqual(late.applied(to: night), night)
        XCTAssertFalse(late.fits(night))
        XCTAssertTrue(SleepCorrection(end: m("2026-11-02T00:00")).fits(night))
    }

    /// The sheet's choices: what is offered, what fits, and which sides become a correction.
    func testTheSheet() throws {
        let history = try RingHistory.inMemory()
        XCTAssertNil(try history.sleepTimeChoices(for: day))
        try history.database.upsertSleep([couch])
        let plain = try XCTUnwrap(try history.sleepTimeChoices(for: day))
        XCTAssertFalse(plain.corrected)
        XCTAssertEqual(plain.correction(start: couch.start, end: couch.end), SleepCorrection())
        XCTAssertEqual(plain.correction(start: m("2026-11-01T23:00"), end: couch.end), SleepCorrection(start: m("2026-11-01T23:00")))
        XCTAssertTrue(plain.fits(start: m("2026-11-02T05:30"), end: m("2026-11-02T06:30")))
        XCTAssertFalse(plain.fits(start: m("2026-11-02T05:30"), end: m("2026-11-02T05:30")))
        XCTAssertTrue(plain.isShort(start: m("2026-11-02T05:30"), end: m("2026-11-02T06:30")))
        XCTAssertFalse(plain.isShort(start: m("2026-11-01T23:00"), end: m("2026-11-02T02:00")))

        // In the middle of a stage since a later sync: still on offer. One that doesn't fit any more can still be taken back.
        history.sleepTimes[day] = SleepCorrection(start: m("2026-11-02T00:00"))
        XCTAssertTrue(try XCTUnwrap(try history.sleepTimeChoices(for: day)).starts.contains(m("2026-11-02T00:00")))
        history.sleepTimes[day] = SleepCorrection(start: m("2026-11-02T06:45"))
        let masked = try XCTUnwrap(try history.sleepTimeChoices(for: day))
        XCTAssertEqual([masked.start, masked.end], [couch.start, couch.end])
        XCTAssertTrue(masked.corrected)
    }

    /// A day's scores read earlier nights too, so a change there is not a newer sync either, and taking it back is one more.
    func testTheStampChangesWithEveryNightTheScoresRead() throws {
        let history = try RingHistory.inMemory()
        func stamp() -> String? { history.correctionStamp(for: day) }
        XCTAssertNil(stamp())
        history.sleepTimes[day.adding(days: -1)!] = SleepCorrection(start: m("2026-10-31T23:00"))
        let first = stamp()
        XCTAssertEqual(first, "2026-11-01 2026-10-31T23:00/")
        history.sleepTimes[day] = SleepCorrection(end: m("2026-11-02T06:30"))
        XCTAssertNotEqual(stamp(), first)
        history.sleepTimes[day] = nil
        XCTAssertEqual(stamp(), first)
        history.sleepTimes[day.adding(days: -1)!] = nil
        history.sleepTimes[day.adding(days: 1)!] = SleepCorrection(start: m("2026-11-02T23:00"))
        history.sleepTimes[day.adding(days: -60)!] = SleepCorrection(start: m("2026-09-02T23:00"))
        XCTAssertNil(stamp(), "a later night, or one too long ago, is in none of this day's scores")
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
    }

    /// One field that makes no sense counts as a damaged file: its bytes are kept when new times are saved, and never written over.
    func testADamagedFileIsKept() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("sleep-times-\(UUID().uuidString).json")
        let copies = ["damaged", "damaged-2"].map { url.appendingPathExtension($0) }
        defer { for file in copies + [url] { try? FileManager.default.removeItem(at: file) } }
        func file(_ nights: String) -> String { #"{"kind":"raavu-sleep-times","nights":{\#(nights)},"schema":1}"# }
        var times = SleepTimes()
        times[day] = SleepCorrection(start: m("2026-11-01T23:00"))
        for bad in ["", "{}", #"{"kind":"raavu-sleep-times","schema":2,"nights":{}}"#,
                    file(#""2026-11-02":{"start":"23 o'clock","end":"2026-11-02T06:30"}"#), file(#""today":{"end":"2026-11-02T06:30"}"#),
                    file(#""2026-11-02":{}"#)] {
            try Data(bad.utf8).write(to: url)
            XCTAssertThrowsError(try SleepTimes.read(url), bad) { XCTAssertEqual($0 as? SleepTimes.FileError, .damaged(Data(bad.utf8))) }
        }
        try times.write(to: url, keeping: Data("old".utf8))
        try times.write(to: url, keeping: Data("old".utf8))
        XCTAssertFalse(FileManager.default.fileExists(atPath: copies[1].path), "the same bytes are kept once")
        try times.write(to: url, keeping: Data("older".utf8))
        XCTAssertEqual(try copies.map { try String(contentsOf: $0, encoding: .utf8) }, ["old", "older"])
        XCTAssertEqual(try SleepTimes.read(url), times)
        // There, but it can't be read: nobody may write over it.
        try FileManager.default.removeItem(at: url)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        XCTAssertThrowsError(try SleepTimes.read(url)) { XCTAssertEqual($0 as? SleepTimes.FileError, .notReadable) }
    }
}
