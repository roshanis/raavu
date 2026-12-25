import Foundation

// ScoreRevisionHistory: records when a subsequent sync revises a day's Sleep or Readiness score
// (for example when SmartWakeSync re-reads a night after sleeping in) so the user can see exactly
// what changed and why. Stored locally in score-revisions.json beside ring.db (pruned to the last
// 14 days), with atomic writes and .damaged backup preservation.
// Also provides SmartNudgePolicy for quiet evening low-battery and 5-day buffer-overflow notices.
// Pure local wellness logic; no network, no Bluetooth, no score changes, no medical claims.

public struct ScoreRevisionSnapshot: Codable, Equatable, Sendable {
    public let day: String
    public let sleepScore: Int?
    public let readinessScore: Int?
    public let asleepMinutes: Int?
    public let remMinutes: Int?
    public let deepMinutes: Int?
    public let inBedMinutes: Int?
    /// 24-hour local wall time ("HH:mm") when this snapshot was observed.
    public let recordedAt: String
    /// The app build that worked the scores out. A score from another build is never compared: a new
    /// build can score the same readings differently, and that is no "newer sync".
    public let build: String?
    /// The sleep times the person corrected in this night or an earlier one the scores read, nil when all are the ring's. A
    /// score from before such a change is never compared either: the person changed it, not a newer sync.
    public let correction: String?

    public init(
        day: String,
        sleepScore: Int?,
        readinessScore: Int?,
        asleepMinutes: Int?,
        remMinutes: Int?,
        deepMinutes: Int?,
        inBedMinutes: Int?,
        recordedAt: String,
        build: String? = nil,
        correction: String? = nil
    ) {
        self.day = day
        self.sleepScore = sleepScore
        self.readinessScore = readinessScore
        self.asleepMinutes = asleepMinutes
        self.remMinutes = remMinutes
        self.deepMinutes = deepMinutes
        self.inBedMinutes = inBedMinutes
        self.recordedAt = recordedAt
        self.build = build
        self.correction = correction
    }
}

public struct ScoreRevisionRow: Equatable, Identifiable, Sendable {
    public var id: String { label }
    public let label: String
    public let previousValue: String
    public let updatedValue: String
}

public struct ScoreRevision: Codable, Equatable, Identifiable, Sendable {
    public var id: String { "\(day)-\(updatedAt)" }
    public let day: String
    public let previous: ScoreRevisionSnapshot
    public let updated: ScoreRevisionSnapshot
    /// 24-hour local wall time ("HH:mm") when the revision was observed.
    public let updatedAt: String

    public init(day: String, previous: ScoreRevisionSnapshot, updated: ScoreRevisionSnapshot, updatedAt: String) {
        self.day = day
        self.previous = previous
        self.updated = updated
        self.updatedAt = updatedAt
    }

    public var sleepDelta: Int? {
        guard let a = previous.sleepScore, let b = updated.sleepScore, a != b else { return nil }
        return b - a
    }

    public var readinessDelta: Int? {
        guard let a = previous.readinessScore, let b = updated.readinessScore, a != b else { return nil }
        return b - a
    }

    public var asleepDeltaMinutes: Int? {
        guard let a = previous.asleepMinutes, let b = updated.asleepMinutes, a != b else { return nil }
        return b - a
    }

    public var remDeltaMinutes: Int? {
        guard let a = previous.remMinutes, let b = updated.remMinutes, a != b else { return nil }
        return b - a
    }

    /// Plain-English headline naming which score(s) moved.
    public var headline: String {
        switch (sleepDelta, readinessDelta) {
        case (.some, .none):
            return "Sleep score changed from \(previous.sleepScore!) to \(updated.sleepScore!)"
        case (.none, .some):
            return "Readiness score changed from \(previous.readinessScore!) to \(updated.readinessScore!)"
        case (.some, .some):
            return "Sleep (\(previous.sleepScore!) to \(updated.sleepScore!)) and Readiness (\(previous.readinessScore!) to \(updated.readinessScore!)) updated"
        case (.none, .none):
            return "Scores updated"
        }
    }

