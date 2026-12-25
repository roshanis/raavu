// RingIngest: store raw replies, decode them into rows, and re-parse all history by batch.
// Source of truth: ingest.py (ingest() and reparse()).
import RingStore
import RingTime

/// Why one batch could not be ingested.
public enum IngestError: Error, Equatable, CustomStringConvertible {
    /// A "hr:", "hrv:" or "stress:" label without a valid day.
    case badLabel(String)
    /// A stored raw_packets.hex that is not hex text.
    case badHex(id: Int64)
    /// A stored synced_at that is not "YYYY-MM-DDTHH:MM[:SS]".
    case badTime(String)

    public var description: String {
        switch self {
        case .badLabel(let label): return "IngestError: bad label \(label)"
        case .badHex(let id): return "IngestError: raw packet \(id) is not hex text"
        case .badTime(let text): return "IngestError: \(text) is not a time"
        }
    }
}

/// One reply batch as stored: the rows of one `addRaw` call (or, for rows stored before batch numbers,
/// one contiguous run of the same synced_at and label).
public struct RawBatch: Hashable, Sendable {
    /// The batch number; nil for older rows grouped by contiguous (synced_at, label).
    public var batch: Int64?
    public var syncedAt: String
    public var label: String
    /// The packets in id order; nil when a row's hex text was unreadable.
    public var packets: [[UInt8]]?
    /// The first raw_packets id of the batch.
    public var firstID: Int64
}

/// The result of a re-parse: rows written per kind, and one message per batch that failed.
public struct ReparseResult: Equatable, Sendable {
    public var totals: [String: Int]
    public var errors: [String]
}

/// Turns labelled raw replies into stored rows. Shared by the live sync and the full re-parse, so a
/// decoder fix can be replayed over all history.
public struct RingIngestor {
    /// Sample kinds rebuilt by a re-parse. Battery samples are never touched.
    public static let derivedKinds = ["steps", "calories", "distance", "hr", "hrv", "stress", "spo2", "temp"]

    /// V2 frame type bytes ingest routes on (byte 1 of a frame).
    static let frameSpO2: UInt8 = 0x2A
    static let frameTemperature: UInt8 = 0x25
    static let frameSleep: UInt8 = 0x27

    public let store: RingDatabase
    public let decoder: RingReplyDecoding

    public init(store: RingDatabase, decoder: RingReplyDecoding) {
        self.store = store
        self.decoder = decoder
    }

    /// A reading or night dated more than this many minutes after the reply arrived came from a wrong
    /// ring clock: it is not stored (the raw reply still is). As ingest.FUTURE_LIMIT.
    public static let futureLimitMinutes = WallMinute.perDay

    /// A reading, 15-minute activity slot or night that ended more than 30 days before the reply arrived came from a stale or corrupt ring
    /// clock (e.g. a dead-battery reset to 2000-01-01 or a corrupt 255-day offset): it is excluded from
    /// `samples` / `sleep_sessions` and quarantined in `past_samples` / `past_sleep` (`why = "stale"`),
    /// while the raw reply is kept verbatim in `raw_packets`. As ingest.PAST_LIMIT.
    public static let pastLimitMinutes = 30 * WallMinute.perDay

    /// The lowest and highest value a body can give, per kind (inclusive), as ingest.PLAUSIBLE. Far wider
    /// than any real reading, so only firmware nonsense is left out (found by the chaos loop,
    /// docs/CHAOS.md). Steps and distance are per 15-minute slot. The raw reply is still kept.
    public static let plausible: [String: ClosedRange<Double>] = [
        "hr": 25...230, "hrv": 1...300, "stress": 0...100, "spo2": 50...100, "temp": 20...42,
        "steps": 0...6000, "distance": 0...10000,
    ]
    /// A night is left out when its stages add up to more than this, or to more than twice its length
    /// plus an hour (ingest.MAX_NIGHT_MINUTES).
    public static let maxNightMinutes = WallMinute.perDay

    /// `rows` without the readings outside `plausible[kind]`.
    public static func plausible(_ kind: String, _ rows: [SeriesPoint]) -> [SeriesPoint] {
        guard let range = plausible[kind] else { return rows }
        return rows.filter { range.contains($0.value) }
    }

