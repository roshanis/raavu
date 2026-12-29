import Foundation

// What the "Apple Health" card in Settings shows, worked out from plain values so it is tested on
// Linux: the switch, the footer, the status lines, "About steps in Health" and the Remove button. The app
// fills the inputs from HealthKit and its own storage; nothing here talks to Health.

/// Whether Health lets Raavu write one kind of data (sleep or steps).
public enum HealthShare: Sendable, Equatable {
    /// The person was not asked yet.
    case notAsked
    /// Writing is allowed.
    case allowed
    /// Writing is not allowed.
    case refused
}

/// What the card needs from the last stored run (`health.last-report`): when it started, whether it
/// stopped on a failure, and how many times around a clock change it left out. Read from the JSON of the
/// whole run report; the report's other numbers are not needed here.
public struct HealthLastRun: Equatable, Sendable, Codable {
    /// The run's start, Unix seconds.
    public var at: Int64
    /// The run stopped on a failure.
    public var failed: Bool
    /// Step counts and nights left out because the ring's clock could not be placed.
    public var clockSkips: Int

    public init(at: Int64, failed: Bool, clockSkips: Int = 0) {
        self.at = at
        self.failed = failed
        self.clockSkips = clockSkips
    }

    private enum CodingKeys: String, CodingKey {
        case at, failed, clockSkips
    }

    /// `at` and `failed` must be there; a missing `clockSkips` reads as 0. Other keys are ignored.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        at = try c.decode(Int64.self, forKey: .at)
        failed = try c.decode(Bool.self, forKey: .failed)
        clockSkips = try c.decodeIfPresent(Int.self, forKey: .clockSkips) ?? 0
    }

    /// When the run started.
    public var startedAt: Date { Date(timeIntervalSince1970: TimeInterval(at)) }

    /// The last run from its stored JSON; nil when there is none or it cannot be read.
    public static func stored(_ data: Data?) -> HealthLastRun? {
        guard let data else { return nil }
        return try? JSONDecoder().decode(HealthLastRun.self, from: data)
    }
}

/// How the last "Remove what Raavu sent to Health" ended, while the card still shows it.
public struct HealthRemoval: Equatable, Sendable {
    /// Entries Health said it removed.
    public var removed: Int
    /// A delete or a ledger change failed.
    public var failed: Bool
    /// Health doesn't let Raavu remove them, so what it sent of them is still there.
    public var refusedSleep: Bool
    public var refusedSteps: Bool
    /// Health found none of Raavu's own to remove. Raavu can't read sleep or steps in Health, so it can't check that.
    public var foundNoSleep: Bool
    public var foundNoSteps: Bool
    /// Only the entries Raavu has a record of could be removed.
    public var olderMayRemain: Bool

    /// Entries of both kinds were found by their source, and all of them removed.
    public var nothingLeft: Bool { sure && !foundNoSleep && !foundNoSteps }

    /// Nothing went wrong, and all that is open is a kind of which nothing was found.
    public var onlyFoundNone: Bool { sure && !nothingLeft }

    private var sure: Bool { !failed && !refusedSleep && !refusedSteps && !olderMayRemain }

    public init(removed: Int, failed: Bool, refusedSleep: Bool = false, refusedSteps: Bool = false,
                foundNoSleep: Bool = false, foundNoSteps: Bool = false, olderMayRemain: Bool = false) {
        self.removed = removed
        self.failed = failed
        self.refusedSleep = refusedSleep
        self.refusedSteps = refusedSteps
        self.foundNoSleep = foundNoSleep
        self.foundNoSteps = foundNoSteps
        self.olderMayRemain = olderMayRemain
    }
}

/// One status line of the card.
public struct HealthCardLine: Equatable, Sendable {
    public enum Tone: Equatable, Sendable {
        /// A plain line in secondary ink.
        case quiet
        /// Something to act on, with the warning mark.
        case problem
        /// Work in progress, with a spinner.
        case working
        /// A finished action, with a check.
        case done
    }

    public var text: String
    public var tone: Tone

    public init(_ text: String, _ tone: Tone) {
        self.text = text
        self.tone = tone
    }
}

/// Everything the card shows.
public struct HealthCard: Equatable, Sendable {
    /// False where Apple Health is not available: the card then holds only `HealthWording.notAvailable`.
    public var showsSwitch: Bool
    public var switchOn: Bool
    /// False while a removal runs.
    public var switchEnabled: Bool
    /// Nil where Apple Health is not available.
    public var footer: String?
    public var lines: [HealthCardLine]
    /// "About steps in Health": once the note about steps was seen.
    public var showsAboutSteps: Bool
    /// "Remove what Raavu sent to Health": while Health allows writing at least one kind, whether the
    /// switch is on or off.
    public var showsRemove: Bool
    /// False while a run or a removal is in progress.
    public var removeEnabled: Bool
    /// A removal is in progress.
    public var removing: Bool

