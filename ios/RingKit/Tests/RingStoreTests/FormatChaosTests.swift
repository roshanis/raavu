// RingStoreTests: the chaos loop's round 4 (0.6.0), rule C12. Ring database files in random states (a
// format number from far below to far above this version's, the number committed only in a -wal file or
// behind a hot rollback journal, a torn -wal tail, a stale -shm, a damaged file) are opened as the phone
// opens them: as its own database, as a reader beside the writer, and as a backup to import.
// Rule C12: a file whose committed format is newer than this version's is refused as newer, and none of its
// bytes (the file, its -wal and its -journal) change; a file whose committed format is this version's or
// older opens with every committed reading, numbered as this version's format; a file that can't be opened
// is never changed; nothing is left in the temporary folder. Synthetic values only.
// CHAOS_ROUNDS and CHAOS_SEED (environment) run a longer or different loop, as in ChaosLoopTests: 40 rounds
// here is 400 files.
import Foundation
import XCTest
import RingTime
@testable import RingStore
#if canImport(SQLite3)
import SQLite3
#else
import CSQLite
#endif

final class FormatChaosTests: XCTestCase {
    private var dir: URL!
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
        case walTornTail      // committed format in the -wal, then a spilled, uncommitted change to another
        case hotJournal       // rollback mode, the writer stopped mid-change: the committed format is the old one
        case garbage          // random bytes
        case truncated        // the first part of a sound file
        case emptyFile        // zero bytes
    }

    struct Made {
        var path: String
        var shape: Shape
        var committedFormat: Int?        // nil: not a database
        var readings: [String: Double]   // ts -> heart rate committed
    }

    func test_C12_formatChaos() throws {
        var rng = FormatRng(seed: seed)
        var counts: [String: Int] = [:]
        let tempBefore = Self.probeLeftovers()
        for round in 0..<rounds {
            let shape = Shape.allCases[rng.below(Shape.allCases.count)]
            let format = Self.formats[rng.below(Self.formats.count)]
            let made = try make(shape, format: format, round: round, rng: &rng)
            let label = "round \(round) seed \(seed): \(shape.rawValue), format \(format)"
            let outcome = try check(made, label: label, rng: &rng)
            counts[outcome, default: 0] += 1
        }
        XCTAssertEqual(Self.probeLeftovers(), tempBefore, "C12: a format probe left a folder in the temporary folder")
        print("FormatChaos: \(rounds) files, \(counts.sorted { $0.key < $1.key })")
        // Every outcome came up at least once, so the loop really tried each.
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

    /// A sound ring database written by this version, then given `format`, with `count` readings.
    private func base(_ name: String, readings count: Int, rng: inout FormatRng) throws -> (String, [String: Double]) {
        let p = path(name)
        var readings: [String: Double] = [:]
        do {
            let db = try RingDatabase(path: p)
            var rows: [SeriesPoint] = []
            for i in 0..<count {
                let v = Double(40 + rng.below(120))
                readings[ts(i)] = v
                rows.append(SeriesPoint(ts: WallMinute(iso: ts(i))!, value: v))
            }
            try db.upsertSeries(kind: "hr", rows: rows)
        }
        return (p, readings)
    }

    private func setFormat(_ value: Int, _ db: SQLiteConnection) throws {
        try db.execute(SQL(trusted: "PRAGMA user_version = \(value)"))
    }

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
            return Made(path: p, shape: shape, committedFormat: format, readings: readings)
        case .walCheckpointed:
            let (p, readings) = try base("\(name).db", readings: n, rng: &rng)
            do {
                let db = try SQLiteConnection(path: p)
                try db.execute("PRAGMA journal_mode = WAL")
                try setFormat(format, db)
            }
            return Made(path: p, shape: shape, committedFormat: format, readings: readings)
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
            readings[extra] = 77
            if shape == .walTornTail {
                // A spilled, uncommitted change: another format and many rows, never committed.
                try writer.execute("PRAGMA cache_size = 1")
                try writer.execute("BEGIN IMMEDIATE")
                let other = Self.formats[rng.below(Self.formats.count)]
                try setFormat(other, writer)
                for i in 0..<2000 {
                    try writer.execute(SQL(trusted: "INSERT INTO samples (kind, ts, value) VALUES ('hr', 'torn-\(i)', 1)"))
                }
            }
            let p = path("\(name).db")
            let withShm = shape == .walWithShm || shape == .walTornTail
            try copy(live, p, sides: withShm ? ["-wal", "-shm"] : ["-wal"])
            if shape == .walTornTail { try writer.execute("ROLLBACK") }
            if shape == .walStaleShm {
                try Data(rng.bytes(32_768)).write(to: URL(fileURLWithPath: p + "-shm"))
            }
            _ = writer
            return Made(path: p, shape: shape, committedFormat: format, readings: readings)
        case .hotJournal:
            let (live, readings) = try base("\(name)-live.db", readings: n, rng: &rng)
            let writer = try SQLiteConnection(path: live)
            try writer.execute("PRAGMA journal_mode = DELETE")
            try setFormat(format, writer)
            try writer.execute("PRAGMA cache_size = 1")
            try writer.execute("BEGIN IMMEDIATE")
            let other = Self.formats[rng.below(Self.formats.count)]
            try setFormat(other, writer)
            for i in 0..<3000 {
                try writer.execute(SQL(trusted: "INSERT INTO samples (kind, ts, value) VALUES ('hr', 'hot-\(i)', 1)"))
            }
            let p = path("\(name).db")
            try copy(live, p, sides: ["-journal"])
            try writer.execute("ROLLBACK")
            guard FileManager.default.fileExists(atPath: p + "-journal") else {
                throw XCTSkip("the writer did not spill to the file")
            }
            return Made(path: p, shape: shape, committedFormat: format, readings: readings)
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

    private func check(_ made: Made, label: String, rng: inout FormatRng) throws -> String {
        let p = made.path
        let before = snapshot(p)
        // The backup import reads a single file (immutable): only single-file shapes are imported.
        let single = [.plain, .walCheckpointed, .garbage, .truncated, .emptyFile].contains(made.shape)
        if single, rng.below(2) == 0 {
            try checkImport(made, label: label)
            XCTAssertEqual(snapshot(p), before, "C12 \(label): importing the backup changed it")
        }

        let committed = made.committedFormat
        if let f = committed, f > RingSchema.formatVersion {
            if [.walWithShm, .walCheckpointed, .walTornTail].contains(made.shape) {
                XCTAssertThrowsError(try RingDatabase.openConcurrentReader(path: p), "C12 \(label): the reader opened a newer file") { error in
                    XCTAssertEqual(error as? RingSchemaError, .newerFormat(found: f, supported: RingSchema.formatVersion),
                                   "C12 \(label): the reader's error")
                }
                XCTAssertEqual(snapshot(p), before, "C12 \(label): the reader changed a newer file")
            }
            XCTAssertThrowsError(try RingDatabase(path: p), "C12 \(label): a newer file was opened") { error in
                XCTAssertEqual(error as? RingSchemaError, .newerFormat(found: f, supported: RingSchema.formatVersion),
                               "C12 \(label): refused, but not as newer")
            }
            XCTAssertEqual(snapshot(p), before, "C12 \(label): refusing a newer file changed it")
            return "refused newer"
        }

        let opened: RingDatabase
        do {
            opened = try RingDatabase(path: p)
        } catch {
            XCTAssertFalse(error is RingSchemaError, "C12 \(label): refused as newer: \(error)")
            XCTAssertNil(committed, "C12 \(label): a sound file of format \(committed ?? 0) did not open: \(error)")
            XCTAssertEqual(snapshot(p), before, "C12 \(label): a file that could not be opened was changed")
            return "not a database"
        }
        guard committed != nil else {
            // A damaged file that SQLite opened anyway: it must not be passed off as sound and numbered.
            let ok = (try? opened.connection.scalar("PRAGMA integrity_check")?.string) ?? "error"
            if ok != "ok" {
                XCTAssertEqual(snapshot(p), before, "C12 \(label): a damaged file was opened and written to")
            }
            return "damaged, opened"
        }
        let db = opened.connection
        XCTAssertEqual(try RingSchema.storedFormat(db), RingSchema.formatVersion, "C12 \(label): not numbered")
        XCTAssertEqual(try db.scalar("PRAGMA integrity_check")?.string, "ok", "C12 \(label): integrity")
        var stored: [String: Double] = [:]
        for row in try db.query("SELECT ts, value FROM samples WHERE kind = 'hr'") {
            if let t = row[0].string, let v = row[1].double { stored[t] = v }
        }
        XCTAssertEqual(stored, made.readings, "C12 \(label): the committed readings are not what was saved")
        return "opened"
    }

    private func checkImport(_ made: Made, label: String) throws {
        let phone = try RingDatabase(path: path(URL(fileURLWithPath: made.path).lastPathComponent + "-phone.db"))
        let rowsBefore = try phone.connection.scalar("SELECT COUNT(*) FROM samples")?.int
        do {
            let report = try phone.importHistory(fromBackupAt: made.path, now: now)
            if let f = made.committedFormat, f > RingSchema.formatVersion {
                XCTFail("C12 \(label): a newer backup was imported (\(report.tables))")
            }
            XCTAssertNotNil(made.committedFormat, "C12 \(label): a damaged backup was imported")
        } catch let error as HistoryImportError {
            if let f = made.committedFormat, f > RingSchema.formatVersion {
                XCTAssertEqual(error, .newerFormat(found: f, supported: RingSchema.formatVersion),
                               "C12 \(label): a newer backup refused, but not as newer")
            } else if made.committedFormat != nil, made.shape != .emptyFile {
                XCTFail("C12 \(label): a sound backup was refused: \(error)")
            }
            XCTAssertEqual(try phone.connection.scalar("SELECT COUNT(*) FROM samples")?.int, rowsBefore,
                           "C12 \(label): a refused import changed the phone")
        }
    }

    private static func probeLeftovers() -> Set<String> {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: FileManager.default.temporaryDirectory.path)) ?? []
        return Set(names.filter { $0.hasPrefix("ring-format-probe-") || $0.hasPrefix("ring-import-gz-") })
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