    /// Step slots whose steps and distance a body can give (the whole slot goes otherwise).
    public static func plausibleSteps(_ rows: [StepRow]) -> [StepRow] {
        rows.filter { (plausible["steps"]!).contains(Double($0.steps)) && (plausible["distance"]!).contains(Double($0.distance)) }
    }

    /// Nights whose stages fit (ingest.plausible_nights).
    public static func plausibleNights(_ nights: [SleepSession]) -> [SleepSession] {
        nights.filter { night in
            let length = max(0, night.end.minutes(since: night.start))
            let staged = night.stages.reduce(0) { $0 + $1.minutes }
            return staged <= maxNightMinutes && staged <= 2 * length + 60
        }
    }

    /// When an activity slot ends: it counts 15 minutes, as a night counts until it ends (ingest.slot_end).
    static func slotEnd(_ row: StepRow) -> WallMinute { row.start.adding(minutes: 15) ?? row.start }

    /// `rows` without the ones dated more than `futureLimitMinutes` after `at`.
    public static func notFuture<Row>(_ rows: [Row], at: WallMinute, when: (Row) -> WallMinute) -> [Row] {
        rows.filter { when($0).minutes(since: at) <= futureLimitMinutes }
    }

    /// Splits `rows` against `[at - pastLimitMinutes, at + futureLimitMinutes]`: rows whose `pastEnd`
    /// is older than `at - pastLimitMinutes` go to `stale`; rows with `pastEnd >= at - pastLimitMinutes`
    /// and `futureStart <= at + futureLimitMinutes` go to `kept`; future rows are dropped.
    public static func partitionClockWindow<Row>(
        _ rows: [Row],
        at: WallMinute,
        pastEnd: (Row) -> WallMinute,
        futureStart: (Row) -> WallMinute
    ) -> (kept: [Row], stale: [Row]) {
        var kept: [Row] = []
        var stale: [Row] = []
        for row in rows {
            if pastEnd(row).minutes(since: at) < -pastLimitMinutes {
                stale.append(row)
            } else if futureStart(row).minutes(since: at) <= futureLimitMinutes {
                kept.append(row)
            }
        }
        return (kept, stale)
    }

    /// `rows` inside the ring's plausible clock window relative to `at`: at most `pastLimitMinutes`
    /// before `at` and at most `futureLimitMinutes` after `at`.
    public static func inClockWindow<Row>(_ rows: [Row], at: WallMinute, when: (Row) -> WallMinute) -> [Row] {
        partitionClockWindow(rows, at: at, pastEnd: when, futureStart: when).kept
    }

    /// The live path: stores the reply batch verbatim first (its own transaction, so the raw reply is
    /// kept even if decoding fails), then decodes and upserts it. Returns the batch number and the rows
    /// written per kind. `keepFrame` is passed on to `ingest`. The app records through `RingHistory`,
    /// which adds the no-deletes guard and keeps V2 frames whose CRC fails out of the derived rows.
    @discardableResult
    public func record(label: String, packets: [[UInt8]], at: WallMinute,
                       keepFrame: ([UInt8]) -> Bool = { _ in true }) throws -> (batch: Int64, rows: [String: Int]) {
        let batch = try store.addRaw(syncedAt: at, label: label, packets: packets)
        return (batch, try ingest(label: label, packets: packets, at: at, keepFrame: keepFrame))
    }

