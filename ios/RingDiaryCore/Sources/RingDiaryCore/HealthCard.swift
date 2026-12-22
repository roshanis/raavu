import Foundation

// What the "Apple Health" card on the Ring tab shows, worked out from plain values so it is tested on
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
    /// Only the entries Raavu has a record of could be removed.
    public var olderMayRemain: Bool

    /// Nothing Raavu sent is left in Health, as far as it can tell.
    public var nothingLeft: Bool { !failed && !refusedSleep && !refusedSteps && !olderMayRemain }

    public init(removed: Int, failed: Bool, refusedSleep: Bool = false, refusedSteps: Bool = false,
                olderMayRemain: Bool = false) {
        self.removed = removed
        self.failed = failed
        self.refusedSleep = refusedSleep
        self.refusedSteps = refusedSteps
        self.olderMayRemain = olderMayRemain
    }
}

/// For each kind, the last day ("2026-12-21") whose entries sending leaves alone since Delete all my data, or nil.
public struct HealthLeftAlone: Equatable, Sendable {
    public var sleep: String?
    public var steps: String?

    public init(sleep: String? = nil, steps: String? = nil) {
        self.sleep = sleep
        self.steps = steps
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
    /// - `leftAlone`: said while sending is on, for as long as it holds back a day of the last 30.
    /// - `now`, `calendar`, `locale`: for the time of the last run (`HealthWording.sentLine`).
    ///
    /// With the switch on, the lines are, in order: "Sending to Health…" while a run is in progress;
    /// otherwise the line that Health allows neither kind; otherwise the failure line when the last run
    /// failed, or when it was sent (or "Not sent yet"). Then, when at least one kind is allowed, which kinds
    /// are sent, up to which day Health is left as it is, and the clock-change line when the last run left any time out. With the switch off: how
    /// the last removal ended, if it is still to be shown and no removal is in progress. Last, on or off,
    /// `HealthWording.removeLimit` while Health refuses at least one kind (not one never asked), unless a
    /// removal is in progress or the switch is on and neither kind is allowed (added in part 3b).
    public static func make(available: Bool, healthSwitch: HealthSwitch, sleep: HealthShare, steps: HealthShare,
                            lastRun: HealthLastRun?, work: HealthWorkQueue.Work?, removal: HealthRemoval?,
                            leftAlone: HealthLeftAlone = HealthLeftAlone(), now: Date, calendar: Calendar, locale: Locale = .current) -> HealthCard {
        guard available else {
            return HealthCard(showsSwitch: false, switchOn: false, switchEnabled: false, footer: nil,
                              lines: [HealthCardLine(HealthWording.notAvailable, .quiet)], showsAboutSteps: false,
                              showsRemove: false, removeEnabled: false, removing: false)
        }
        let anyAllowed = sleep == .allowed || steps == .allowed
        var lines: [HealthCardLine] = []
        if healthSwitch.on {
            if work == .run {
                lines.append(HealthCardLine(HealthWording.sendingNow, .working))
            } else if !anyAllowed {
                lines.append(HealthCardLine(HealthWording.notAllowed, .problem))
            } else if let lastRun, lastRun.failed {
                lines.append(HealthCardLine(HealthWording.failed, .problem))
            } else {
                let sent = HealthWording.sentLine(lastRun: lastRun?.startedAt, now: now, calendar: calendar,
                                                  locale: locale)
                lines.append(HealthCardLine(sent, .quiet))
            }
            if let kinds = HealthWording.sendingLine(sleep: sleep == .allowed, steps: steps == .allowed) {
                lines.append(HealthCardLine(kinds, .quiet))
            }
            let first = String(WallClock.isoMinute(now.addingTimeInterval(-29 * 86_400), timeZone: calendar.timeZone).prefix(10))
            if let days = HealthWording.leftAloneLine(sleep: sleep == .allowed ? leftAlone.sleep.flatMap { $0 >= first ? $0 : nil } : nil,
                                                      steps: steps == .allowed ? leftAlone.steps.flatMap { $0 >= first ? $0 : nil } : nil,
                                                      locale: locale) {
                lines.append(HealthCardLine(days, .quiet))
            }
            if anyAllowed, let skipped = HealthWording.clockSkipLine(lastRun?.clockSkips ?? 0) {
                lines.append(HealthCardLine(skipped, .quiet))
            }
        } else if work != .remove, let removal {
            lines.append(removal.failed ? HealthCardLine(HealthWording.removeFailed, .problem)
                                        : HealthCardLine(HealthWording.removed(removal.removed), .done))
            if removal.olderMayRemain { lines.append(HealthCardLine(HealthWording.olderMayRemain, .problem)) }
        }
        // Remove cannot delete a kind Health refuses (design 3.9). With the switch on and neither kind
        // allowed, `notAllowed` already points to the same page in Health.
        let anyRefused = sleep == .refused || steps == .refused
        if anyRefused, work != .remove, !(healthSwitch.on && !anyAllowed) {
            lines.append(HealthCardLine(HealthWording.removeLimit, .problem))
        }
        return HealthCard(showsSwitch: true, switchOn: healthSwitch.on, switchEnabled: work != .remove,
                          footer: healthSwitch.on ? HealthWording.footerOn : HealthWording.footerOff,
                          lines: lines, showsAboutSteps: healthSwitch.stepsNoteSeen, showsRemove: anyAllowed,
                          removeEnabled: work == nil, removing: work == .remove)
    }
}