extension FormatChaosTests {
    /// The private copy for reading a file that needs recovery can't be made (the temporary folder is full or
    /// missing): a newer file behind a hot journal must still be refused untouched.
    func test_C12_newerFileNeedingRecoveryWhenNoCopyCanBeMade() throws {
        var rng = FormatRng(seed: seed)
        let made = try make(.hotJournal, format: 2, round: 9000, rng: &rng)
        let before = snapshot(made.path)
        let saved = ProcessInfo.processInfo.environment["TMPDIR"]
        // A file where the folder should be: nothing can be made under it, also as root.
        let blocker = dir.appendingPathComponent("no-such-folder")
        try Data([1]).write(to: blocker)
        setenv("TMPDIR", blocker.appendingPathComponent("inner").path, 1)
        defer { if let saved { setenv("TMPDIR", saved, 1) } else { unsetenv("TMPDIR") } }
        try XCTSkipUnless(FileManager.default.temporaryDirectory.path.contains("no-such-folder"),
                          "this platform's temporary folder does not follow TMPDIR")
        // Finding 5: the read/write open used to recover the original (playing a newer file's journal back
        // and removing it) and only then refuse it. Now the open stops before it: the format is unknown,
        // so it is "could not be opened" (tried again at the next open), and nothing changes.
        XCTAssertThrowsError(try RingDatabase(path: made.path)) { error in
            XCTAssertEqual((error as? SQLiteError)?.code, SQLITE_CANTOPEN, "\(error)")
        }
        XCTAssertEqual(snapshot(made.path), before, "C12: with no room for the copy, refusing changed a newer file")
        // The same for a file of this version's format: not opened while the copy can't be made ...
        let current = try make(.hotJournal, format: RingSchema.formatVersion, round: 9001, rng: &rng)
        let currentBefore = snapshot(current.path)
        XCTAssertThrowsError(try RingDatabase(path: current.path))
        XCTAssertEqual(snapshot(current.path), currentBefore)
        // ... and opened, recovered, with every reading, once there is room again.
        if let saved { setenv("TMPDIR", saved, 1) } else { unsetenv("TMPDIR") }
        let db = try RingDatabase(path: current.path)
        XCTAssertEqual(try db.connection.scalar("SELECT COUNT(*) FROM samples WHERE kind = 'hr'")?.int,
                       current.readings.count)
    }
}
