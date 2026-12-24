import Foundation
import XCTest
@testable import RingDiaryCore

final class MorningCheckInTests: XCTestCase {
    func testCheckInLogTogglePersistenceAndAgreement() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let file = dir.appendingPathComponent(MorningCheckInFile.name)
        var log = MorningCheckInLog()
        log.select(.good, on: "2026-11-10")
        XCTAssertEqual(log.feeling(on: "2026-11-10"), .good)
        // Re-tapping clears the selection
        log.select(.good, on: "2026-11-10")
        XCTAssertNil(log.feeling(on: "2026-11-10"))

        var scores: [String: Int] = [:]
        for d in 10...23 {
            let iso = String(format: "2026-11-%02d", d)
            if d < 22 {
                log.select(.good, on: iso)
                scores[iso] = 84 // aligns (12 of 14)
            } else {
                log.select(.low, on: iso)
                scores[iso] = 86 // disagrees (2 of 14)
            }
        }

        try MorningCheckInFile.save(log, to: file, was: .none)
        XCTAssertEqual(MorningCheckInFile.read(file), .log(log))

        let agreement = try XCTUnwrap(CheckInAgreement.evaluate(log: log, readinessByDay: scores))
        XCTAssertEqual(agreement.matchedDays, 12)
        XCTAssertEqual(agreement.totalPairedDays, 14)
        XCTAssertEqual(agreement.summaryLine, "Your Readiness lined up with how you felt on 12 of 14 mornings.")
        XCTAssertFalse(agreement.summaryLine.lowercased().contains("accura"))
        XCTAssertFalse(agreement.summaryLine.contains("\u{2014}"))

        // Under 14 paired days returns nil
        XCTAssertNil(CheckInAgreement.evaluate(log: log, readinessByDay: ["2026-11-10": 84]))

        // Corrupt file bytes are preserved in .damaged copy on next save
        let bad = Data("corrupt".utf8)
        try bad.write(to: file)
        let damaged = MorningCheckInFile.read(file)
        XCTAssertTrue(damaged.isDamaged)
        XCTAssertTrue(MorningCheckInFile.damagedNotice.contains("kept on this iPhone"))
        XCTAssertEqual(damaged, .damaged(bad))
        try MorningCheckInFile.save(MorningCheckInLog(), to: file, was: damaged)
        XCTAssertEqual(try Data(contentsOf: MorningCheckInFile.damagedCopyURL(for: file)), bad)
    }

    func testPoorIsTheLowestFace() {
        XCTAssertEqual(MorningFeeling.allCases.map(\.label), ["Poor", "Okay", "Good", "Great"])
    }
}