    /// Parses one labelled batch and upserts it. Returns {kind: rows}. `at` is when the reply arrived:
    /// big-data days_ago counts back from its day, and rows dated over a day after it are dropped. A
    /// label ending in "@ring±<minutes>" (`RingLabel`) reads `at` on the ring's clock instead. Unknown labels write nothing.
    /// For a "big:" batch, a reassembled frame is decoded only when `keepFrame` says so (default: all,
    /// as ingest.py does); a skipped frame counts under "skipped_frames".
    @discardableResult
    public func ingest(label: String, packets: [[UInt8]], at: WallMinute,
                       keepFrame: ([UInt8]) -> Bool = { _ in true }) throws -> [String: Int] {
        // `at` on the ring's clock (the label's difference, checked: a malformed ending is a bad label):
        // big-data days_ago counts back from its day, and nothing dated over a day after it is kept.
        guard let parts = RingLabel.split(label) else { throw IngestError.badLabel(label) }
        let ringAt: WallMinute? = parts.ringMinutes.map { at.adding(minutes: $0) } ?? at
        guard let at = ringAt else { throw IngestError.badLabel(label) }
        switch RingLabel.kind(of: parts.base) {
        case "steps":
            let split = Self.partitionClockWindow(Self.plausibleSteps(decoder.steps(packets)), at: at, pastEnd: Self.slotEnd, futureStart: \.start)
            try store.keepPastSteps(split.stale, why: "stale")
            return ["steps": try store.upsertSteps(split.kept)]
        case "hr":
            let d = try day(label)
            let split = Self.partitionClockWindow(Self.plausible("hr", decoder.heartRateLog(packets, day: d)), at: at, pastEnd: \.ts, futureStart: \.ts)
            try store.keepPastSeries(kind: "hr", rows: split.stale, why: "stale")
            return ["hr": try store.upsertSeries(kind: "hr", rows: split.kept)]
        case "hrv":
            let d = try day(label)
            let split = Self.partitionClockWindow(Self.plausible("hrv", decoder.hrv(packets, day: d)), at: at, pastEnd: \.ts, futureStart: \.ts)
            try store.keepPastSeries(kind: "hrv", rows: split.stale, why: "stale")
            return ["hrv": try store.upsertSeries(kind: "hrv", rows: split.kept)]
        case "stress":
            let d = try day(label)
            let split = Self.partitionClockWindow(Self.plausible("stress", decoder.stress(packets, day: d)), at: at, pastEnd: \.ts, futureStart: \.ts)
            try store.keepPastSeries(kind: "stress", rows: split.stale, why: "stale")
            return ["stress": try store.upsertSeries(kind: "stress", rows: split.kept)]
        case "big":
            var out: [String: Int] = [:]
            let now = at.ringDay
            for frame in decoder.reassembleBigData(packets) where frame.count > 1 {
                guard keepFrame(frame) else {
                    out["skipped_frames", default: 0] += 1
                    continue
                }
                switch frame[1] {   // route by the frame's own type byte
                case Self.frameSpO2:
                    let split = Self.partitionClockWindow(Self.plausible("spo2", decoder.spo2(frame: frame, now: now)), at: at, pastEnd: \.ts, futureStart: \.ts)
                    try store.keepPastSeries(kind: "spo2", rows: split.stale, why: "stale")
                    let n = try store.upsertSeries(kind: "spo2", rows: split.kept)
                    out["spo2", default: 0] += n
                case Self.frameTemperature:
                    let split = Self.partitionClockWindow(Self.plausible("temp", decoder.temperature(frame: frame, now: now)), at: at, pastEnd: \.ts, futureStart: \.ts)
                    try store.keepPastSeries(kind: "temp", rows: split.stale, why: "stale")
                    let n = try store.upsertSeries(kind: "temp", rows: split.kept)
                    out["temp", default: 0] += n
                case Self.frameSleep:
                    let split = Self.partitionClockWindow(Self.plausibleNights(decoder.sleep(frame: frame, now: now)), at: at, pastEnd: \.end, futureStart: \.start)
                    try store.keepPastSleep(split.stale, why: "stale")
                    let n = try store.upsertSleep(split.kept)
                    out["sleep_sessions", default: 0] += n
                default:
                    break
                }
            }
            return out
        default:
            return [:]
        }
    }

    /// Every stored reply batch in replay order (raw_packets id order). Rows carry a batch number since
    /// 2026-11-15; older rows fall back to contiguous runs of the same (synced_at, label). Grouping by
    /// (synced_at, label) alone would merge two same-minute batches, and one "no data" reply would then
    /// wipe a good one.
    public static func rawBatches(in store: RingDatabase) throws -> [RawBatch] { batches(try store.rawPackets()) }

