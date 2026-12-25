// RingKit: one sync with the ring, as the sync engine records it.
// Source of truth: ingest.py (the labels, and day_for counting back from the request time) and
// store.py (no_deletes during the sync, record_run at the end).
//
// The engine sends each request with `PacketGuard.prepare`, follows its reply with a `ReplyTracker`,
// and hands the reply to the session with the request that asked for it. The session picks the label,
// stores the reply raw, decodes it, and logs the run when the sync ends, all under the no-deletes guard.
import Foundation
import RingIngest
import RingProtocol
import RingStore
import RingTime

extension RingLabel {
    /// The label the reply to `command` is stored under, or nil for a request whose reply is not
    /// history (battery, settings, set time, live readings). `requestedAt` is
    /// when the request was sent: an HRV request's days_ago and the stress request's "today" count back
    /// from it, as ingest.day_for does, so a sync that runs across midnight still dates each reply
    /// correctly.
    ///
    ///   .activity(daysAgo: n) -> steps:n          .hrLog(day:) -> hr:<day>
    ///   .hrv(daysAgo: n)      -> hrv:<day n back>  .stress      -> stress:<today>
    ///   .v2(.sleep / .spo2 / .temperature)        -> big:sleep / big:spo2 / big:temp
    public init?(command: RingCommand, requestedAt: WallMinute) {
        switch command {
        case .activity(let daysAgo):
            guard RingCommand.daysAgoRange.contains(daysAgo) else { return nil }
            self = .steps(daysAgo: daysAgo)
        case .hrLog(let day):
            self = .heartRate(day)
        case .hrv(let daysAgo):
            guard RingCommand.daysAgoRange.contains(daysAgo),
                  let day = RingLabel.dayFor(daysAgo: daysAgo, at: requestedAt) else { return nil }
            self = .hrv(day)
        case .stress:
            self = .stress(requestedAt.ringDay)
        case .v2(let type):
            self = .big(RingLabel.bigName(type))
        case .battery, .settingsRead, .settingsWrite, .setTime, .liveStart, .liveStop:
            return nil
        }
    }

    /// The `<name>` of a "big:<name>" label. Ingest routes V2 replies by each frame's own type byte, so
    /// the name is only what is stored; these are the names the Mac's batches use.
    public static func bigName(_ type: BigDataType) -> String {
        switch type {
        case .sleep: return "sleep"
        case .spo2: return "spo2"
        case .temperature: return "temp"
        }
    }
}

/// Why a sync session refused a call.
public enum SyncSessionError: Error, Equatable, CustomStringConvertible {
    /// The session's `syncSession` call has returned; start a new session.
    case closed
    /// A ring clock difference that is not a whole number of quarter hours within 26 hours (`RingLabel`).
    case badRingMinutes(Int)

    public var description: String {
        switch self {
        case .closed: return "SyncSessionError: the sync session has ended"
        case .badRingMinutes(let n): return "SyncSessionError: \(n) minutes is not a ring clock difference"
        }
    }
}

/// What started a sync run (stored inside `sync_runs.notes` JSON for real-device observability).
public enum SyncTrigger: String, Sendable, Equatable {
    case background
    case appOpen = "open"
    /// A sync that came due while the app was running, by its own timing.
    case automatic = "auto"
    case manual
    case unknown
}

/// Versioned timing, trigger, scope, and packet-volume metadata recorded with a sync run in
/// `sync_runs.notes` (no timezone or location fields are stored).
public struct SyncRunTelemetry: Sendable, Equatable {
    public static let currentVersion = 1

    public var version: Int
    /// From the start of the sync until its requests are over: connecting, every reply and its storing, and the wait
    /// for a last reply that never came. Letting the ring go afterwards, and the check who holds it, are not in it.
    public var durationMs: Int
    public var trigger: SyncTrigger
    public var scope: String
    public var packets: Int
    /// The days before the ring's today whose steps came in whole ("2026-11-15"), oldest first: nothing can be added to
    /// them any more. Nil in a run logged before this was written (0.7.0).
    public var wholeStepDays: [String]?

    public init(version: Int = SyncRunTelemetry.currentVersion, durationMs: Int, trigger: SyncTrigger,
                scope: String, packets: Int, wholeStepDays: [String]? = nil) {
        self.version = version
        self.durationMs = max(0, durationMs)
        self.trigger = trigger
        self.scope = scope
        self.packets = max(0, packets)
        self.wholeStepDays = wholeStepDays
    }

    /// Parses `"v": 1` telemetry fields out of a `sync_runs.notes` JSON object, returning nil for
    /// legacy rows (empty strings, plain strings, row-count-only JSON objects, or unknown versions).
    public static func decode(notesJSON: String) -> SyncRunTelemetry? {
        // Not JSONSerialization: there `true` passes as the number 1.
        guard let notes = try? JSONDecoder().decode(Notes.self, from: Data(notesJSON.utf8)), notes.v == currentVersion,
              let trigger = SyncTrigger(rawValue: notes.trigger) else { return nil }
        return SyncRunTelemetry(version: notes.v, durationMs: notes.duration_ms, trigger: trigger, scope: notes.scope,
                                packets: notes.packets, wholeStepDays: notes.whole_step_days)
    }

