// RingStore: the phone's ring database. The same tables, rules and queries as the Mac's store.py.
// Source of truth: store.py.
//
// Rules kept from store.py:
// - raw replies go in with a plain INSERT, one new batch number per reply batch, and are never
//   replaced, updated or deleted by the sync;
// - samples are upserted per (kind, ts), so a newer reply for the same slot wins, except that a blank or
//   zero never replaces a real reading; a real reading it replaces is kept in past_samples;
// - a new sleep session replaces every stored session it overlaps or that has its start, with all of its
//   stages, unless it is more than `nightDropLimitMinutes` shorter than one of them (then it is kept in
//   past_sleep as 'refused' and the stored nights stay); each night it replaces is kept in past_sleep;
// - a failed sync run never overwrites a successful run of the same minute;
// - while `withNoDeletes` runs, any DELETE on samples or raw_packets aborts.
import Foundation
import RingTime

/// The file needs recovery and its format could not be read from a private copy (no room for the copy,
/// say). It was never opened for writing, so nothing was changed. The app shows it as "can't open" and
/// tries again later.
public struct RingDatabaseFormatUnknown: Error, Equatable, Sendable {
    public let reason: String
}

/// Read/write connections that refused a newer file and could not be closed safely (no read-only
/// connection could be opened beside them): kept, never closed, so closing can't checkpoint or remove a
/// -wal file a newer version left. Rare; each holds no lock between statements.
final class RefusedConnections: @unchecked Sendable {
    static let shared = RefusedConnections()
    private let lock = NSLock()
    private var kept: [SQLiteConnection] = []

    func keep(_ connection: SQLiteConnection) {
        lock.lock()
        defer { lock.unlock() }
        kept.append(connection)
    }

    var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return kept.count
    }
}

/// One open ring database. Like `SQLiteConnection`, use it from one thread or actor at a time (the
/// type is not `Sendable`); the app keeps one per actor or serial queue.
public final class RingDatabase {
    /// The open connection. Use it for queries RingStore does not offer yet; values always go in as
    /// bindings (`SQL` cannot be built from runtime text).
    public let connection: SQLiteConnection

    /// Opens the database at `path` (":memory:" for a private in-memory one), sets the busy timeout and
    /// brings the schema up to date with additive migrations only. A file in a newer format is refused
    /// (`RingSchemaError.newerFormat`) before it is opened for writing, and `RingSchema.migrate` checks
    /// again under the write lock. See `refuseNewerFormat` for how the format is read without changing the
    /// file, and how the read lock is handed to the write lock.
    public convenience init(path: String) throws {
        try self.init(path: path, probeParent: FileManager.default.temporaryDirectory)
    }

    /// `beforeLook` and `beforeOpen` let tests put another writer between the steps; the app passes neither.
    init(path: String, probeParent: URL, beforeLook: () throws -> Void = {},
         beforeOpen: () throws -> Void = {}) throws {
        // Two opens at once, each holding its look's read lock while it waits for the write lock, would
        // wait for each other. So while the look is held the write lock is asked for without waiting; when
        // it is taken, both connections let go and the whole open starts again, within the busy timeout.
        let deadline = Date().addingTimeInterval(Double(RingSchema.busyTimeoutMilliseconds) / 1000)
        while true {
            do {
                connection = try Self.openChecked(path: path, probeParent: probeParent, beforeLook: beforeLook,
                                                  beforeOpen: beforeOpen)
                return
            } catch let retry as Retry where Date() < deadline {
                _ = retry
                Thread.sleep(forTimeInterval: 0.05)
            } catch is Retry {
                throw SQLiteError.busy
            }
        }
    }

    /// Start the open again: another connection held the write lock while this open held its look's read
    /// lock, or a -journal appeared or changed between the format check and the look.
    struct Retry: Error {}

