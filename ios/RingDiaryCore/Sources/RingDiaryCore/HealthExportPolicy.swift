import Foundation

// The rules for sending the ring's sleep and steps to Apple Health that need no HealthKit, kept apart so
// they are tested on Linux: the switch with its note about steps, and when a run may start.

/// What may start a run.
public enum HealthTrigger: Sendable, CaseIterable {
    /// The app became active. The only trigger held back by `HealthExportPolicy.minSpacingOnOpen`.
    case appActive
    /// A sync ended.
    case syncEnded
    /// A restore from a backup ended.
    case importEnded
    /// The switch was turned on and Apple's permission sheet closed.
    case switchedOn
}

/// The switch "Send to Apple Health" and whether the note about steps was seen. Off and not seen until
/// the person turns it on.
///
/// Turning it on the first time shows the note first (`turnOnRequested` returns true): Continue turns
/// the switch on (`stepsNoteContinued`), Cancel leaves it off (`stepsNoteCancelled`), and the note
/// counts as seen only after Continue. Once seen, turning on again needs no note.
public struct HealthSwitch: Equatable, Sendable, Codable {
    public var on: Bool
    public var stepsNoteSeen: Bool

    public init(on: Bool = false, stepsNoteSeen: Bool = false) {
        self.on = on
        self.stepsNoteSeen = stepsNoteSeen
    }

    /// The person turned the switch on. True: show the note about steps first, and leave the switch off
    /// until Continue. False: the switch is now on.
    public mutating func turnOnRequested() -> Bool {
        if on { return false }
        if !stepsNoteSeen { return true }
        on = true
        return false
    }

    /// Continue on the note: the note is seen and the switch is on.
    public mutating func stepsNoteContinued() {
        stepsNoteSeen = true
        on = true
    }

    /// Cancel on the note: the switch stays off, and the note is shown again at the next try.
    public mutating func stepsNoteCancelled() {
        on = false
    }

    /// The person turned the switch off.
    public mutating func turnedOff() {
        on = false
    }

    /// After "Remove what Raavu sent to Health": the switch is off, so nothing runs until it is
    /// turned on again.
    public mutating func removed() {
        on = false
    }

    private enum CodingKeys: String, CodingKey {
        case on, stepsNoteSeen
    }

    /// Every key may be missing and reads as false, so a field added later the same way still reads
    /// what this version wrote; a key this version does not know is ignored.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        on = try c.decodeIfPresent(Bool.self, forKey: .on) ?? false
        stepsNoteSeen = try c.decodeIfPresent(Bool.self, forKey: .stepsNoteSeen) ?? false
    }

    /// The switch from its stored JSON; off and the note not seen when there is none or it cannot be read.
    public static func stored(_ data: Data?) -> HealthSwitch {
        guard let data, let value = try? JSONDecoder().decode(HealthSwitch.self, from: data) else {
            return HealthSwitch()
        }
        return value
    }
}

/// When a run may start: only while Raavu is on screen and the phone is unlocked, never in the
/// background.
public enum HealthExportPolicy {
    /// A run on opening the app (`.appActive`) waits at least this many seconds after the start of the
    /// last run, whatever its trigger, unless that run failed (see `mayRun`).
    public static let minSpacingOnOpen: TimeInterval = 300

    /// True when all of these hold: the switch is on, Apple Health is available, the app is active, the
    /// phone's protected data is available (it is unlocked), Health allows at least one of sleep and
    /// steps, and the phone's ring store is not syncing. For `.appActive` also: no run started within
    /// `minSpacingOnOpen` before `now` (`lastRunAt`: when the last run started, whatever its trigger;
    /// nil when there was none), unless that run stopped on a failure (`lastRunFailed`), so that the
    /// next opening tries again, as the failure line says (`HealthWording.failed`). A `lastRunAt` after
    /// `now` (the phone's clock was set back) holds `.appActive` back until `now` is `minSpacingOnOpen`
    /// past it, however far ahead it is, unless that run failed; the other triggers still run.
    /// `lastRunFailed` has no default, so a caller always says whether the last run failed.
    public static func mayRun(_ trigger: HealthTrigger, switchOn: Bool, healthAvailable: Bool, appActive: Bool,
                              protectedDataAvailable: Bool, anyTypeAllowed: Bool, storeBusy: Bool,
                              lastRunAt: Date?, lastRunFailed: Bool, now: Date) -> Bool {
        guard switchOn, healthAvailable, appActive, protectedDataAvailable, anyTypeAllowed, !storeBusy else {
            return false
        }
        if trigger == .appActive, !lastRunFailed, let last = lastRunAt,
           now < last.addingTimeInterval(minSpacingOnOpen) {
            return false
        }
        return true
    }
}