    /// `rows` as the reply batches they came in.
    public static func batches(_ rows: [RawPacketRow]) -> [RawBatch] {
        var batches: [RawBatch] = []
        var unreadable = false
        for row in rows {
            let bytes = row.payload ?? PacketHex.decode(row.hex)
            if let last = batches.last, last.batch == row.batch, last.syncedAt == row.syncedAt,
               last.label == row.label {
                if let bytes, !unreadable {
                    batches[batches.count - 1].packets?.append(bytes)
                } else {
                    unreadable = true
                    batches[batches.count - 1].packets = nil
                }
            } else {
                unreadable = bytes == nil
                batches.append(RawBatch(batch: row.batch, syncedAt: row.syncedAt, label: row.label,
                                        packets: bytes.map { [$0] }, firstID: row.id))
            }
        }
        return batches
    }

    /// Rebuilds all derived data (samples except battery, and sleep) from raw_packets. Batches are
    /// replayed in stored order, so newer syncs win, exactly as live. One bad batch never stops the
    /// replay: it is reported in `errors`. Runs in one transaction, so a crash leaves the old rows; an
    /// error that makes SQLite roll that transaction back ends the re-parse with that error, and the
    /// old rows stay. `keepFrame` is passed on to `ingest`; the default decodes every frame whatever
    /// its CRC, exactly as ingest.py re-parses. Must not run inside `withNoDeletes` (it deletes derived
    /// rows first). Every real reading and every night it removes or changes is kept in past_samples and
    /// past_sleep as 'rebuild', so a re-parse never erases one (ingest.py's `_keep_what_rebuild_removed`).
    public func reparse(keepFrame: ([UInt8]) -> Bool = { _ in true }) throws -> ReparseResult {
        try store.connection.transaction { () throws -> ReparseResult in
            let oldSamples = try store.connection.query("""
                SELECT kind, ts, value FROM samples WHERE kind IN (?,?,?,?,?,?,?,?) AND COALESCE(value, 0) <> 0
                """, Self.derivedKinds.map { SQLValue.text($0) })
            let oldNights = try store.connection.query("SELECT start FROM sleep_sessions ORDER BY start")
                .compactMap { try $0.first?.string.flatMap { try store.storedNight(start: $0) } }
            try store.connection.execute("DELETE FROM samples WHERE kind IN (?,?,?,?,?,?,?,?)",
                                         Self.derivedKinds.map { SQLValue.text($0) })
            try store.connection.execute("DELETE FROM sleep_stages")
            try store.connection.execute("DELETE FROM sleep_sessions")
            var totals: [String: Int] = [:]
            var errors: [String] = []
            for batch in try Self.rawBatches(in: store) {
                do {
                    guard let packets = batch.packets else { throw IngestError.badHex(id: batch.firstID) }
                    guard let at = WallMinute(iso: batch.syncedAt) ?? WallSecond(iso: batch.syncedAt)?.minute else {
                        throw IngestError.badTime(batch.syncedAt)
                    }
                    for (kind, n) in try ingest(label: batch.label, packets: packets, at: at, keepFrame: keepFrame) {
                        totals[kind, default: 0] += n
                    }
                } catch {
                    // A batch's own problem (a bad label, hex or time, a constraint) is reported and the
                    // replay goes on. But if SQLite rolled the whole re-parse back (SQLITE_FULL, IOERR,
                    // NOMEM, an interrupt), stop: later batches must not be written outside it.
                    if !store.connection.inTransaction || (error as? SQLiteError)?.isTransactionLost == true {
                        throw error
                    }
                    errors.append("\(batch.label)@\(batch.syncedAt): \(error)")
                }
            }
            for row in oldSamples {
                try store.connection.execute("""
                    INSERT OR IGNORE INTO past_samples SELECT ?, ?, ?, 'rebuild' WHERE NOT EXISTS \
                    (SELECT 1 FROM samples WHERE kind = ? AND ts = ? AND value IS ?)
                    """, row + row)
            }
            for night in oldNights where try store.storedNight(start: night.start) != night {
                try store.keepPastNight(night, why: "rebuild")
            }
            return ReparseResult(totals: totals, errors: errors)
        }
    }

    private func day(_ label: String) throws -> RingDay {
        guard let day = RingLabel.day(in: label) else { throw IngestError.badLabel(label) }
        return day
    }
}