    private static func openChecked(path: String, probeParent: URL, beforeLook: () throws -> Void,
                                    beforeOpen: () throws -> Void) throws -> SQLiteConnection {
        // The look holds a read transaction from its format check until the read/write
        // connection holds the write lock and has checked the format again (`migrate`'s `locked`): no
        // other writer can commit or leave a journal between the two, so the read/write connection never
        // recovers a newer version's journal in place. The look stays open until this returns: while it
        // is open, closing a read/write connection that refused a newer file is never the last close, so
        // it can't checkpoint or remove a -wal file a newer version committed (WAL readers don't block
        // writers).
        let look = try refuseNewerFormat(path: path, probeParent: probeParent, beforeLook: beforeLook)
        try beforeOpen()
        return try withExtendedLifetime(look) { () throws -> SQLiteConnection in
            // The only reference, so setting it to nil closes the connection there and then.
            var rw: SQLiteConnection? = try SQLiteConnection(path: path)
            do {
                try rw!.setBusyTimeout(milliseconds: look == nil ? RingSchema.busyTimeoutMilliseconds : 0)
                try RingSchema.migrate(rw!) {
                    // The write lock is held and the format passed: the look's read lock can go, and the
                    // writes may wait for other readers again.
                    try look?.execute("COMMIT")
                    try rw!.setBusyTimeout(milliseconds: RingSchema.busyTimeoutMilliseconds)
                }
            } catch let refused as RingSchemaError {
                closeRefused(&rw, path: path, look: look)
                if let look { RefusedConnections.shared.keep(look) }   // never closed: see refuseNewerFormat
                throw refused
            } catch let busy as SQLiteError where look != nil && busy.isBusy {
                // Nothing was written. The look is still open, so this close can't checkpoint anything; the look
                // checked the format under its lock, so closing it after is closing a file in this format.
                rw = nil
                _ = busy
                throw Retry()
            }
            return rw!
        }
    }

    /// Closes a read/write connection that refused a newer file without letting it checkpoint or remove a
    /// -wal file. The look, when there is one, is still open and so keeps `rw` from being the last
    /// connection to close. Without a look (the file needed recovery), a read-only connection is opened
    /// now for that; if even that fails, `rw` is never closed: it is kept for the life of the app, which
    /// is safe (it holds no lock between statements) and leaves the -wal alone.
    private static func closeRefused(_ rw: inout SQLiteConnection?, path: String, look: SQLiteConnection?) {
        if look != nil {
            rw = nil
            return
        }
        var guardLook: SQLiteConnection?
        if let opened = try? SQLiteConnection.openConcurrentReader(path: path),
           (try? opened.scalar("PRAGMA user_version")) != nil {
            guardLook = opened
        }
        guard let guardLook else {
            if let kept = rw { RefusedConnections.shared.keep(kept) }
            rw = nil
            return
        }
        withExtendedLifetime(guardLook) { rw = nil }   // rw closes first, the guard after
    }

    /// Refuses a newer file without opening it for writing, and returns the look, inside a read
    /// transaction, for the caller to keep until its read/write connection holds the write lock.
    ///
    /// 1. The format is read without touching the file: a file with no -wal and no -journal beside it (a
    ///    cleanly closed one, the usual case at launch) is whole on its own and is read with an immutable
    ///    read-only open, which creates nothing beside it. A file with a -wal or -journal, or a clean one
    ///    the immutable open can't read, is read from a recovered private copy (`probeCopy`). A newer file
    ///    is refused here with nothing new beside it; one whose copy can't be made or read is refused as
    ///    `RingDatabaseFormatUnknown`.
    /// 2. The look opens the file and starts a read transaction, and checks the format again under the read
    ///    lock, in case another writer got in after step 1. The look is a read/write connection with
    ///    `query_only` on: on Apple's SQLite a read-only connection holding the read lock makes another
    ///    connection's write lock in this process fail (disk I/O error 3850). Its first read would recover a
    ///    hot journal, so just before it the -journal is compared with the one step 1 saw (whether it
    ///    exists, its size and time): a journal that appeared or changed starts the open again from step 1
    ///    (`Retry`). A journal step 1 saw is one whose recovered copy is in this format, which the read/write
    ///    open would recover anyway. A look that can't be opened is refused as `RingDatabaseFormatUnknown`.
    /// 3. A look that refuses a newer file is kept open, never closed (`RefusedConnections`): as a read/write
    ///    connection, its close could checkpoint or remove a -wal file a newer version left.
    @discardableResult
    static func refuseNewerFormat(path: String, probeParent: URL = FileManager.default.temporaryDirectory,
                                  beforeLook: () throws -> Void = {}) throws -> SQLiteConnection? {
        let fm = FileManager.default
        guard path != ":memory:", fm.fileExists(atPath: path) else { return nil }
        // SQLite names the -wal and -journal after the file a link points to.
        let real = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        let journal = JournalStamp(path: real + "-journal")
        let clean = !journal.exists && !fm.fileExists(atPath: real + "-wal")
        var checked = false
        if clean, let whole = try? SQLiteConnection.openReadOnly(path: path) {
            do {
                try RingSchema.checkFormat(whole)
                checked = true
            } catch let refused as RingSchemaError {
                throw refused
            } catch {
                // Not readable this way: the private copy decides.
            }
        }
        if !checked { try probeCopy(path: path, parent: probeParent) }
        try beforeLook()
        let look: SQLiteConnection
        do {
            look = try SQLiteConnection(path: path)
            try look.setBusyTimeout(milliseconds: RingSchema.busyTimeoutMilliseconds)
            try look.execute("PRAGMA query_only = ON")
        } catch {
            throw RingDatabaseFormatUnknown(reason: "the file could not be opened")
        }
        // Nothing has been read yet, so closing the look here changes nothing.
        guard JournalStamp(path: real + "-journal") == journal else { throw Retry() }
        do {
            try look.execute("BEGIN")
            try RingSchema.checkFormat(look)   // the first read takes the read lock, held until COMMIT
            return look
        } catch let refused as RingSchemaError {
            RefusedConnections.shared.keep(look)
            throw refused
        } catch {
            try? look.execute("ROLLBACK")
            try probeCopy(path: path, parent: probeParent)
            return nil
        }
    }