    private static func formatDelta(_ mins: Int) -> String {
        if mins < 60 { return "\(mins)\(Wording.unitGap)m" }
        return Wording.duration(minutes: mins) ?? "\(mins)\(Wording.unitGap)m"
    }

    /// Short explanation of why the score moved after a later sync.
    public var reasonLine: String {
        var changes: [String] = []
        if let mins = asleepDeltaMinutes {
            let dur = Self.formatDelta(abs(mins))
            changes.append(mins > 0 ? "added \(dur) of sleep" : "trimmed \(dur) of sleep")
        }
        if let rem = remDeltaMinutes, abs(rem) >= 5 {
            let dur = Self.formatDelta(abs(rem))
            changes.append(rem > 0 ? "+\(dur) REM" : "\u{2212}\(dur) REM")
        }
        if changes.isEmpty {
            return "Updated at \(ClockText.shown(updatedAt)) after a newer ring sync refreshed overnight readings."
        }
        return "Updated at \(ClockText.shown(updatedAt)): latest sync \(changes.joined(separator: ", "))."
    }

    /// Structured Previous vs Updated rows for the detail sheet.
    public var rows: [ScoreRevisionRow] {
        var out: [ScoreRevisionRow] = []
        if let a = previous.asleepMinutes, let b = updated.asleepMinutes {
            out.append(ScoreRevisionRow(
                label: "Total sleep",
                previousValue: Wording.duration(minutes: a) ?? "\(a)\(Wording.unitGap)m",
                updatedValue: Wording.duration(minutes: b) ?? "\(b)\(Wording.unitGap)m"
            ))
        }
        if let a = previous.remMinutes, let b = updated.remMinutes, (a > 0 || b > 0) {
            out.append(ScoreRevisionRow(
                label: "REM",
                previousValue: Wording.duration(minutes: a) ?? "\(a)\(Wording.unitGap)m",
                updatedValue: Wording.duration(minutes: b) ?? "\(b)\(Wording.unitGap)m"
            ))
        }
        if let a = previous.deepMinutes, let b = updated.deepMinutes, (a > 0 || b > 0) {
            out.append(ScoreRevisionRow(
                label: "Deep",
                previousValue: Wording.duration(minutes: a) ?? "\(a)\(Wording.unitGap)m",
                updatedValue: Wording.duration(minutes: b) ?? "\(b)\(Wording.unitGap)m"
            ))
        }
        if let a = previous.sleepScore, let b = updated.sleepScore {
            out.append(ScoreRevisionRow(label: "Sleep score", previousValue: "\(a)", updatedValue: "\(b)"))
        }
        if let a = previous.readinessScore, let b = updated.readinessScore {
            out.append(ScoreRevisionRow(label: "Readiness score", previousValue: "\(a)", updatedValue: "\(b)"))
        }
        return out
    }
}

/// Rolling 14-day local log of score snapshots and observed revisions.
public struct ScoreRevisionLog: Equatable, Sendable {
    public static let retentionDays = 14

    public private(set) var latest: [String: ScoreRevisionSnapshot]
    public private(set) var revisions: [ScoreRevision]

    public init(latest: [String: ScoreRevisionSnapshot] = [:], revisions: [ScoreRevision] = []) {
        self.latest = latest
        self.revisions = revisions
    }

