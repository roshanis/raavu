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
                scores[iso] = 85 // aligns (12 of 14)
            } else {
                log.select(.low, on: iso)
                scores[iso] = 86 // disagrees (2 of 14)
            }
        }

        XCTAssertEqual(MorningCheckInFile.read(file), .none)
        XCTAssertFalse(MorningCheckInFile.read(file).isDamaged)
        try MorningCheckInFile.save(log, to: file, was: .none)
        XCTAssertEqual(MorningCheckInFile.read(file), .log(log))
        XCTAssertFalse(MorningCheckInFile.read(file).isDamaged)

        let agreement = try XCTUnwrap(CheckInAgreement.evaluate(log: log, readinessByDay: scores))
        XCTAssertEqual(agreement.matchedDays, 12)
        XCTAssertEqual(agreement.totalPairedDays, 14)
        XCTAssertEqual(agreement.summaryLine, "Your answer matched your Readiness on 12 of 14 mornings. "
                       + "Your scores were all in one range, so this can't say more yet. " + CheckInAgreement.bands)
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

    /// One bad answer, of whatever kind, takes no other with it.
    func testTheOtherAnswersStayWhenSomeCantBeRead() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let bytes = Data(#"{"days":{"2026-12-01":"great","2026-12-02":3,"2026-12-03":"okay","2026-12-04":"fine","2026-12-05":null,"soon":"good"},"kind":"ring-diary-morning-checkins","schema":1}"#.utf8)
        try bytes.write(to: file)
        let log = MorningCheckInLog(days: ["2026-12-01": .great, "2026-12-03": .okay])
        XCTAssertEqual(MorningCheckInFile.read(file), .partly(log, bytes, answers: true))
        XCTAssertEqual(MorningCheckInFile.read(file).notice, MorningCheckInFile.someDamagedNotice)
        XCTAssertTrue(MorningCheckInFile.read(file).isDamaged, "All your days in one file isn't made without them")
        XCTAssertEqual(MorningCheckInFile.parse(bytes)?.skipped, 4)
        for whole in [#""schema":2"#, #""schema":"1""#] {
            XCTAssertNil(MorningCheckInFile.parse(Data(String(decoding: bytes, as: UTF8.self).replacingOccurrences(of: #""schema":1"#, with: whole).utf8)))
        }
    }

    func testTheOrderGoesWithItsAnswer() throws {
        var log = MorningCheckInLog(days: ["2026-12-01": .good], order: ["2026-12-01": .before, "2026-12-02": .after])
        XCTAssertEqual(log.order, ["2026-12-01": .before], "none without an answer")
        log.select(.great, on: "2026-12-01", order: .after)
        XCTAssertEqual(log.order, ["2026-12-01": .after])
        log.select(.okay, on: "2026-12-01")
        XCTAssertEqual(log.order, [:], "a changed answer doesn't keep the old one's")
        log.select(.good, on: "2026-12-02", order: .before)
        log.select(.good, on: "2026-12-02", order: .before)
        XCTAssertEqual(log, MorningCheckInLog(days: ["2026-12-01": .okay]), "a cleared answer has none")

        // Without one the file is what 0.7.0 writes. With one, its answers are where 0.7.0 reads them.
        let old = #"{"days":{"2026-12-01":"okay"},"kind":"ring-diary-morning-checkins","schema":1}"#
        XCTAssertEqual(String(decoding: MorningCheckInFile.encode(log), as: UTF8.self), old)
        XCTAssertEqual(MorningCheckInFile.decode(Data(old.utf8)), log)
        log.select(.low, on: "2026-12-03", order: .before)
        let new = #"{"days":{"2026-12-01":"okay","2026-12-03":"low"},"kind":"ring-diary-morning-checkins","order":{"2026-12-03":"before"},"schema":1}"#
        XCTAssertEqual(String(decoding: MorningCheckInFile.encode(log), as: UTF8.self), new)
        XCTAssertEqual(MorningCheckInFile.decode(Data(new.utf8)), log)
    }

    /// Damage there is "not known". No answer is lost with it, so nothing is said, and the file is kept in a copy.
    func testAnOrderThatCantBeReadIsNotKnown() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent(MorningCheckInFile.name)
        var copies = 0
        for (order, read) in [(#"{"2026-12-01":"during","2026-12-02":"after","2026-12-09":"before","soon":"before"}"#, ["2026-12-02": CheckInOrder.after]),
                              (#"{"2026-12-01":1,"2026-12-02":null}"#, [:]), ("3", [:]), ("null", [:]), (#"["before"]"#, [:])] {
            let bytes = Data(#"{"days":{"2026-12-01":"good","2026-12-02":"low"},"kind":"ring-diary-morning-checkins","order":\#(order),"schema":1}"#.utf8)
            try bytes.write(to: file)
            var log = MorningCheckInLog(days: ["2026-12-01": .good, "2026-12-02": .low], order: read)
            let was = MorningCheckInFile.read(file)
            XCTAssertEqual(was, .partly(log, bytes, answers: false), order)
            XCTAssertNil(was.notice)
            XCTAssertFalse(was.isDamaged, "All your days in one file needs only the answers")
            log.select(.great, on: "2026-12-03", order: .before)
            try MorningCheckInFile.save(log, to: file, was: was)
            copies += 1
            XCTAssertEqual(try Data(contentsOf: MorningCheckInFile.damagedCopyURL(for: file, number: copies)), bytes, order)
            XCTAssertEqual(MorningCheckInFile.read(file), .log(log), order)
        }
    }

    /// A restore adds the order with the answers it adds, and leaves it alone for an answer that is here.
    func testARestoredAnswerBringsItsOrder() {
        var here = MorningCheckInLog(days: ["2026-12-01": .good, "2026-12-02": .low, "2026-12-03": .okay], order: ["2026-12-02": .after])
        let backup = MorningCheckInLog(days: ["2026-12-01": .good, "2026-12-02": .great, "2026-12-04": .good, "2026-12-05": .low],
                                       order: ["2026-12-01": .before, "2026-12-02": .before, "2026-12-04": .before])
        let counts = here.add(backup)
        XCTAssertEqual([counts.new, counts.same, counts.kept], [2, 1, 1])
        XCTAssertEqual(here, MorningCheckInLog(days: ["2026-12-01": .good, "2026-12-02": .low, "2026-12-03": .okay, "2026-12-04": .good, "2026-12-05": .low],
                                               order: ["2026-12-02": .after, "2026-12-04": .before]))
    }

    func testPoorIsTheLowestFace() {
        XCTAssertEqual(MorningFeeling.allCases.map(\.label), ["Poor", "Okay", "Good", "Great"])
    }

    private func agreement(_ pairs: [(MorningFeeling, Int, Int)]) throws -> CheckInAgreement {
        var log = MorningCheckInLog(), scores: [String: Int] = [:], d = 0
        for (feeling, score, count) in pairs {
            for _ in 0..<count {
                d += 1
                let iso = String(format: "2026-11-%02d", d)
                log.select(feeling, on: iso)
                scores[iso] = score
            }
        }
        return try XCTUnwrap(CheckInAgreement.evaluate(log: log, readinessByDay: scores))
    }

    /// Each score goes with one kind of answer only: 76 used to count for Okay and Good, 80 to 84 for three.
    func testEveryScoreGoesWithOneAnswer() {
        for score in 0...100 {
            let matching = [MorningFeeling.low, .okay, .great].filter { $0.band == MorningFeeling.band(readiness: score) }
            XCTAssertEqual(matching.count, 1, "\(score)")
        }
        XCTAssertEqual([69, 70, 84, 85].map { MorningFeeling.band(readiness: $0) }, [0, 1, 1, 2])
        XCTAssertEqual(MorningFeeling.good.band, MorningFeeling.great.band)
    }

    /// The count stands next to what chance gives, and claims nothing about direction or averages: in the first
    /// two cases (Codex, PR 137) better mornings did score higher.
    func testTheCountClaimsNoDirection() throws {
        let cases: [([(MorningFeeling, Int, Int)], Int, Int)] = [
            ([(.low, 72, 7), (.okay, 90, 7)], 0, 4),
            ([(.low, 70, 7), (.good, 84, 5), (.good, 99, 2)], 2, 1),
            ([(.low, 90, 7), (.great, 45, 7)], 0, 7),
            ([(.low, 60, 7), (.good, 90, 7)], 14, 7),
        ]
        for (pairs, matched, chance) in cases {
            let a = try agreement(pairs)
            XCTAssertEqual(a.matchedDays, matched)
            XCTAssertEqual(a.summaryLine, "Your answer matched your Readiness on \(matched) of 14 mornings. "
                           + "By chance alone it would be about \(chance). " + CheckInAgreement.bands)
        }
        XCTAssertTrue(try agreement([(.good, 90, 7), (.great, 60, 7)]).summaryLine.contains("Your answers were all in one range"))
    }
}
