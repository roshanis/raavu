import Foundation
import XCTest
@testable import RingDiaryCore

final class ScoreRevisionHistoryTests: XCTestCase {
    func testSleepScoreRevisionRecordsPreviousAndUpdatedWithPlainExplanation() throws {
        var log = ScoreRevisionLog()
        let morning = ScoreRevisionSnapshot(
            day: "2026-11-18",
            sleepScore: 76,
            readinessScore: 81,
            asleepMinutes: 392,
            remMinutes: 58,
            deepMinutes: 70,
            inBedMinutes: 420,
            recordedAt: "07:35"
        )
        let first = log.record(morning)
        XCTAssertNil(first.revision)
        XCTAssertTrue(first.changed)

        // Identical reload does not emit a revision or rewrite disk
        let repeatSame = log.record(morning)
        XCTAssertNil(repeatSame.revision)
        XCTAssertFalse(repeatSame.changed)

        // Later sync adds 42 min sleep and 14 min REM -> Sleep jumps 76 -> 84
        let later = ScoreRevisionSnapshot(
            day: "2026-11-18",
            sleepScore: 84,
            readinessScore: 81,
            asleepMinutes: 434,
            remMinutes: 72,
            deepMinutes: 70,
            inBedMinutes: 465,
            recordedAt: "09:14"
        )
        let second = log.record(later)
        let rev = try XCTUnwrap(second.revision)
        XCTAssertTrue(second.changed)
        XCTAssertEqual(rev.sleepDelta, 8)
        XCTAssertNil(rev.readinessDelta)
        XCTAssertEqual(rev.asleepDeltaMinutes, 42)
        XCTAssertEqual(rev.remDeltaMinutes, 14)
        XCTAssertEqual(rev.headline, "Sleep score changed from 76 to 84")
        XCTAssertTrue(rev.reasonLine.contains("Updated at 09:14"), rev.reasonLine)
        XCTAssertTrue(rev.reasonLine.contains("added 42\u{00A0}m of sleep"), rev.reasonLine)
        XCTAssertTrue(rev.reasonLine.contains("+14\u{00A0}m REM"), rev.reasonLine)
        XCTAssertFalse(rev.reasonLine.contains("\u{2014}"))
        XCTAssertEqual(rev.rows.map(\.label), ["Total sleep", "REM", "Deep", "Sleep score", "Readiness score"])
        XCTAssertEqual(log.revision(for: "2026-11-18"), rev)
    }

    func testFileRoundTripAndDamagedPreservationAndPruning() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let file = dir.appendingPathComponent(ScoreRevisionFile.name)
        var log = ScoreRevisionLog()
        // Old day (> 14 days before 2026-11-20) should prune out when newer day is recorded
        log.record(ScoreRevisionSnapshot(day: "2026-11-01", sleepScore: 70, readinessScore: 75,
                                         asleepMinutes: 360, remMinutes: 50, deepMinutes: 60, inBedMinutes: 390, recordedAt: "07:10"))
        log.record(ScoreRevisionSnapshot(day: "2026-11-20", sleepScore: 80, readinessScore: 82,
                                         asleepMinutes: 420, remMinutes: 80, deepMinutes: 75, inBedMinutes: 450, recordedAt: "07:20"))
        XCTAssertNil(log.latest["2026-11-01"])
        XCTAssertNotNil(log.latest["2026-11-20"])

        try ScoreRevisionFile.save(log, to: file, was: .none)
        XCTAssertEqual(ScoreRevisionFile.read(file), .log(log))

        let bad = Data("broken".utf8)
        try bad.write(to: file)
        let damaged = ScoreRevisionFile.read(file)
        XCTAssertEqual(damaged, .damaged(bad))
        try ScoreRevisionFile.save(ScoreRevisionLog(), to: file, was: damaged)
        XCTAssertEqual(try Data(contentsOf: ScoreRevisionFile.damagedCopyURL(for: file)), bad)
    }

    func testSmartNudgePolicyCoversEveningBatteryAndFiveDaySyncOverdue() {
        // 20:00 (1200 min), wake 07:30 (450 min) -> 11.5h to wake + 6h buffer = 17.5h needed
        let eveningLow = SmartNudgePolicy.evaluate(
            nowMinute: 20 * 60,
            wakeMinute: 7 * 60 + 30,
            batteryPercent: 18,
            isCharging: false,
            hoursLeft: 12.0,
            daysSinceLastSync: 1
        )
        XCTAssertEqual(eveningLow.map(\.kind), [.chargeBeforeBed])
        XCTAssertTrue(eveningLow[0].message.contains("18%"))
        XCTAssertTrue(eveningLow[0].message.contains("20\u{00A0}m"))
        XCTAssertFalse(eveningLow[0].message.contains("\u{2014}"))

        // Morning 09:00 with 18% -> no evening nudge; charging at 20:00 -> no evening nudge
        XCTAssertTrue(SmartNudgePolicy.evaluate(nowMinute: 9 * 60, wakeMinute: 450, batteryPercent: 18, isCharging: false).isEmpty)
        XCTAssertTrue(SmartNudgePolicy.evaluate(nowMinute: 20 * 60, wakeMinute: 450, batteryPercent: 18, isCharging: true).isEmpty)

        // Projected depletion before tomorrow afternoon even at 30% triggers evening nudge
        let projShort = SmartNudgePolicy.evaluate(
            nowMinute: 20 * 60,
            wakeMinute: 450,
            batteryPercent: 30,
            isCharging: false,
            hoursLeft: 10.0,
            daysSinceLastSync: 5
        )
        XCTAssertEqual(projShort.map(\.kind), [.syncOverdue, .chargeBeforeBed])
        XCTAssertTrue(projShort[0].message.contains("5 days"))
    }
}