    /// Records `snapshot` and returns a new `ScoreRevision` when Sleep or Readiness changed from a
    /// previously observed non-nil score for the same day. Returns `changed = false` if nothing on disk
    /// needs updating.
    @discardableResult
    public mutating func record(_ snapshot: ScoreRevisionSnapshot) -> (revision: ScoreRevision?, changed: Bool) {
        guard IsoDay.days(snapshot.day) != nil else { return (nil, false) }
        guard let prior = latest[snapshot.day] else {
            latest[snapshot.day] = snapshot
            prune(relativeTo: snapshot.day)
            return (nil, true)
        }
        if prior.build != snapshot.build || prior.correction != snapshot.correction {
            // Another app build, or other sleep times: start again from this snapshot, with no notice.
            latest[snapshot.day] = snapshot
            revisions.removeAll { $0.day == snapshot.day }
            prune(relativeTo: snapshot.day)
            return (nil, true)
        }
        let sleepChanged = prior.sleepScore != nil && snapshot.sleepScore != nil && prior.sleepScore != snapshot.sleepScore
        let readinessChanged = prior.readinessScore != nil && snapshot.readinessScore != nil && prior.readinessScore != snapshot.readinessScore

        if sleepChanged || readinessChanged {
            let rev = ScoreRevision(day: snapshot.day, previous: prior, updated: snapshot, updatedAt: snapshot.recordedAt)
            latest[snapshot.day] = snapshot
            revisions.removeAll { $0.day == snapshot.day }
            revisions.insert(rev, at: 0)
            prune(relativeTo: snapshot.day)
            return (rev, true)
        }

        // First score filling in where previously nil: update snapshot silently without raising a "changed" banner.
        if (prior.sleepScore == nil && snapshot.sleepScore != nil)
            || (prior.readinessScore == nil && snapshot.readinessScore != nil) {
            latest[snapshot.day] = snapshot
            prune(relativeTo: snapshot.day)
            return (nil, true)
        }

        return (nil, false)
    }

    public func revision(for day: String) -> ScoreRevision? {
        revisions.first { $0.day == day }
    }

    private mutating func prune(relativeTo day: String) {
        guard let cur = IsoDay.days(day) else { return }
        let cutoff = cur - Self.retentionDays
        latest = latest.filter { k, _ in (IsoDay.days(k) ?? cutoff) >= cutoff }
        revisions = revisions.filter { (IsoDay.days($0.day) ?? cutoff) >= cutoff }
    }
}

/// score-revisions.json, stored beside ring.db with atomic writes and .damaged copy preservation.
public enum ScoreRevisionFile {
    public static let name = "score-revisions.json"
    public static let kind = "ring-diary-score-revisions"
    public static let schema = 1
    public static let maxDamagedCopies = 99

    private struct Envelope: Codable {
        let kind: String
        let schema: Int
        let latest: [String: ScoreRevisionSnapshot]
        let revisions: [ScoreRevision]
    }

    public enum Contents: Equatable, Sendable {
        case none
        case log(ScoreRevisionLog)
        case unreadable
        case damaged(Data)

        public var shownLog: ScoreRevisionLog? {
            switch self {
            case .none, .damaged: return ScoreRevisionLog()
            case .log(let log): return log
            case .unreadable: return nil
            }
        }
    }

    public enum SaveError: Error, Equatable {
        case unreadableAtLoad
        case noRoomForCopy
    }

    public static func decode(_ data: Data) -> ScoreRevisionLog? {
        guard let env = try? JSONDecoder().decode(Envelope.self, from: data),
              env.kind == kind, env.schema == schema else { return nil }
        return ScoreRevisionLog(latest: env.latest, revisions: env.revisions)
    }

    public static func encode(_ log: ScoreRevisionLog) -> Data {
        let env = Envelope(kind: kind, schema: schema, latest: log.latest, revisions: log.revisions)
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        return (try? enc.encode(env)) ?? Data()
    }

    public static func read(_ url: URL) -> Contents {
        guard FileManager.default.fileExists(atPath: url.path) else { return .none }
        guard let data = try? Data(contentsOf: url) else { return .unreadable }
        guard let log = decode(data) else { return .damaged(data) }
        return .log(log)
    }

