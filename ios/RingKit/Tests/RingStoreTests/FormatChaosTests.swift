// RingStoreTests: the chaos loop's round 4 (0.6.0), rule C12. Ring database files in random states (a
// format number from far below to far above this version's, the number committed only in a -wal file, a
// -wal whose last change (to the opposite side of this version's number) was cut off mid-frame, a hot
// rollback journal whose file already holds that opposite number, a stale -shm, a damaged file) are opened
// as the phone opens them: as its own database, as a reader beside the writer, and as a backup to import.
// Each of the three opens starts from its own copy of the file as it was made.
// Rule C12: a file whose committed format is newer than this version's is refused as newer, and every
// committed row of it stays as it was (SQLite's own upkeep may run, as at any open: PR 185); the reader
// beside the writer changes none of its bytes; a file whose committed format is this version's or
// older opens with every committed reading, numbered as this version's format; a file that can't be opened
// is never changed; an empty backup is refused. Synthetic values only.
// CHAOS_ROUNDS and CHAOS_SEED (environment) run a longer or different loop, as in ChaosLoopTests: 40 rounds
// here is 400 files.
import Foundation
import XCTest
import RingTime
@testable import RingStore

final class FormatChaosTests: XCTestCase {
    private var dir: URL!
    /// The raw reply rows of the file `base` made last.
    private var lastRaw: [String] = []
    private let now = WallMinute(iso: "2026-12-21T07:30")!
    private var rounds: Int { (Int(ProcessInfo.processInfo.environment["CHAOS_ROUNDS"] ?? "") ?? 40) * 10 }
    private var seed: UInt64 { UInt64(ProcessInfo.processInfo.environment["CHAOS_SEED"] ?? "") ?? 20_261_221 }

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("format-chaos-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    /// The formats a file can carry: far older and odd numbers, every file from before numbering, this
    /// version's, the next few and the largest PRAGMA user_version holds.
    private static let formats: [Int] = [Int(Int32.min), -7, -1, 0, 0, 1, 1, 1, 2, 2, 3, 17, Int(Int32.max)]

    /// How the file was left.
    enum Shape: String, CaseIterable {
        case plain            // rollback-journal mode, closed cleanly
        case walCheckpointed  // WAL mode, every frame copied back, no -wal left
        case walWithShm       // WAL mode, the format committed only in the -wal; the writer's -shm copied too
        case walNoShm         // the same without the -shm
        case walStaleShm      // the same with a -shm of random bytes
        case walTornTail      // committed format in the -wal, then a change to the opposite number whose last
                              // frame was cut in half: its page 1 frame is whole, its commit frame is not
        case hotJournal       // rollback mode, a crash mid-commit: the file's page 1 already holds the
                              // opposite number, the hot journal holds the committed one
        case garbage          // random bytes
        case truncated        // the first part of a sound file
        case emptyFile        // zero bytes
    }

    struct Made {
        var path: String
        var shape: Shape
        var committedFormat: Int?        // nil: not a database
        var readings: [String: Double]   // "kind ts" -> value, every committed sample (heart rate and stress)
        var raw: [String] = []           // every committed raw reply row, whole, in id order
    }

    func test_C12_formatChaos() throws {
        var rng = FormatRng(seed: seed)
        var counts: [String: Int] = [:]
        for round in 0..<rounds {
            let shape = Shape.allCases[rng.below(Shape.allCases.count)]
            let format = Self.formats[rng.below(Self.formats.count)]
            let made = try make(shape, format: format, round: round, rng: &rng)
            let label = "round \(round) seed \(seed): \(shape.rawValue), format \(format)"
            let outcome = try check(made, label: label, rng: &rng)
            counts[outcome, default: 0] += 1
        }
        print("FormatChaos: \(rounds) files, \(counts.sorted { $0.key < $1.key })")
        // Every outcome came up at least once, so the loop really tried each (checked on full-length runs
        // only: a short replay of one seed may not draw every shape).
        guard rounds >= 100 else { return }
        for outcome in ["refused newer", "opened", "not a database"] {
            XCTAssertGreaterThan(counts[outcome] ?? 0, 0, "the loop never produced \(outcome)")
        }
    }

    // MARK: making the files

    private func path(_ name: String) -> String { dir.appendingPathComponent(name).path }

    private func ts(_ i: Int) -> String {
        let t0 = WallMinute(iso: "2026-01-01T00:00")!
        return t0.adding(minutes: 15 * i)!.iso
    }

    /// A sound ring database written by this version, then given `format`, with `count` heart-rate and
    /// `count` stress readings and one raw reply.
    private func base(_ name: String, readings count: Int, rng: inout FormatRng) throws -> (String, [String: Double]) {
        let p = path(name)
        var readings: [String: Double] = [:]
        do {
            let db = try RingDatabase(path: p)
            var hr: [SeriesPoint] = [], stress: [SeriesPoint] = []
            for i in 0..<count {
                let v = Double(40 + rng.below(120)), w = Double(1 + rng.below(99))
                readings["hr \(ts(i))"] = v
                readings["stress \(ts(i))"] = w
                hr.append(SeriesPoint(ts: WallMinute(iso: ts(i))!, value: v))
                stress.append(SeriesPoint(ts: WallMinute(iso: ts(i))!, value: w))
            }
            try db.upsertSeries(kind: "hr", rows: hr)
            try db.upsertSeries(kind: "stress", rows: stress)
            _ = try db.addRaw(syncedAt: WallMinute(iso: ts(0))!, label: "hr:2026-01-01", packets: [[0x15, UInt8(count % 256)]])
            lastRaw = try content(db.connection).raw
            // The one reply really went in, whole: id 1, its time, label, bytes and batch.
            let hex = String(format: "%02X%02X", 0x15, count % 256)
            XCTAssertEqual(lastRaw.count, 1, "the fixture's raw reply")
            XCTAssertTrue(lastRaw.first.map { $0.hasPrefix("1|\(ts(0))|hr:2026-01-01|") && $0.uppercased().contains(hex) } ?? false,
                          "the fixture's raw reply: \(lastRaw)")
        }
        return (p, readings)
    }

    private func setFormat(_ value: Int, _ db: SQLiteConnection) throws {
        try db.execute(SQL(trusted: "PRAGMA user_version = \(value)"))
    }

    /// The number on the other side of this version's: a newer one for a file this version opens, this
    /// version's for a newer file. A reader that trusts the wrong page gets the wrong answer either way.
    private static func opposite(_ format: Int) -> Int {
        format > RingSchema.formatVersion ? RingSchema.formatVersion : RingSchema.formatVersion + 1
    }

    private static func be32(_ d: Data, _ at: Int) -> UInt32 {
        d[d.startIndex + at ..< d.startIndex + at + 4].reduce(0) { $0 << 8 | UInt32($1) }
    }

    private static func size(_ p: String) -> Int { (try? Data(contentsOf: URL(fileURLWithPath: p)).count) ?? 0 }

    private func copy(_ from: String, _ to: String, sides: [String]) throws {
        let fm = FileManager.default
        try fm.copyItem(atPath: from, toPath: to)
        for s in sides where fm.fileExists(atPath: from + s) { try fm.copyItem(atPath: from + s, toPath: to + s) }
    }

    private func make(_ shape: Shape, format: Int, round: Int, rng: inout FormatRng) throws -> Made {
        let name = "r\(round)"
        let n = 1 + rng.below(40)
        switch shape {
        case .plain:
            let (p, readings) = try base("\(name).db", readings: n, rng: &rng)
            try setFormat(format, try SQLiteConnection(path: p))
            for side in ["-wal", "-shm", "-journal"] { try? FileManager.default.removeItem(atPath: p + side) }
            return Made(path: p, shape: shape, committedFormat: format, readings: readings, raw: lastRaw)
        case .walCheckpointed:
            let (p, readings) = try base("\(name).db", readings: n, rng: &rng)
            do {
                let db = try SQLiteConnection(path: p)
                try db.execute("PRAGMA journal_mode = WAL")
                try setFormat(format, db)
            }
            // Apple's SQLite keeps an empty -wal and the -shm after the last close; this shape is the file
            // alone (every frame already copied back).
            XCTAssertEqual(Self.size(p + "-wal"), 0, "walCheckpointed: frames left in the -wal")
            for side in ["-wal", "-shm"] { try? FileManager.default.removeItem(atPath: p + side) }
            return Made(path: p, shape: shape, committedFormat: format, readings: readings, raw: lastRaw)
        case .walWithShm, .walNoShm, .walStaleShm, .walTornTail:
            let (live, before) = try base("\(name)-live.db", readings: n, rng: &rng)
            var readings = before
            let writer = try SQLiteConnection(path: live)
            try writer.execute("PRAGMA journal_mode = WAL")
            try writer.execute("PRAGMA wal_autocheckpoint = 0")
            try setFormat(format, writer)
            // a reading committed only in the -wal
            let extra = ts(1000 + round)
            try writer.execute(SQL(trusted: "INSERT INTO samples (kind, ts, value) VALUES ('hr', '\(extra)', 77)"))
            readings["hr \(extra)"] = 77
            let p = path("\(name).db")
            let withShm = shape == .walWithShm || shape == .walTornTail
            var cutAt: Int?
            var shmBeforeCut: Data?
            if shape == .walTornTail {
                // The -shm as it was before the cut change: a crash mid-write never reaches the index.
                shmBeforeCut = try Data(contentsOf: URL(fileURLWithPath: live + "-shm"))
                let committedEnd = Self.size(live + "-wal")
                let other = Self.opposite(format)
                try writer.execute("BEGIN IMMEDIATE")
                try setFormat(other, writer)
                let filler = String(repeating: "x", count: 200)
                for i in 0..<50 {
                    try writer.execute(SQL(trusted: "INSERT INTO samples (kind, ts, value) VALUES ('hr', 'torn-\(i)\(filler)', 1)"))
                }
                try writer.execute("COMMIT")
                let wal = try Data(contentsOf: URL(fileURLWithPath: live + "-wal"))
                let frame = 24 + Int(Self.be32(wal, 8))
                XCTAssertGreaterThanOrEqual((wal.count - committedEnd) / frame, 2, "walTornTail: the change is one frame")
                // Frames are written in page order: the change's first frame is page 1, with the other number.
                XCTAssertEqual(Self.be32(wal, committedEnd), 1, "walTornTail: the change's first frame is not page 1")
                XCTAssertEqual(Int(Int32(bitPattern: Self.be32(wal, committedEnd + 24 + 60))), other,
                               "walTornTail: page 1's frame does not hold the other number")
                cutAt = wal.count - frame / 2   // half of the commit frame
            }
            let sides = withShm ? ["-wal", "-shm"] : ["-wal"]
            // The writer stays open through the copy, so its -wal (and -shm) are still there.
            try withExtendedLifetime(writer) {
                try copy(live, p, sides: sides)
            }
            for side in sides {
                XCTAssertTrue(FileManager.default.fileExists(atPath: p + side), "\(shape): \(side) was not copied")
            }
            if let cutAt, let shmBeforeCut {
                let wal = try Data(contentsOf: URL(fileURLWithPath: p + "-wal"))
                try wal.prefix(cutAt).write(to: URL(fileURLWithPath: p + "-wal"))
                try shmBeforeCut.write(to: URL(fileURLWithPath: p + "-shm"))
                let frame = 24 + Int(Self.be32(wal, 8))
                XCTAssertNotEqual((Self.size(p + "-wal") - 32) % frame, 0, "walTornTail: the -wal ends on a frame boundary")
            }
            if shape == .walStaleShm {
                try Data(rng.bytes(32_768)).write(to: URL(fileURLWithPath: p + "-shm"))
            }
            return Made(path: p, shape: shape, committedFormat: format, readings: readings, raw: lastRaw)
        case .hotJournal:
            let (live, readings) = try base("\(name)-live.db", readings: n, rng: &rng)
            let writer = try SQLiteConnection(path: live)
            try writer.execute("PRAGMA journal_mode = DELETE")
            try setFormat(format, writer)
            try writer.execute("PRAGMA cache_size = 1")
            try writer.execute("PRAGMA cache_spill = 1")
            try writer.execute("BEGIN IMMEDIATE")
            let other = Self.opposite(format)
            try setFormat(other, writer)
            let filler = String(repeating: "x", count: 200)
            for i in 0..<500 {
                try writer.execute(SQL(trusted: "INSERT INTO samples (kind, ts, value) VALUES ('hr', 'hot-\(i)\(filler)', 1)"))
            }
            // A hot journal starts with SQLite's journal header; one of zeros is not hot (as PR 185's test).
            let journal = try Data(contentsOf: URL(fileURLWithPath: live + "-journal"))
            XCTAssertEqual(Array(journal.prefix(8)), [0xd9, 0xd5, 0x05, 0xf9, 0x20, 0xa1, 0x63, 0xd7], "hotJournal: the journal is not hot")
            // Its first segment was synced (records counted) and its first record is page 1, as committed.
            XCTAssertNotEqual(Self.be32(journal, 8), 0, "hotJournal: the journal's first segment counts no records")
            let sector = Int(Self.be32(journal, 20))
            XCTAssertEqual(Self.be32(journal, sector), 1, "hotJournal: the journal's first record is not page 1")
            XCTAssertEqual(Int(Int32(bitPattern: Self.be32(journal, sector + 4 + 60))), format,
                           "hotJournal: the journal's page 1 does not hold the committed number")
            let p = path("\(name).db")
            try withExtendedLifetime(writer) {
                try copy(live, p, sides: ["-journal"])
            }
            try writer.execute("ROLLBACK")
            // A crash mid-commit, after page 1 reached the file: the file's header holds the other number.
            let handle = try FileHandle(forWritingTo: URL(fileURLWithPath: p))
            try handle.seek(toOffset: 60)
            try handle.write(contentsOf: withUnsafeBytes(of: Int32(other).bigEndian) { Data($0) })
            try handle.close()
            let header = try Data(contentsOf: URL(fileURLWithPath: p))
            XCTAssertEqual(Int(Int32(bitPattern: Self.be32(header, 60))), other, "hotJournal: the file does not hold the other number")
            return Made(path: p, shape: shape, committedFormat: format, readings: readings, raw: lastRaw)
        case .garbage:
            let p = path("\(name).db")
            var bytes = rng.bytes(512 * (1 + rng.below(16)))
            if bytes.starts(with: Array("SQLite format 3\0".utf8)) { bytes[0] = 0 }
            try Data(bytes).write(to: URL(fileURLWithPath: p))
            return Made(path: p, shape: shape, committedFormat: nil, readings: [:])
        case .truncated:
            let (p, _) = try base("\(name).db", readings: 200 + n * 10, rng: &rng)
            try setFormat(format, try SQLiteConnection(path: p))
            let all = try Data(contentsOf: URL(fileURLWithPath: p))
            let pages = all.count / 4096
            // keep at least the first page and cut before the last, so the file is short of its own length
            let keep = 4096 * (1 + rng.below(max(1, pages - 1)))
            try all.prefix(keep).write(to: URL(fileURLWithPath: p))
            return Made(path: p, shape: shape, committedFormat: nil, readings: [:])
        case .emptyFile:
            let p = path("\(name).db")
            try Data().write(to: URL(fileURLWithPath: p))
            // An empty file is a new database to SQLite: format 0, nothing in it.
            return Made(path: p, shape: shape, committedFormat: 0, readings: [:])
        }
    }

    // MARK: the checks

    /// The file's bytes and its -wal's and -journal's. An empty -wal or -journal counts as none: opening a
    /// WAL-mode file, even read-only, makes an empty -wal beside it, which holds nothing.
    private func snapshot(_ p: String) -> [String: Data] {
        var out: [String: Data] = [:]
        for s in ["", "-wal", "-journal"] {
            if let d = try? Data(contentsOf: URL(fileURLWithPath: p + s)), s.isEmpty || !d.isEmpty { out[s] = d }
        }
        return out
    }

    /// Every file of the made database, side files and -shm included: each open starts from these.
    private func files(_ p: String) -> [String: Data] {
        var out: [String: Data] = [:]
        for s in ["", "-wal", "-shm", "-journal"] {
            if let d = try? Data(contentsOf: URL(fileURLWithPath: p + s)) { out[s] = d }
        }
        return out
    }

    /// Puts the files back as they were made (a fresh copy for the next open) and removes any other.
    private func restore(_ p: String, _ made: [String: Data]) throws {
        for s in ["", "-wal", "-shm", "-journal"] {
            if let d = made[s] { try d.write(to: URL(fileURLWithPath: p + s)) } else { try? FileManager.default.removeItem(atPath: p + s) }
        }
    }

    /// The shapes the reader beside the writer opens: a sound file whose -wal (if any) it can read.
    private static let readerShapes: [Shape] = [.plain, .walCheckpointed, .walWithShm, .walTornTail]

    /// A WAL-mode file alone, with no writer beside it: the read-only reader can't make the -wal and -shm,
    /// so Apple's SQLite refuses to open it (SQLITE_CANTOPEN; the writer keeps them in the app, see
    /// `SQLiteConnection.enableWAL`). That refusal is allowed here, never an open of a newer file.
    private static func readerCantOpenAlone(_ error: Error, _ shape: Shape) -> Bool {
        shape == .walCheckpointed && (error as? SQLiteError)?.code == 14   // SQLITE_CANTOPEN
    }

    private enum Read { case refused(Error), queryFailed(Error), read(Content) }

    struct Content: Equatable {
        var format: Int
        var readings: [String: Double]
        var raw: [String]
        var integrity: String?
    }

    struct Undecodable: Error { var row: String }

    /// Every sample ("kind ts" -> value), every raw reply row whole in id order ("id|synced_at|label|hex|batch":
    /// a replay reads them by id, time and batch, so a renumbered, re-timed or doubled reply is a change),
    /// the format and the integrity check. Throws when a query fails (a missing table is not an empty one)
    /// or a sample or raw row can't be read as written (a NULL or wrong-typed field, a second copy of a key).
    private func content(_ db: SQLiteConnection) throws -> Content {
        var readings: [String: Double] = [:]
        for row in try db.query("SELECT kind, ts, value FROM samples") {
            guard let k = row[0].string, let t = row[1].string, let v = row[2].double,
                  readings.updateValue(v, forKey: "\(k) \(t)") == nil else { throw Undecodable(row: "\(row)") }
        }
        let raw = try db.query("""
            SELECT id || '|' || synced_at || '|' || label || '|' || quote(hex) || '|' || quote(batch)
            FROM raw_packets ORDER BY id
            """).map { row -> String in
            guard let text = row[0].string else { throw Undecodable(row: "\(row)") }
            return text
        }
        return Content(format: try RingSchema.storedFormat(db), readings: readings, raw: raw,
                       integrity: try db.scalar("PRAGMA integrity_check")?.string)
    }

    /// Opens the reader, reads, and lets it go before returning, so a change made on close counts. A
    /// refusal is only what the open itself threw.
    private func readWithReader(_ p: String) -> Read {
        let reader: RingDatabase
        do { reader = try RingDatabase.openConcurrentReader(path: p) } catch { return .refused(error) }
        do { return .read(try content(reader.connection)) } catch { return .queryFailed(error) }
    }

    private enum Open { case refused(Error), queryFailed(Error), opened(Content) }

    /// Opens as the phone opens its own database, reads, and lets it go before returning.
    private func openAsPhone(_ p: String) -> Open {
        let db: RingDatabase
        do { db = try RingDatabase(path: p) } catch { return .refused(error) }
        do { return .opened(try content(db.connection)) } catch { return .queryFailed(error) }
    }

    /// What a file holds as committed, read with a plain connection (after any upkeep it needs).
    private func committedContent(_ p: String) -> Result<Content, Error> {
        Result { try content(try SQLiteConnection(path: p)) }
    }

    private func check(_ made: Made, label: String, rng: inout FormatRng) throws -> String {
        let p = made.path
        let start = files(p)
        let before = snapshot(p)
        if made.shape == .walCheckpointed || made.shape == .plain {
            XCTAssertEqual(Set(start.keys), [""], "C12 \(label): the file was made with side files")
        }
        // The backup import reads a single file (immutable): only single-file shapes are imported.
        let single = [.plain, .walCheckpointed, .garbage, .truncated, .emptyFile].contains(made.shape)
        if single, rng.below(2) == 0 {
            try restore(p, start)
            try checkImport(made, label: label)
            XCTAssertEqual(snapshot(p), before, "C12 \(label): importing the backup changed it")
        }

        let committed = made.committedFormat
        if let f = committed, f > RingSchema.formatVersion {
            if Self.readerShapes.contains(made.shape) {
                try restore(p, start)
                switch readWithReader(p) {
                case .read, .queryFailed: XCTFail("C12 \(label): the reader opened a newer file")
                case .refused(let error) where Self.readerCantOpenAlone(error, made.shape): break
                case .refused(let error):
                    XCTAssertEqual(error as? RingSchemaError, .newerFormat(found: f, supported: RingSchema.formatVersion),
                                   "C12 \(label): the reader's error")
                }
                XCTAssertEqual(snapshot(p), before, "C12 \(label): the reader changed a newer file")
            }
            try restore(p, start)
            switch openAsPhone(p) {
            case .opened, .queryFailed: XCTFail("C12 \(label): a newer file was opened")
            case .refused(let error):
                XCTAssertEqual(error as? RingSchemaError, .newerFormat(found: f, supported: RingSchema.formatVersion),
                               "C12 \(label): refused, but not as newer")
            }
            // SQLite's own upkeep may run on the way (a half-done write rolled back, a -wal folded in), as at
            // any open (PR 185): every committed row of the newer version stays as it was.
            switch committedContent(p) {
            case .failure(let error): XCTFail("C12 \(label): a refused newer file can't be read: \(error)")
            case .success(let kept):
                XCTAssertEqual(kept.format, f, "C12 \(label): refusing a newer file changed its format")
                XCTAssertEqual(kept.readings, made.readings, "C12 \(label): refusing a newer file changed its readings")
                XCTAssertEqual(kept.raw, made.raw, "C12 \(label): refusing a newer file changed its raw replies")
                XCTAssertEqual(kept.integrity, "ok", "C12 \(label): refusing a newer file damaged it")
            }
            return "refused newer"
        }

        // The reader beside the writer: every committed reading, nothing migrated, nothing changed.
        if let f = committed, Self.readerShapes.contains(made.shape) {
            try restore(p, start)
            switch readWithReader(p) {
            case .refused(let error) where Self.readerCantOpenAlone(error, made.shape): break
            case .refused(let error): XCTFail("C12 \(label): the reader did not open a sound file: \(error)")
            case .queryFailed(let error): XCTFail("C12 \(label): the reader opened but could not read: \(error)")
            case .read(let read):
                XCTAssertEqual(read.readings, made.readings, "C12 \(label): the reader's readings")
                XCTAssertEqual(read.raw, made.raw, "C12 \(label): the reader's raw replies")
                XCTAssertEqual(read.format, f, "C12 \(label): the reader numbered the file")
                XCTAssertEqual(read.integrity, "ok", "C12 \(label): the reader's integrity check")
            }
            XCTAssertEqual(snapshot(p), before, "C12 \(label): the reader changed the file")
        }

        try restore(p, start)
        switch openAsPhone(p) {
        case .refused(let error):
            XCTAssertFalse(error is RingSchemaError, "C12 \(label): refused as newer: \(error)")
            XCTAssertNil(committed, "C12 \(label): a sound file of format \(committed ?? 0) did not open: \(error)")
            XCTAssertEqual(snapshot(p), before, "C12 \(label): a file that could not be opened was changed")
            return "not a database"
        case .queryFailed(let error):
            guard committed != nil else {
                // A damaged file that SQLite opened anyway is never written to or replaced.
                XCTAssertEqual(snapshot(p), before, "C12 \(label): a damaged file was opened and changed")
                return "damaged, opened"
            }
            XCTFail("C12 \(label): a sound file opened but could not be read: \(error)")
            return "opened"
        case .opened(let read):
            guard committed != nil else {
                XCTAssertEqual(snapshot(p), before, "C12 \(label): a damaged file was opened and changed")
                return "damaged, opened"
            }
            XCTAssertEqual(read.format, RingSchema.formatVersion, "C12 \(label): not numbered")
            XCTAssertEqual(read.integrity, "ok", "C12 \(label): integrity")
            XCTAssertEqual(read.readings, made.readings, "C12 \(label): the committed readings are not what was saved")
            XCTAssertEqual(read.raw, made.raw, "C12 \(label): the raw replies are not what was saved")
            return "opened"
        }
    }

    private func allRows(_ db: RingDatabase) throws -> [String: Double] { try content(db.connection).readings }

    /// A raw row without its id and batch ("synced_at|label|hex"), which an import numbers anew.
    private static func timeLabelBytes(_ row: String) -> String {
        let parts = row.split(separator: "|", omittingEmptySubsequences: false)
        return parts.count == 5 ? parts[1...3].joined(separator: "|") : "?" + row
    }

    private func checkImport(_ made: Made, label: String) throws {
        // A phone with readings of its own (2025, so they never meet the backup's).
        let phone = try RingDatabase(path: path(URL(fileURLWithPath: made.path).lastPathComponent + "-phone.db"))
        let own = [SeriesPoint(ts: WallMinute(iso: "2025-06-01T03:00")!, value: 51),
                   SeriesPoint(ts: WallMinute(iso: "2025-06-01T03:15")!, value: 52)]
        try phone.upsertSeries(kind: "hr", rows: own)
        let phoneBefore = try allRows(phone)
        let rawBefore = try content(phone.connection).raw
        let ledgerBefore = try phone.historyImports().count
        do {
            let report = try phone.importHistory(fromBackupAt: made.path, now: now)
            if let f = made.committedFormat, f > RingSchema.formatVersion {
                XCTFail("C12 \(label): a newer backup was imported (\(report.tables))")
            }
            XCTAssertNotNil(made.committedFormat, "C12 \(label): a damaged backup was imported")
            // A zero-byte file is a database to SQLite, but no backup: none of the required tables.
            XCTAssertNotEqual(made.shape, .emptyFile, "C12 \(label): an empty file was imported as a backup")
            // Every reading of the backup arrived, and the phone's own stayed.
            XCTAssertEqual(try allRows(phone), phoneBefore.merging(made.readings) { mine, _ in mine },
                           "C12 \(label): the imported readings")
            // Every raw reply arrived, whole and in order; the phone numbers ids and batches its own way.
            XCTAssertEqual(try content(phone.connection).raw.map(Self.timeLabelBytes),
                           (rawBefore + made.raw).map(Self.timeLabelBytes), "C12 \(label): the imported raw replies")
        } catch let error as HistoryImportError {
            if let f = made.committedFormat, f > RingSchema.formatVersion {
                XCTAssertEqual(error, .newerFormat(found: f, supported: RingSchema.formatVersion),
                               "C12 \(label): a newer backup refused, but not as newer")
            } else if made.shape == .emptyFile {
                if case .notRingDatabase = error {} else {
                    XCTFail("C12 \(label): an empty backup refused, but not as missing its tables: \(error)")
                }
            } else if made.committedFormat != nil {
                XCTFail("C12 \(label): a sound backup was refused: \(error)")
            }
            XCTAssertEqual(try allRows(phone), phoneBefore, "C12 \(label): a refused import changed the phone")
            XCTAssertEqual(try content(phone.connection).raw, rawBefore, "C12 \(label): a refused import left raw replies")
            XCTAssertEqual(try phone.historyImports().count, ledgerBefore, "C12 \(label): a refused import was logged")
        }
    }
}

/// SplitMix64: the same seed gives the same files on every machine.
struct FormatRng {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    mutating func below(_ n: Int) -> Int { Int(next() % UInt64(max(n, 1))) }
    mutating func bytes(_ n: Int) -> [UInt8] { (0..<n).map { _ in UInt8(truncatingIfNeeded: next()) } }
}