final class ScoreRevisionBuildTests: XCTestCase {
    private func snap(_ sleep: Int, build: String?) -> ScoreRevisionSnapshot {
        ScoreRevisionSnapshot(day: "2026-12-10", sleepScore: sleep, readinessScore: 80, asleepMinutes: 420,
                              remMinutes: 90, deepMinutes: 60, inBedMinutes: 480, recordedAt: "08:00", build: build)
    }

    func testANewBuildScoringTheSameNightDifferentlyIsNoRevision() {
        var log = ScoreRevisionLog()
        log.record(snap(80, build: "1"))
        let after = log.record(snap(84, build: "2"))
        XCTAssertNil(after.revision)
        XCTAssertTrue(after.changed)
        XCTAssertNil(log.revision(for: "2026-12-10"))
        // Within the new build a change is noticed again.
        XCTAssertNotNil(log.record(snap(86, build: "2")).revision)
    }

    /// Issue 146: charging counts only from a fresh reading that says so, never from a label's text.
    func testChargingIsConfirmedOnlyByAFreshChargingReading() {
        XCTAssertTrue(SmartNudgePolicy.chargingConfirmed(latestCharging: true, minutesSinceReading: 0))
        XCTAssertTrue(SmartNudgePolicy.chargingConfirmed(latestCharging: true, minutesSinceReading: 30))
        XCTAssertFalse(SmartNudgePolicy.chargingConfirmed(latestCharging: true, minutesSinceReading: 31))   // may be unplugged
        XCTAssertFalse(SmartNudgePolicy.chargingConfirmed(latestCharging: false, minutesSinceReading: 2)) // unplugged
        XCTAssertFalse(SmartNudgePolicy.chargingConfirmed(latestCharging: nil, minutesSinceReading: 2))   // unknown
        XCTAssertFalse(SmartNudgePolicy.chargingConfirmed(latestCharging: true, minutesSinceReading: nil))
        XCTAssertFalse(SmartNudgePolicy.chargingConfirmed(latestCharging: true, minutesSinceReading: -5))  // clock ahead
        // A 12% reading at 20:00: no reminder while charging is confirmed, the usual one when it is not.
        let charging = SmartNudgePolicy.chargingConfirmed(latestCharging: true, minutesSinceReading: 4)
        XCTAssertTrue(SmartNudgePolicy.evaluate(nowMinute: 20 * 60, wakeMinute: 450, batteryPercent: 12,
                                                isCharging: charging).isEmpty)
        let unplugged = SmartNudgePolicy.chargingConfirmed(latestCharging: false, minutesSinceReading: 4)
        XCTAssertEqual(SmartNudgePolicy.evaluate(nowMinute: 20 * 60, wakeMinute: 450, batteryPercent: 12,
                                                 isCharging: unplugged).map(\.kind), [.chargeBeforeBed])
        // A projection that runs out before wake-up still reminds when charging is not confirmed.
        XCTAssertEqual(SmartNudgePolicy.evaluate(nowMinute: 20 * 60, wakeMinute: 450, batteryPercent: 40,
                                                 isCharging: false, hoursLeft: 5).map(\.kind), [.chargeBeforeBed])
    }

    /// Corrected sleep times change the score, and no sync did: no "latest sync" notice, in either direction.
    func testCorrectedSleepTimesAreNoRevision() {
        func snap(_ score: Int, _ correction: String?) -> ScoreRevisionSnapshot {
            ScoreRevisionSnapshot(day: "2026-11-18", sleepScore: score, readinessScore: 80, asleepMinutes: 400, remMinutes: 60,
                                  deepMinutes: 80, inBedMinutes: 450, recordedAt: "08:00", build: "1", correction: correction)
        }
        var log = ScoreRevisionLog()
        log.record(snap(70, nil))
        XCTAssertNil(log.record(snap(82, "a/b")).revision)
        XCTAssertNil(log.record(snap(85, "a/c")).revision)
        XCTAssertNotNil(log.record(snap(88, "a/c")).revision, "a sync after it is one")
        XCTAssertNil(log.record(snap(70, nil)).revision)
        XCTAssertNil(log.revision(for: "2026-11-18"))
    }
}