    public static func damagedCopyURL(for url: URL, number: Int = 1) -> URL {
        let suffix = number <= 1 ? ".damaged" : ".damaged-\(number)"
        return url.deletingLastPathComponent().appendingPathComponent(url.lastPathComponent + suffix)
    }

    public static func save(_ log: ScoreRevisionLog, to url: URL, was: Contents) throws {
        if was == .unreadable { throw SaveError.unreadableAtLoad }
        if case .damaged(let old) = was { try keepCopy(old, of: url) }
        try encode(log).write(to: url, options: .atomic)
    }

    static func keepCopy(_ bytes: Data, of url: URL) throws {
        for number in 1...maxDamagedCopies {
            let copy = damagedCopyURL(for: url, number: number)
            guard FileManager.default.fileExists(atPath: copy.path) else {
                try bytes.write(to: copy, options: .atomic)
                return
            }
            if (try? Data(contentsOf: copy)) == bytes { return }
        }
        throw SaveError.noRoomForCopy
    }
}

// MARK: - Smart evening charging & sync-overdue nudges

public struct SmartNudge: Equatable, Identifiable, Sendable {
    public enum Kind: String, Equatable, Sendable {
        case chargeBeforeBed
        case syncOverdue
    }

    public var id: String { kind.rawValue }
    public let kind: Kind
    public let symbol: String
    public let message: String
}

public enum SmartNudgePolicy {
    /// Evening charging window: 18:00 to 22:30 local wall time.
    public static let eveningStartMinute = 18 * 60
    public static let eveningEndMinute = 22 * 60 + 30
    /// Battery percent at or below which an evening charge nudge shows regardless of drain estimate.
    public static let lowEveningBatteryPercent = 20
    /// Safety buffer (hours) past tomorrow's wake-up time so the ring does not die before morning sync.
    public static let overnightBufferHours = 6.0
    /// Days without syncing before warning ahead of the ring's ~7-day flash buffer rollover.
    public static let syncOverdueDays = 5

    /// A charging reading counts only this long: after it the ring may have been taken off the charger.
    public static let chargingFreshMinutes = 30

    /// Whether the ring is known to be charging now: the latest battery reading said so and is at most
    /// `chargingFreshMinutes` old. Unknown, old or not-charging readings give false, so the reminder still
    /// shows unless there is evidence (issue 146). Never read from a label's text.
    public static func chargingConfirmed(latestCharging: Bool?, minutesSinceReading: Int?) -> Bool {
        guard latestCharging == true, let age = minutesSinceReading else { return false }
        return age >= 0 && age <= chargingFreshMinutes
    }

    public static func evaluate(
        nowMinute: Int,
        wakeMinute: Int,
        batteryPercent: Int?,
        isCharging: Bool = false,
        hoursLeft: Double? = nil,
        daysSinceLastSync: Int? = nil
    ) -> [SmartNudge] {
        var out: [SmartNudge] = []

        if let days = daysSinceLastSync, days >= syncOverdueDays {
            out.append(SmartNudge(
                kind: .syncOverdue,
                symbol: "arrow.triangle.2.circlepath",
                message: "Your ring has not synced in \(days) days. Sync soon so older nights are not overwritten on the ring."
            ))
        }

        if (eveningStartMinute...eveningEndMinute).contains(nowMinute),
           !isCharging,
           let pct = batteryPercent {
            let minsToWake = (1440 - nowMinute) + max(0, min(1439, wakeMinute))
            let neededHours = Double(minsToWake) / 60.0 + overnightBufferHours
            let shortByProjection = hoursLeft.map { $0.isFinite && $0 < neededHours } ?? false
            if pct <= lowEveningBatteryPercent || shortByProjection {
                out.append(SmartNudge(
                    kind: .chargeBeforeBed,
                    symbol: "battery.25percent",
                    message: "Ring battery is at \(pct)%. Consider charging for 20\(Wording.unitGap)m before bed so tonight is recorded."
                ))
            }
        }

        return out
    }
}