    /// The fields as they are named in the JSON.
    private struct Notes: Decodable {
        let v, duration_ms, packets: Int
        let trigger, scope: String
        let whole_step_days: [String]?
    }
}

extension RingHistory {
    /// The days from `first` to `last` whose steps came in whole after they were over, by the runs logged in `sync_runs`.
    /// Each run says it with the ring's own dates, so neither a trip nor a request that got no answer can make a day whole.
    /// The log comes along with a backup and an import, so their days count too.
    ///
    /// A run logged before 0.7.0 says so only by ending well. A full pull reads the six days before its own, and a run
    /// that asks for yesterday the one before. Before 0.6.0, and on the Mac, the log doesn't name what was read, but a day's
    /// first run reads yesterday, so one that ended well stands for the day before it.
    public func wholeStepDays(from first: RingDay, through last: RingDay) throws -> Set<RingDay> {
        let runs = try database.connection.query("SELECT synced_at, notes, COALESCE(status,'ok') FROM sync_runs WHERE synced_at >= ?",
                                                 [.text(first.iso)])
        var out: Set<RingDay> = []
        for run in runs {
            let told = run[1].string.flatMap(SyncRunTelemetry.decode(notesJSON:))
            if let days = told?.wholeStepDays {
                out.formUnion(days.compactMap { RingDay(iso: $0) })
            } else if run[2].string == "ok", let day = run[0].string.flatMap({ RingDay(iso: String($0.prefix(10))) }) {
                let back: Int
                switch told?.scope {
                case "full": back = 6
                case nil, "today_and_yesterday", "steps_and_yesterday": back = 1
                default: back = 0
                }
                out.formUnion((0..<back).compactMap { day.adding(days: -1 - $0) })
            }
        }
        return out.filter { $0 >= first && $0 <= last }
    }
}

/// One sync with the ring. Only `RingHistory.syncSession(at:_:)` makes these, and only inside its
/// body may they be used. Like `RingHistory`, a session belongs to one thread or actor.
public final class RingSyncSession {
    /// When the sync started: the sync_runs key.
    public let startedAt: WallMinute
    /// The battery level read during this sync, stored with the run.
    public var battery: Int?
    /// Optional versioned timing, trigger, scope, and packet count recorded inside `sync_runs.notes`.
    public var telemetry: SyncRunTelemetry?
    /// Rows written per kind so far, over every reply recorded in this session.
    public private(set) var rows: [String: Int] = [:]
    /// Reply batches stored so far.
    public private(set) var batches = 0

    let history: RingHistory
    fileprivate(set) var isOpen = true

    fileprivate init(history: RingHistory, startedAt: WallMinute) {
        self.history = history
        self.startedAt = startedAt
    }

    /// The label the reply to `command` is stored under (see `RingLabel(command:requestedAt:)`).
    public func label(for command: RingCommand, requestedAt: WallMinute) -> RingLabel? {
        RingLabel(command: command, requestedAt: requestedAt)
    }

    /// Stores and decodes the reply to `command`. `packets` are the UART packets the request's
    /// `ReplyTracker` accepted (`.part` and `.complete`), or, for a V2 request, every notification chunk
    /// from the V2 characteristic in arrival order (ingest reassembles them; a frame whose CRC fails is
    /// kept raw but not decoded). `requestedAt` dates the label (the ring's wall clock when the request
    /// went out); `receivedAt` is when the reply arrived by the phone's clock (raw_packets.synced_at).
    /// `ringMinutes`, how far the ring's clock was ahead of the phone's then, is added to the label when it
    /// is not zero (`RingLabel`); a value that is not a whole number of quarter hours within 26 hours throws.
    /// `hold`: keep the reply raw only, under its label with "held:" in front (`RingLabel.heldPrefix`),
    /// which ingest and a replay never decode (the engine holds an HRV, stress or V2 reply while the
    /// ring's date it counts back from is not certain). Returns nil, and stores nothing, for a request whose reply is not history.
    @discardableResult
    public func record(_ command: RingCommand, packets: [[UInt8]], requestedAt: WallMinute,
                       receivedAt: WallMinute, ringMinutes: Int = 0,
                       hold: Bool = false) throws -> (batch: Int64, rows: [String: Int])? {
        guard isOpen else { throw SyncSessionError.closed }
        guard let label = RingLabel(command: command, requestedAt: requestedAt) else { return nil }
        guard let text = RingLabel.text((hold ? RingLabel.heldPrefix : "") + label.text, ringMinutes: ringMinutes) else {
            throw SyncSessionError.badRingMinutes(ringMinutes)
        }
        let result = try history.record(label: text, packets: packets, at: receivedAt)
        batches += 1
        for (kind, n) in result.rows { rows[kind, default: 0] += n }
        return result
    }

    /// The same for UART packets as `RingPacket` values.
    @discardableResult
    public func record(_ command: RingCommand, packets: [RingPacket], requestedAt: WallMinute,
                       receivedAt: WallMinute, ringMinutes: Int = 0,
                       hold: Bool = false) throws -> (batch: Int64, rows: [String: Int])? {
        try record(command, packets: packets.map(\.bytes), requestedAt: requestedAt, receivedAt: receivedAt,
                   ringMinutes: ringMinutes, hold: hold)
    }