    /// The card for these inputs.
    /// - `available`: `HKHealthStore.isHealthDataAvailable()`.
    /// - `work`: the run or removal in progress (`HealthWorkQueue.current`), or nil.
    /// - `removal`: how the last removal ended, while it is still to be shown (the app forgets it when the
    ///   switch is turned on again).
    /// - `leftAlone`: the last day ("2026-12-21") that sending leaves alone since Delete all my data or a new install, or nil. Said while
    ///   sending is on, for as long as it holds back a day of the last 30.
    /// - `now`, `calendar`, `locale`: for the time of the last run (`HealthWording.sentLine`).
    ///
    /// With the switch on, the lines are, in order: "Sending to Health…" while a run is in progress;
    /// otherwise the line that Health allows neither kind; otherwise the failure line when the last run
    /// failed, or when it was sent (or "Not sent yet"; or that there is nothing to send yet, while every day so far is
    /// left alone). Then, when at least one kind is allowed, which kinds are sent, up to which day Health is left as it
    /// is, and the clock-change line when the last run left any time out. With the switch off: how the last removal ended, if it is still to be shown and no removal is in progress. Last, on or off,
    /// `HealthWording.removeLimit` while Health refuses at least one kind (not one never asked), unless a
    /// removal is in progress or the switch is on and neither kind is allowed (added in part 3b).
    public static func make(available: Bool, healthSwitch: HealthSwitch, sleep: HealthShare, steps: HealthShare,
                            lastRun: HealthLastRun?, work: HealthWorkQueue.Work?, removal: HealthRemoval?,
                            leftAlone: String? = nil, now: Date, calendar: Calendar, locale: Locale = .current) -> HealthCard {
        guard available else {
            return HealthCard(showsSwitch: false, switchOn: false, switchEnabled: false, footer: nil,
                              lines: [HealthCardLine(HealthWording.notAvailable, .quiet)], showsAboutSteps: false,
                              showsRemove: false, removeEnabled: false, removing: false)
        }
        let anyAllowed = sleep == .allowed || steps == .allowed
        var lines: [HealthCardLine] = []
        func day(_ date: Date) -> String { String(WallClock.isoMinute(date, timeZone: calendar.timeZone).prefix(10)) }
        // The run's window is today and the 29 calendar days before it.
        let first = calendar.date(byAdding: .day, value: -29, to: now).map(day)
        let leftAlone = leftAlone.flatMap { last in first.map { last >= $0 } == true ? last : nil }
        if healthSwitch.on {
            if work == .run {
                lines.append(HealthCardLine(HealthWording.sendingNow, .working))
            } else if !anyAllowed {
                lines.append(HealthCardLine(HealthWording.notAllowed, .problem))
            } else if let lastRun, lastRun.failed {
                lines.append(HealthCardLine(HealthWording.failed, .problem))
            } else if let leftAlone, leftAlone >= day(now) {
                lines.append(HealthCardLine(HealthWording.nothingToSendYet, .quiet))
            } else if let leftAlone, let lastRun, leftAlone >= day(lastRun.startedAt) {
                // That run had only days that are left alone.
                lines.append(HealthCardLine(HealthWording.notSentYet, .quiet))
            } else {
                let sent = HealthWording.sentLine(lastRun: lastRun?.startedAt, now: now, calendar: calendar,
                                                  locale: locale)
                lines.append(HealthCardLine(sent, .quiet))
            }
            if let kinds = HealthWording.sendingLine(sleep: sleep == .allowed, steps: steps == .allowed) {
                lines.append(HealthCardLine(kinds, .quiet))
            }
            if anyAllowed, let leftAlone {
                lines.append(HealthCardLine(HealthWording.leftAloneLine(through: leftAlone, locale: locale), .quiet))
            }
            if anyAllowed, let skipped = HealthWording.clockSkipLine(lastRun?.clockSkips ?? 0) {
                lines.append(HealthCardLine(skipped, .quiet))
            }
        } else if work != .remove, let removal {
            if removal.failed {
                lines.append(HealthCardLine(HealthWording.removeFailed, .problem))
            } else if removal.removed > 0 {
                lines.append(HealthCardLine(HealthWording.removed(removal.removed), .done))
            }
            if let none = HealthWording.foundNone(removal) { lines.append(HealthCardLine(none, .quiet)) }
            if removal.olderMayRemain { lines.append(HealthCardLine(HealthWording.olderMayRemain, .problem)) }
        }
        // Remove cannot delete a kind Health refuses (design 3.9). With the switch on and neither kind
        // allowed, `notAllowed` already points to the same page in Health.
        let anyRefused = sleep == .refused || steps == .refused
        if anyRefused, work != .remove, !(healthSwitch.on && !anyAllowed) {
            lines.append(HealthCardLine(HealthWording.removeLimit, .problem))
        }
        return HealthCard(showsSwitch: true, switchOn: healthSwitch.on, switchEnabled: work != .remove,
                          footer: healthSwitch.on ? HealthWording.footerOn(after: leftAlone, locale: locale) : HealthWording.footerOff,
                          lines: lines, showsAboutSteps: healthSwitch.stepsNoteSeen, showsRemove: anyAllowed,
                          removeEnabled: work == nil, removing: work == .remove)
    }
}
