// RingHealth: one sample as it should be in Health, the fixed device, the fixed sync identifiers, and the
// group a sample belongs to (one ring day of steps, or one wake day's night).
// Pure values: nothing here talks to Health.
import RingTime

/// What a sample holds: steps of one 15-minute slot, or a part of one night.
public enum HealthKind: String, Sendable, CaseIterable, Codable {
    case steps, sleep
}

/// A sleep sample's value, as a code: 0 in bed, 2 awake, 3 core, 4 deep, 5 REM.
public enum HealthSleepValue: Int, Sendable, Codable {
    case inBed = 0, awake = 2, core = 3, deep = 4, rem = 5
}

/// One sample wanted in Health. `start` and `end` are real moments in Unix seconds.
public struct HealthSample: Hashable, Sendable {
    /// The fixed sync identifier (`HealthIDs`).
    public var syncID: String
    public var kind: HealthKind
    /// The slot's ring day for steps; the night's wake day for sleep.
    public var day: RingDay
    public var start: Int64
    public var end: Int64
    /// The slot's steps; nil for sleep.
    public var steps: Int?
    /// The sleep value; nil for steps.
    public var sleep: HealthSleepValue?
    /// The sync version. The mapping leaves it at 0.
    public var version: Int64
    /// The time zone identifier the sample carries, or nil. Sleep only: every sample of a night has the
    /// same value.
    public var timeZoneID: String?

    public init(syncID: String, kind: HealthKind, day: RingDay, start: Int64, end: Int64, steps: Int? = nil,
                sleep: HealthSleepValue? = nil, version: Int64 = 0, timeZoneID: String? = nil) {
        self.syncID = syncID
        self.kind = kind
        self.day = day
        self.start = start
        self.end = end
        self.steps = steps
        self.sleep = sleep
        self.version = version
        self.timeZoneID = timeZoneID
    }
}

/// The fixed device: name, manufacturer and model. The ring's advertised name and its addresses are not among them.
public enum HealthDevice {
    public static let name = "Ring"
    public static let manufacturer = "Colmi"
    public static let model = "R09"
}

/// The fixed sync identifiers: no random part and nothing personal, so writing the same row again
/// names the same entry.
public enum HealthIDs {
    public static let prefix = "roshiring."
    /// The most stages one night can hold: a record's length is one byte, 4 + 2 per stage
    /// (docs/PROTOCOL.md §7.3). So places are 0...124.
    public static let maxStages = 125

    /// "roshiring.steps.<slot wall start>", for example "roshiring.steps.2026-11-18T07:15".
    public static func steps(slot: WallMinute) -> String {
        prefix + "steps." + slot.iso
    }

    /// "roshiring.sleep.<wake day>.bed".
    public static func bed(wakeDay: RingDay) -> String {
        prefix + "sleep." + wakeDay.iso + ".bed"
    }

    /// "roshiring.sleep.<wake day>.sNNN": the stage's place among the night's written stages in time order,
    /// from 000, in three digits for places 0...124.
    public static func stage(wakeDay: RingDay, place: Int) -> String {
        let digits = String(place)
        let padded = String(repeating: "0", count: max(0, 3 - digits.count)) + digits
        return prefix + "sleep." + wakeDay.iso + ".s" + padded
    }

    /// Every identifier a group can have, for a removal by identifier: for a steps day, the identifiers of its 96 slots from
    /// 00:00 to 23:45; for a wake day, ".bed" and "s000" to "s124".
    public static func possible(_ group: HealthGroup) -> [String] {
        switch group.kind {
        case .steps:
            return (0..<(WallMinute.perDay / 15)).compactMap { k in
                group.day.midnight.adding(minutes: 15 * k).map { steps(slot: $0) }
            }
        case .sleep:
            return [bed(wakeDay: group.day)] + (0..<maxStages).map { stage(wakeDay: group.day, place: $0) }
        }
    }
}

/// One ring day of steps, or one wake day's night. Ordered by day, then steps before sleep.
public struct HealthGroup: Hashable, Sendable, Comparable {
    public var kind: HealthKind
    public var day: RingDay

    public init(kind: HealthKind, day: RingDay) {
        self.kind = kind
        self.day = day
    }

    public static func < (lhs: HealthGroup, rhs: HealthGroup) -> Bool {
        if lhs.day != rhs.day { return lhs.day < rhs.day }
        return rank(lhs.kind) < rank(rhs.kind)
    }

    private static func rank(_ kind: HealthKind) -> Int {
        switch kind {
        case .steps: return 0
        case .sleep: return 1
        }
    }
}