    /// Stores a battery reading (source "sync") and keeps it for the run's log.
    public func recordBattery(percent: Int, charging: Bool?, at: WallMinute) throws {
        guard isOpen else { throw SyncSessionError.closed }
        try history.recordBattery(percent: percent, charging: charging, at: at, source: "sync")
        battery = percent
    }

    /// The run's notes: rows per kind, optional telemetry fields, and the error when the sync failed,
    /// as one JSON object in Python's `json.dumps` form (sorted keys; ", " and ": " separators; non-ASCII
    /// as \u escapes).
    func notesJSON(error: String?) -> String {
        var entries: [(String, String)] = rows.map { ($0.key, "\($0.value)") }
        if let t = telemetry {
            entries.append(("v", "\(t.version)"))
            entries.append(("duration_ms", "\(t.durationMs)"))
            entries.append(("packets", "\(t.packets)"))
            entries.append(("scope", Self.jsonString(t.scope)))
            entries.append(("trigger", Self.jsonString(t.trigger.rawValue)))
            if let days = t.wholeStepDays {
                entries.append(("whole_step_days", "[" + days.map(Self.jsonString).joined(separator: ", ") + "]"))
            }
        }
        if let error {
            entries.append(("error", Self.jsonString(error)))
        }
        let parts = entries.sorted { $0.0 < $1.0 }.map { "\(Self.jsonString($0.0)): \($0.1)" }
        return "{" + parts.joined(separator: ", ") + "}"
    }

    /// A JSON string literal as Python's json.dumps writes it (ensure_ascii).
    static func jsonString(_ text: String) -> String {
        var out = "\""
        for unit in text.utf16 {
            switch unit {
            case 0x22: out += "\\\""
            case 0x5C: out += "\\\\"
            case 0x0A: out += "\\n"
            case 0x0D: out += "\\r"
            case 0x09: out += "\\t"
            case 0x08: out += "\\b"
            case 0x0C: out += "\\f"
            case 0x20...0x7E: out.unicodeScalars.append(Unicode.Scalar(UInt8(unit)))
            default:
                let hex = String(unit, radix: 16)
                out += "\\u" + String(repeating: "0", count: 4 - hex.count) + hex
            }
        }
        return out + "\""
    }
}

/// A session belongs to one thread or actor at a time (see `SQLiteConnection`).
@available(*, unavailable)
extension RingSyncSession: Sendable {}

extension RingHistory {
    /// Runs one sync. `body` gets a session to record replies with; everything it writes goes in under
    /// `withNoDeletes`, so the sync can only add or update rows. When `body` returns, the run is logged
    /// as "ok" with the session's battery and row counts; when it throws, as "failed" with the error
    /// (`store.record_run`: a failed run never overwrites a successful run of the same minute), and the
    /// error is rethrown. Replies already recorded stay stored either way.
    @discardableResult
    public func syncSession<T>(at startedAt: WallMinute, _ body: (RingSyncSession) throws -> T) throws -> T {
        let session = RingSyncSession(history: self, startedAt: startedAt)
        defer { session.isOpen = false }
        let result: T
        do {
            result = try database.withNoDeletes { try body(session) }
        } catch {
            session.isOpen = false
            try? database.recordRun(ts: startedAt, status: "failed", battery: session.battery,
                                    notesJSON: session.notesJSON(error: "\(error)"))
            throw error
        }
        session.isOpen = false
        try database.recordRun(ts: startedAt, status: "ok", battery: session.battery,
                               notesJSON: session.notesJSON(error: nil))
        return result
    }
}

extension RingHistory {
    /// The same as `syncSession(at:_:)` for an asynchronous body: the phone's sync engine waits for the
    /// ring between requests, and each reply is recorded (raw first) as soon as it is complete. It runs
    /// on the caller's actor (`isolation`), the one that owns this history. Everything the body writes
    /// goes in under `database.withNoDeletesAsync`, and the run is logged exactly as `syncSession` logs
    /// it: "ok" when the body returns, "failed" with the error when it throws (the error is rethrown).
    /// Replies already recorded stay stored either way.
    @discardableResult
    public func syncSessionAsync<T>(at startedAt: WallMinute, isolation: isolated (any Actor)? = #isolation,
                                    _ body: (RingSyncSession) async throws -> T) async throws -> T {
        let session = RingSyncSession(history: self, startedAt: startedAt)
        defer { session.isOpen = false }
        let result: T
        do {
            result = try await database.withNoDeletesAsync { try await body(session) }
        } catch {
            session.isOpen = false
            try? database.recordRun(ts: startedAt, status: "failed", battery: session.battery,
                                    notesJSON: session.notesJSON(error: "\(error)"))
            throw error
        }
        session.isOpen = false
        try database.recordRun(ts: startedAt, status: "ok", battery: session.battery,
                               notesJSON: session.notesJSON(error: nil))
        return result
    }
}