    /// Whether a -journal exists, and its size and time, to see whether it changed.
    struct JournalStamp: Equatable {
        let exists: Bool
        let size: UInt64
        let modified: Date?

        init(path: String) {
            let attributes = try? FileManager.default.attributesOfItem(atPath: path)
            exists = attributes != nil
            size = (attributes?[.size] as? NSNumber)?.uint64Value ?? 0
            modified = attributes?[.modificationDate] as? Date
        }
    }

    /// The private copy's folder in the app's temporary folder: this and a random id. One left behind by an
    /// app stopped midway is removed at the next launch (`TempCopies.probePrefix`, promise D5).
    public static let probeFolderPrefix = "ring-format-probe-"

    /// Reads the format from a private copy of the file and its -wal or -journal, recovered there. The copy
    /// is made from the file a link points to, and each copied file must be a regular file, so the probe
    /// never leads back to the original. Throws `RingSchemaError` for a newer file, and
    /// `RingDatabaseFormatUnknown` when the copy can't be made, opened or read: the original is then never
    /// opened for writing.
    static func probeCopy(path: String, parent: URL = FileManager.default.temporaryDirectory) throws {
        let fm = FileManager.default
        let real = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        let dir = parent.appendingPathComponent("\(probeFolderPrefix)\(UUID().uuidString)")
        defer { try? fm.removeItem(at: dir) }
        let copy = dir.appendingPathComponent("probe.db").path
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            var pairs = [(real, copy)]
            for side in ["-wal", "-journal"] where fm.fileExists(atPath: real + side) {
                pairs.append((real + side, copy + side))
            }
            for (from, to) in pairs {
                try fm.copyItem(atPath: from, toPath: to)
                let kind = try fm.attributesOfItem(atPath: to)[.type] as? FileAttributeType
                guard kind == .typeRegular else { throw RingDatabaseFormatUnknown(reason: "not a regular file") }
            }
        } catch let unknown as RingDatabaseFormatUnknown {
            throw unknown
        } catch {
            throw RingDatabaseFormatUnknown(reason: "the private copy could not be made")
        }
        do {
            let probe = try SQLiteConnection(path: copy)
            try RingSchema.checkFormat(probe)
        } catch let refused as RingSchemaError {
            throw refused
        } catch {
            throw RingDatabaseFormatUnknown(reason: "the private copy could not be read")
        }
    }

    private init(readOnlyConnection: SQLiteConnection) {
        self.connection = readOnlyConnection
    }

    /// Opens the database file at `path` read-only (`SQLiteConnection.openConcurrentReader`) while the
    /// `RingDatabase` that opened and migrated it writes: the file must be in WAL mode (`enableWAL`).
    /// Nothing is migrated, and every write is refused. A file in a newer format is refused
    /// (`RingSchemaError.newerFormat`), as `open` refuses it.
    public static func openConcurrentReader(path: String) throws -> RingDatabase {
        let connection = try SQLiteConnection.openConcurrentReader(path: path)
        try RingSchema.checkFormat(connection)
        return RingDatabase(readOnlyConnection: connection)
    }

    /// Puts the file in WAL mode (`SQLiteConnection.enableWAL`), so `openConcurrentReader` can read it
    /// while this database writes. Changes no table, row or trigger.
    public func enableWAL() throws {
        try connection.enableWAL()
    }

    /// Copies the -wal file back into the database file and empties it (`SQLiteConnection.checkpointWAL`).
    /// Throws when another connection's read or write kept it from finishing.
    public func checkpointWAL() throws {
        try connection.checkpointWAL()
    }

    /// A fresh in-memory database with the full schema (for tests and previews).
    public static func inMemory() throws -> RingDatabase { try RingDatabase(path: ":memory:") }

    // MARK: - Battery

    /// Adds or replaces the reading for (ts, source).
    public func addBattery(ts: WallMinute, percent: Int, charging: Bool?, source: String) throws {
        try connection.execute("INSERT OR REPLACE INTO battery_log VALUES (?,?,?,?)",
                               [.text(ts.iso), .integer(Int64(percent)), Self.flag(charging), .text(source)])
    }

    /// Battery readings from `since` on (all when nil), oldest first.
    public func batteryHistory(since: WallMinute? = nil) throws -> [BatteryReading] {
        try connection.query("SELECT ts, percent, charging, source FROM battery_log WHERE ts >= ? ORDER BY ts, source",
                             [.text(since?.iso ?? "")]).map { r in
            BatteryReading(ts: r[0].string ?? "", percent: r[1].int,
                           charging: r[2].isNull ? nil : r[2].int != 0, source: r[3].string ?? "")
        }
    }

    // MARK: - Sync runs

    /// Records one sync run. Same-minute runs share a key: a failed run never overwrites a successful
    /// one, and a successful one replaces a failed one. `notesJSON` is stored as given.
    public func recordRun(ts: WallMinute, status: String, battery: Int?, notesJSON: String) throws {
        try connection.execute("""
            INSERT INTO sync_runs (synced_at, battery, notes, status) VALUES (?,?,?,?) \
            ON CONFLICT(synced_at) DO UPDATE SET battery=excluded.battery, notes=excluded.notes, \
            status=excluded.status WHERE COALESCE(sync_runs.status,'ok') != 'ok' OR excluded.status = 'ok'
            """, [.text(ts.iso), SQLValue(battery), .text(notesJSON), .text(status)])
    }

    /// Whether a successful run was recorded at or after `since`.
    public func syncedOK(since: WallMinute) throws -> Bool {
        let n = try connection.scalar(
            "SELECT COUNT(*) FROM sync_runs WHERE synced_at >= ? AND COALESCE(status,'ok')='ok'",
            [.text(since.iso)])?.int ?? 0
        return n > 0
    }

    // MARK: - Samples

    /// Upserts one series; returns the number of rows given. A blank or zero never replaces a real
    /// reading, and a real reading it replaces is kept in past_samples, so a later sync never erases one.
    @discardableResult
    public func upsertSeries(kind: String, rows: [SeriesPoint]) throws -> Int {
        guard !rows.isEmpty else { return 0 }
        let keepSQL: SQL = """
            INSERT OR IGNORE INTO past_samples SELECT kind, ts, value, 'replaced' FROM samples \
            WHERE kind = ? AND ts = ? AND COALESCE(value, 0) <> 0 AND COALESCE(?, 0) <> 0 \
            AND value IS NOT ?
            """
        let upsertSQL: SQL = """
            INSERT INTO samples VALUES (?,?,?) ON CONFLICT (kind, ts) DO UPDATE \
            SET value = excluded.value \
            WHERE COALESCE(excluded.value, 0) <> 0 OR COALESCE(samples.value, 0) = 0
            """
        var seen = Set<WallMinute>()
        seen.reserveCapacity(rows.count)
        var allUnique = true
        for row in rows {
            if !seen.insert(row.ts).inserted {
                allUnique = false
                break
            }
        }
        try connection.transaction {
            let kindValue = SQLValue.text(kind)
            if allUnique {
                var keepRows: [[SQLValue]] = []
                var upsertRows: [[SQLValue]] = []
                keepRows.reserveCapacity(rows.count)
                upsertRows.reserveCapacity(rows.count)
                for row in rows {
                    let ts = SQLValue.text(row.ts.iso)
                    let val = SQLValue.real(row.value)
                    keepRows.append([kindValue, ts, val, val])
                    upsertRows.append([kindValue, ts, val])
                }
                try connection.executeBatch(keepSQL, rows: keepRows)
                try connection.executeBatch(upsertSQL, rows: upsertRows)
            } else {
                for row in rows {
                    let ts = SQLValue.text(row.ts.iso)
                    let val = SQLValue.real(row.value)
                    try connection.execute(keepSQL, [kindValue, ts, val, val])
                    try connection.execute(upsertSQL, [kindValue, ts, val])
                }
            }
        }
        return rows.count
    }

    /// Upserts steps, calories and distance in one transaction; returns the number of slots.
    @discardableResult
    public func upsertSteps(_ rows: [StepRow]) throws -> Int {
        try connection.transaction {
            try upsertSeries(kind: "steps", rows: rows.map { SeriesPoint(ts: $0.start, value: Double($0.steps)) })
            try upsertSeries(kind: "calories", rows: rows.compactMap { row in
                row.calories.map { SeriesPoint(ts: row.start, value: Double($0)) }
            })
            try upsertSeries(kind: "distance", rows: rows.map { SeriesPoint(ts: $0.start, value: Double($0.distance)) })
        }
        return rows.count
    }

    /// A stored night's stages as one text (past_sleep.stages): ts|stage|minutes, joined by ';'
    /// (store.py's night_stages_text).
    public func nightStagesText(start: String) throws -> String {
        try connection.query("SELECT ts, stage, minutes FROM sleep_stages WHERE session=? ORDER BY ts",
                             [.text(start)])
            .map { "\($0[0].string ?? "")|\($0[1].string ?? "")|\($0[2].int.map(String.init) ?? "")" }
            .joined(separator: ";")
    }

    /// A night as past_sleep keeps it: start, end, wake day and stages text (store.py's stored_night).
    public struct PastNight: Equatable {
        public var start: String
        public var end: String
        public var wakeDay: String
        public var stages: String
    }

    /// The stored night that starts at `start`, or nil.
    public func storedNight(start: String) throws -> PastNight? {
        guard let row = try connection.query("SELECT start, end, wake_day FROM sleep_sessions WHERE start=?",
                                             [.text(start)]).first else { return nil }
        return PastNight(start: row[0].string ?? "", end: row[1].string ?? "", wakeDay: row[2].string ?? "",
                         stages: try nightStagesText(start: start))
    }

    /// A night sent again is refused when it is more than this many minutes shorter than a stored night it
    /// would replace (store.py's NIGHT_DROP_LIMIT_MINUTES).
    public static let nightDropLimitMinutes = 30

    /// Whole minutes from `start` to `end` (ISO texts), as SQLite rounds them.
    private func nightMinutes(start: String, end: String) throws -> Int {
        if let startMinute = WallMinute(iso: start), let endMinute = WallMinute(iso: end) {
            return endMinute.minutes(since: startMinute)
        }
        return try connection.scalar("SELECT CAST(ROUND((julianday(?) - julianday(?)) * 1440) AS INTEGER)",
                                     [.text(end), .text(start)])?.int ?? 0
    }

    /// The new night as `storedNight` would read it back: stage starts filled in, the last copy of a start wins.
    private func newNight(_ s: SleepSession) -> PastNight {
        var stages: [String: (String, Int)] = [:]
        var t: WallMinute? = s.start
        for stage in s.stages {
            guard let ts = stage.start ?? t else { break }
            stages[ts.iso] = (stage.stage, stage.minutes)
            t = ts.adding(minutes: stage.minutes)
        }
        let text = stages.keys.sorted().map { "\($0)|\(stages[$0]!.0)|\(stages[$0]!.1)" }.joined(separator: ";")
        return PastNight(start: s.start.iso, end: s.end.iso, wakeDay: s.wakeDay.iso, stages: text)
    }

    /// Adds a night to past_sleep; a night already there keeps its first reason (store.py's keep_past_night).
    public func keepPastNight(_ night: PastNight, why: String) throws {
        try connection.execute("INSERT OR IGNORE INTO past_sleep VALUES (?,?,?,?,?)",
                               [.text(night.start), .text(night.end), .text(night.wakeDay), .text(night.stages),
                                .text(why)])
    }

    /// Stores sleep sessions. The ring re-sends recent nights on every sync, sometimes with a revised
    /// start or end, so a new session replaces any stored session it overlaps or that has the same start,
    /// with all of that session's stages. Each night it replaces is kept in past_sleep, unless the new
    /// copy is the same night again. A copy more than `nightDropLimitMinutes` shorter than a night it would
    /// replace is refused (kept in past_sleep only), so a cut-off copy never erases a whole night.
    /// Returns the number given.
    @discardableResult
    public func upsertSleep(_ sessions: [SleepSession]) throws -> Int {
        try connection.transaction {
            for s in sessions {
                let sid = s.start.iso
                let stale = try connection.query(
                    "SELECT start FROM sleep_sessions WHERE start = ? OR (start < ? AND end > ?)",
                    [.text(sid), .text(s.end.iso), .text(sid)]).compactMap { $0.first }
                let replaced = try stale.compactMap { try $0.string.flatMap { try storedNight(start: $0) } }
                let incoming = newNight(s)
                if stale.count == 1 && replaced.count == 1 && replaced[0] == incoming {
                    continue
                }
                let newLength = s.end.minutes(since: s.start)
                if try replaced.contains(where: {
                    try nightMinutes(start: $0.start, end: $0.end) - newLength > Self.nightDropLimitMinutes
                }) {
                    try keepPastNight(incoming, why: "refused")
                    continue
                }
                for old in stale {
                    try connection.execute("DELETE FROM sleep_stages WHERE session=?", [old])
                    try connection.execute("DELETE FROM sleep_sessions WHERE start=?", [old])
                }
                try connection.execute("INSERT OR REPLACE INTO sleep_sessions VALUES (?,?,?)",
                                       [.text(sid), .text(s.end.iso), .text(s.wakeDay.iso)])
                var stageRows: [[SQLValue]] = []
                stageRows.reserveCapacity(s.stages.count)
                var t: WallMinute? = s.start
                for stage in s.stages {
                    guard let ts = stage.start ?? t else { break }   // only past 9999-12-31
                    stageRows.append([.text(sid), .text(ts.iso), .text(stage.stage),
                                      .integer(Int64(stage.minutes))])
                    t = ts.adding(minutes: stage.minutes)
                }
                try connection.executeBatch("INSERT OR REPLACE INTO sleep_stages VALUES (?,?,?,?)",
                                            rows: stageRows)
                let now = try storedNight(start: sid)
                for night in replaced where night != now {
                    try keepPastNight(night, why: "replaced")
                }
            }
        }
        return sessions.count
    }

    // MARK: - Raw packets

    /// Stores one reply batch verbatim, every time, as binary BLOBs (half the size of the spaced hex text
    /// older rows hold; `rawPackets()` reads both), with a plain INSERT per packet. Each call gets its own
    /// batch number (one more than the largest so far), so a re-parse replays batches exactly as received.
    /// A reply identical to the one before is stored too: when the ring said it, and how often, is part of
    /// the record. Returns the batch number.
    @discardableResult
    public func addRaw(syncedAt: WallMinute, label: String, packets: [[UInt8]]) throws -> Int64 {
        let syncedISO = syncedAt.iso
        return try connection.transaction { () throws -> Int64 in
            let batch = try connection.scalar("SELECT COALESCE(MAX(batch), 0) + 1 FROM raw_packets")?.int ?? 1
            let bindings = packets.map { packet in
                [SQLValue.text(syncedISO), SQLValue.text(label), SQLValue.blob(packet),
                 SQLValue.integer(Int64(batch))]
            }
            try connection.executeBatch(
                "INSERT INTO raw_packets (synced_at,label,hex,batch) VALUES (?,?,?,?)",
                rows: bindings
            )
            return Int64(batch)
        }
    }

    /// Every raw_packets row in id order.
    public func rawPackets() throws -> [RawPacketRow] {
        try connection.query("SELECT id, synced_at, label, hex, batch FROM raw_packets ORDER BY id").map { r in
            let hex: String
            let payload: [UInt8]?
            if case .blob(let bytes) = r[3] {
                hex = PacketHex.encode(bytes)
                payload = bytes
            } else {
                hex = r[3].string ?? ""
                payload = nil
            }
            return RawPacketRow(id: Int64(r[0].int ?? 0), syncedAt: r[1].string ?? "", label: r[2].string ?? "",
                                hex: hex, batch: r[4].int.map { Int64($0) }, payload: payload)
        }
    }

    // MARK: - Reading

    /// The `kind` series from `start` (inclusive) to `end` (exclusive), oldest first.
    public func series(kind: String, start: WallMinute, end: WallMinute) throws -> [SeriesPoint] {
        try connection.query("SELECT ts, value FROM samples WHERE kind=? AND ts>=? AND ts<? ORDER BY ts",
                             [.text(kind), .text(start.iso), .text(end.iso)]).compactMap { r in
            guard let ts = Self.minute(r[0]), let v = r[1].double else { return nil }
            return SeriesPoint(ts: ts, value: v)
        }
    }

    /// Several `kinds` from `start` (inclusive) to `end` (exclusive), oldest first within each kind.
    /// Reads all requested kinds in one query instead of one query per kind.
    public func series(kinds: [String], start: WallMinute, end: WallMinute) throws -> [String: [SeriesPoint]] {
        var out: [String: [SeriesPoint]] = [:]
        guard !kinds.isEmpty else { return out }
        for kind in kinds { out[kind] = [] }
        let placeholders = Array(repeating: "?", count: kinds.count).joined(separator: ",")
        let sql = SQL(trusted: "SELECT kind, ts, value FROM samples WHERE kind IN (\(placeholders)) AND ts>=? AND ts<? ORDER BY kind, ts")
        var bindings = kinds.map(SQLValue.text)
        bindings.append(.text(start.iso))
        bindings.append(.text(end.iso))
        for r in try connection.query(sql, bindings) {
            guard let kind = r[0].string, let ts = Self.minute(r[1]), let v = r[2].double else { continue }
            out[kind, default: []].append(SeriesPoint(ts: ts, value: v))
        }
        return out
    }

    /// For every wake day in `startDay...endDay` (inclusive), the session `sleepForDay(_:)` gives for it
    /// (the longest that ended that day, with its stages), in 2 queries instead of 2 a day. Days without
    /// one are left out.
    public func sleepSessions(from startDay: RingDay, to endDay: RingDay) throws -> [RingDay: SleepSession] {
        let rows = try connection.query("""
            SELECT wake_day, start, end FROM sleep_sessions \
            WHERE wake_day >= ? AND wake_day <= ? \
            ORDER BY wake_day, julianday(end)-julianday(start) DESC, rowid
            """, [.text(startDay.iso), .text(endDay.iso)])
        // A day's first row is the one `sleepForDay` takes (of equal lengths, the one stored first, as its
        // own query gives). When that row's times do not read, the day has no night, as there.
        var winners: [(day: RingDay, startText: String, start: WallMinute, end: WallMinute)] = []
        var seenDays = Set<RingDay>()
        for r in rows {
            guard let dayText = r[0].string, let day = RingDay(iso: dayText), day.iso == dayText,
                  seenDays.insert(day).inserted else { continue }
            guard let startText = r[1].string, let start = Self.minute(r[1]),
                  let end = Self.minute(r[2]) else { continue }
            winners.append((day, startText, start, end))
        }
        guard !winners.isEmpty else { return [:] }
        let minStart = winners.map(\.startText).min()!
        let maxStart = winners.map(\.startText).max()!
        let stageRows = try connection.query("""
            SELECT session, ts, stage, minutes FROM sleep_stages \
            WHERE session >= ? AND session <= ? ORDER BY session, ts
            """, [.text(minStart), .text(maxStart)])
        var stagesBySession: [String: [SleepStage]] = [:]
        for r in stageRows {
            guard let session = r[0].string, let ts = Self.minute(r[1]) else { continue }
            stagesBySession[session, default: []].append(
                SleepStage(start: ts, stage: r[2].string ?? "", minutes: r[3].int ?? 0)
            )
        }
        var out: [RingDay: SleepSession] = [:]
        for w in winners {
            out[w.day] = SleepSession(start: w.start, end: w.end, stages: stagesBySession[w.startText] ?? [])
        }
        return out
    }

    /// The longest sleep session that ended on `day`, with its stages, or nil.
    public func sleepForDay(_ day: RingDay) throws -> SleepSession? {
        guard let row = try connection.query("""
            SELECT start, end FROM sleep_sessions WHERE wake_day=? \
            ORDER BY julianday(end)-julianday(start) DESC LIMIT 1
            """, [.text(day.iso)]).first,
              let start = Self.minute(row[0]), let end = Self.minute(row[1]) else { return nil }
        let stages = try connection.query("SELECT ts, stage, minutes FROM sleep_stages WHERE session=? ORDER BY ts",
                                          [row[0]]).compactMap { r -> SleepStage? in
            guard let ts = Self.minute(r[0]) else { return nil }
            return SleepStage(start: ts, stage: r[1].string ?? "", minutes: r[2].int ?? 0)
        }
        return SleepSession(start: start, end: end, stages: stages)
    }

    /// Whether any sample or sleep session is stored.
    public func hasReadings() throws -> Bool {
        try connection.scalar("""
            SELECT EXISTS(SELECT 1 FROM samples) OR EXISTS(SELECT 1 FROM sleep_sessions)
            """)?.int == 1
    }

    // store.py's day_metrics is not here: its one port is RingScores' `DayMetrics.compute` (with
    // Python's compensated float sum), which `RingHistory.metrics(for:)` runs over `series` and
    // `sleepForDay`. A second copy here would drift from the Mac in the last digit.

    // MARK: - Morning notes

    /// Adds or replaces the note for its day, every column at once.
    public func saveNote(_ note: MorningNote) throws {
        try connection.execute("""
            INSERT OR REPLACE INTO morning_notes \
            (day,created_at,facts,note_values,plain,fixed,source,ai_text,reason,sent,sent_instructions,sent_at) \
            VALUES (?,?,?,?,?,?,?,?,?,?,?,?)
            """, [.text(note.day.iso), .text(note.createdAt.iso), .text(note.facts), .text(note.noteValues),
                  .text(note.plain), .text(note.fixed), .text(note.source), SQLValue(note.aiText),
                  .text(note.reason), SQLValue(note.sent), SQLValue(note.sentInstructions), SQLValue(note.sentAt)])
    }

    /// The note for `day`, or nil.
    public func note(for day: RingDay) throws -> MorningNote? {
        guard let r = try connection.query("""
            SELECT day,created_at,facts,note_values,plain,fixed,source,ai_text,reason,sent,sent_instructions,sent_at \
            FROM morning_notes WHERE day=?
            """, [.text(day.iso)]).first,
              let d = r[0].string.flatMap(RingDay.init(iso:)), let created = Self.minute(r[1]) else { return nil }
        return MorningNote(day: d, createdAt: created, facts: r[2].string ?? "", noteValues: r[3].string ?? "",
                           plain: r[4].string ?? "", fixed: r[5].string ?? "", source: r[6].string ?? "",
                           aiText: r[7].string, reason: r[8].string ?? "", sent: r[9].string,
                           sentInstructions: r[10].string, sentAt: r[11].string)
    }

    // MARK: - Link log

    /// link_log rows from `since` on: (minute, linked), linked nil when unknown.
    public func linkSamples(since: WallMinute) throws -> [(ts: WallMinute, linked: Int?)] {
        try connection.query("SELECT ts, linked FROM link_log WHERE ts >= ? ORDER BY ts", [.text(since.iso)])
            .compactMap { r in Self.minute(r[0]).map { (ts: $0, linked: r[1].int) } }
    }

    // MARK: - Safety

    /// How many `withNoDeletes` calls are running (they may nest).
    private var noDeletesDepth = 0

    /// Whether the no-deletes triggers are in force (inside `withNoDeletes`).
    public var deletesBlocked: Bool { noDeletesDepth > 0 }

    /// Runs `body` while any DELETE on samples or raw_packets, and any UPDATE of raw_packets, aborts.
    /// The triggers are TEMP (this connection only) and are removed when the outermost call ends,
    /// even on error; a nested call keeps the outer protection. Upserts on the same (kind, ts) still
    /// work: REPLACE does not fire delete triggers while recursive_triggers is off. The sync runs inside
    /// this (`RingHistory.record` and `RingHistory.syncSession`), so it can only ever add or update data.
    public func withNoDeletes<T>(_ body: () throws -> T) throws -> T {
        try enterNoDeletes()
        defer { leaveNoDeletes() }
        return try body()
    }

    /// The same for an asynchronous body (the phone's sync engine waits for the ring between replies).
    /// It runs on the caller's actor (`isolation`), like every other use of this connection, and the
    /// triggers stay in force across every suspension until the outermost call ends.
    public func withNoDeletesAsync<T>(isolation: isolated (any Actor)? = #isolation,
                                      _ body: () async throws -> T) async throws -> T {
        try enterNoDeletes()
        defer { leaveNoDeletes() }
        return try await body()
    }

    /// Starts one `withNoDeletes` level: the outermost one creates the TEMP triggers.
    private func enterNoDeletes() throws {
        if noDeletesDepth > 0 {
            noDeletesDepth += 1
            return
        }
        do {
            try connection.execute("PRAGMA recursive_triggers = OFF")
            try connection.execute("""
                CREATE TEMP TRIGGER IF NOT EXISTS guard_samples BEFORE DELETE ON main.samples \
                BEGIN SELECT RAISE(ABORT, 'sync may not delete from samples'); END
                """)
            try connection.execute("""
                CREATE TEMP TRIGGER IF NOT EXISTS guard_raw_packets BEFORE DELETE ON main.raw_packets \
                BEGIN SELECT RAISE(ABORT, 'sync may not delete from raw_packets'); END
                """)
            try connection.execute("""
                CREATE TEMP TRIGGER IF NOT EXISTS guard_raw_packets_update BEFORE UPDATE ON main.raw_packets \
                BEGIN SELECT RAISE(ABORT, 'sync may not update raw_packets'); END
                """)
        } catch {
            dropNoDeletesTriggers()
            throw error
        }
        noDeletesDepth = 1
    }

    /// Ends one `withNoDeletes` level: the outermost one removes the triggers.
    private func leaveNoDeletes() {
        noDeletesDepth -= 1
        if noDeletesDepth <= 0 {
            noDeletesDepth = 0
            dropNoDeletesTriggers()
        }
    }

    private func dropNoDeletesTriggers() {
        try? connection.execute("DROP TRIGGER IF EXISTS temp.guard_samples")
        try? connection.execute("DROP TRIGGER IF EXISTS temp.guard_raw_packets")
        try? connection.execute("DROP TRIGGER IF EXISTS temp.guard_raw_packets_update")
    }

    /// Whether PRAGMA integrity_check says "ok".
    public func integrityOK() throws -> Bool {
        try connection.scalar("PRAGMA integrity_check")?.string == "ok"
    }

    // MARK: - Helpers

    private static func flag(_ value: Bool?) -> SQLValue {
        value.map { .integer($0 ? 1 : 0) } ?? .null
    }

    /// A stored timestamp as a minute; text with seconds is accepted and the seconds dropped.
    static func minute(_ value: SQLValue) -> WallMinute? {
        guard let text = value.string else { return nil }
        return WallMinute(iso: text) ?? WallSecond(iso: text)?.minute
    }
}

/// A database belongs to one thread or actor at a time (see `SQLiteConnection`).
@available(*, unavailable)
extension RingDatabase: Sendable {}
