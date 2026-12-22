// RingSync: what a sync is asked to do, how long it waits, and what it reports.
// Source of truth: the iPhone plan's "Sync design" (order of each sync, how much per sync, replies end
// on protocol markers with timeouts only as a safety net) and docs/PROTOCOL.md §4–§7.
import RingGuard
import RingProtocol
import RingTime

/// How much history one sync pulls (the plan's "How much per sync").
public enum SyncScope: Sendable, Equatable {
    /// The morning pull: days 0...6 of activity, heart-rate log and HRV, today's stress, and the three
    /// V2 histories (sleep, SpO2, temperature).
    case full
    /// Any other sync of the day: today's activity, heart-rate log, HRV and stress, and the skin
    /// temperature history (so the day's temperature keeps coming in after the morning pull; the reply
    /// is one small V2 request, three 50-byte frames). Sleep and SpO2 are left to the morning pull,
    /// unless the sync is asked to read last night again (`SyncOptions.rereadNight`).
    case todayOnly
    /// A today-only sync on a new calendar day: today's requests, plus yesterday's activity (`43` with
    /// days_ago 1), so the steps walked after the last sync of yesterday come in. Nothing else of
    /// yesterday is asked for again; the morning's full pull has it. Like `todayOnly`, it also reads the
    /// skin temperature history.
    case todayAndYesterday
    /// Today's steps only, for opening the app between the automatic syncs: activity (`43`) with
    /// days_ago 0, and with days_ago 1 too when `yesterday` (yesterday's late evening was not read yet).
    /// No other history, and with `SyncOptions.stepsOnly` no battery or settings reads either: the one
    /// request that may be sent more often than the automatic syncs.
    case steps(yesterday: Bool)

    /// Whether this scope reads only the steps (`steps(yesterday:)`).
    public var isStepsOnly: Bool {
        switch self {
        case .steps: return true
        case .full, .todayOnly, .todayAndYesterday: return false
        }
    }
}

/// What one sync is asked to do. The guard mode decides what may actually be written.
public struct SyncOptions: Sendable, Equatable {
    public var scope: SyncScope
    /// The "live open" flag: a live reading may still be running, so the sync starts with the two live
    /// stops (`6A 01 00 00`, `6A 03 00 00`; docs/PROTOCOL.md §8, "always send the stop").
    public var liveOpen: Bool
    /// Read the five logging settings (§5). Allowed from read-only mode on.
    public var readSettings: Bool
    /// The shared settings profile. Owner mode writes the settings that drifted from it, then reads
    /// them back; below owner mode the drift is only reported.
    public var settingsProfile: SettingsProfile?
    /// Set the ring's clock after the history pull, when the guard allows it (owner mode only).
    public var setClock: Bool
    /// The language byte that follows the time (§4).
    public var clockLanguage: ClockLanguage
    /// Read the battery at the start and at the end of the sync (steps 2 and 8 of the plan's order).
    public var readBattery: Bool
    /// Read last night again in a today-only sync (`.todayOnly`, `.todayAndYesterday`): the V2 sleep and
    /// SpO2 frames come before the temperature frames, in the full pull's order. For a morning pull that
    /// came before the night was over (the person slept on, or had only just got up), so the night would
    /// otherwise stay cut short until the next morning. Both requests are part of every full pull;
    /// nothing new is sent to the ring. `.full` reads them anyway, and `.steps` never does.
    ///
    /// In a today-only sync the two requests are extras (`SyncPlan.extraCommands`): the sync runs for
    /// the day's data and they ride along. When the ring does not answer one of them, the sync still
    /// reads the rest and is not marked partial for it, and a ring that is silent on the sleep request
    /// is not sent the SpO2 request.
    public var rereadNight: Bool

    public init(scope: SyncScope = .full, liveOpen: Bool = false, readSettings: Bool = true,
                settingsProfile: SettingsProfile? = nil, setClock: Bool = true,
                clockLanguage: ClockLanguage = .english, readBattery: Bool = true,
                rereadNight: Bool = false) {
        self.scope = scope
        self.liveOpen = liveOpen
        self.readSettings = readSettings
        self.settingsProfile = settingsProfile
        self.setClock = setClock
        self.clockLanguage = clockLanguage
        self.readBattery = readBattery
        self.rereadNight = rereadNight
    }

    /// A sync that reads today's steps and nothing else (`SyncScope.steps`): no live stops, no battery,
    /// no settings, no clock. Only activity `43` with days_ago 0 (and 1 when `yesterday`) is sent.
    public static func stepsOnly(yesterday: Bool) -> SyncOptions {
        SyncOptions(scope: .steps(yesterday: yesterday), liveOpen: false, readSettings: false,
                    settingsProfile: nil, setClock: false, readBattery: false)
    }
}

/// The safety-net timeouts. Replies end on the protocol's own markers; these only stop a wait that
/// would otherwise never end.
public struct SyncTimeouts: Sendable, Equatable {
    /// Finding and connecting to the ring. A first connection after a long idle can take about 40 s
    /// (docs/PROTOCOL.md §9).
    public var connect: Duration
    /// Discovering the two services and turning on notifications.
    public var discovery: Duration
    /// From a request to its first reply packet.
    public var firstReply: Duration
    /// The stall detector: the longest quiet gap between two packets of one reply.
    public var stall: Duration
    /// The longest a whole UART reply may take.
    public var request: Duration
    /// The longest a whole V2 reply may take (several notifications per frame).
    public var bigDataRequest: Duration
    /// For a request whose reply may not come at all (live stop, set time, settings writes; §4, §5, §8).
    public var optionalReply: Duration
    /// Stress and HRV: once all 48 slots of the day are in (§6.3), how long to wait for the 0xFF end
    /// marker before taking the reply as complete.
    public var endMarkerGrace: Duration
    /// Temperature (one V2 frame per day, §7.2): once at least one whole frame is in, the quiet gap
    /// after which the reply counts as complete with the frames received so far. The R09 sends its
    /// three frames back to back and ends with days_ago 00, which ends the wait at once; this gap only
    /// matters when a later frame never comes. It equals `stall`, so no gap the stall detector would
    /// allow inside one reply can cut a frame off, and it stays far below `bigDataRequest`.
    public var bigDataFrameGap: Duration
    /// After a timeout or a stall: how long to let late packets of that request drain before the next
    /// request, so they cannot be read as part of it.
    public var settle: Duration
    /// After this many requests in a row end without a usable reply, the ring is taken to have stopped
    /// answering and the sync ends. An extra request (`SyncPlan.extraCommands`) that stays silent is
    /// left out of the row: it neither adds to it nor breaks it.
    public var maxFailuresInARow: Int

    public init(connect: Duration = .seconds(45), discovery: Duration = .seconds(45),
                firstReply: Duration = .seconds(5), stall: Duration = .seconds(3),
                request: Duration = .seconds(20), bigDataRequest: Duration = .seconds(40),
                optionalReply: Duration = .seconds(1), endMarkerGrace: Duration = .seconds(1),
                bigDataFrameGap: Duration = .seconds(3), settle: Duration = .seconds(1),
                maxFailuresInARow: Int = 2) {
        self.connect = connect
        self.discovery = discovery
        self.firstReply = firstReply
        self.stall = stall
        self.request = request
        self.bigDataRequest = bigDataRequest
        self.optionalReply = optionalReply
        self.endMarkerGrace = endMarkerGrace
        self.bigDataFrameGap = bigDataFrameGap
        self.settle = settle
        self.maxFailuresInARow = maxFailuresInARow
    }

    public static let standard = SyncTimeouts()
}

/// How one request ended.
public enum SyncStepStatus: Sendable, Equatable {
    /// The reply ended on its protocol marker (or, for stress and HRV, all 48 slots arrived; for
    /// temperature, the ring went quiet after at least one whole frame).
    case complete
    /// No reply came, and none was promised (live stop, set time, settings writes).
    case noReplyNeeded
    /// No reply at all before the timeout.
    case timedOut
    /// The reply started and then stopped before its end marker (the stall detector).
    case stalled
    /// The ring answered with the request id | 0x80 (docs/PROTOCOL.md §2).
    case errorReply(UInt8)
    /// A V2 frame of the requested type failed its CRC (§3). The chunks are stored raw (and not
    /// decoded) and the request is sent once more; the next step is that retry.
    case corruptFrameRetried
    /// A V2 frame of the requested type failed its CRC (§3) again on the retry.
    case corruptFrame
    /// The guard refused the request in this mode or context, as it should (for example the clock set
    /// in read-only mode, or before the history is in). Nothing was written. Not a failure.
    case notAllowed(GuardRefusal)
    /// The guard refused a request the engine expected to pass. Nothing was written.
    case refused(GuardRefusal)
    /// The sync ended (disconnect or cancel) while this request was waiting for its reply.
    case interrupted

    /// Whether the request got what it needed.
    public var isSuccess: Bool {
        switch self {
        case .complete, .noReplyNeeded, .notAllowed, .corruptFrameRetried: return true
        default: return false
        }
    }
}

/// One request of a sync and how it went.
public struct SyncStepReport: Sendable, Equatable {
    public let command: RingCommand
    public let status: SyncStepStatus
    /// Packets (UART) or notification chunks (V2) received for it.
    public let packets: Int
    /// Rows stored from its reply, per kind.
    public let rows: [String: Int]
    /// Whether the request was an extra of this sync (`SyncPlan.extraCommands`): one the sync does not
    /// need. It is reported here like any other request, and what its reply held is stored the same
    /// way, but a reply that did not come in whole does not make the sync partial, and a silent one
    /// does not end the sync.
    public let extra: Bool

    public init(command: RingCommand, status: SyncStepStatus, packets: Int, rows: [String: Int],
                extra: Bool = false) {
        self.command = command
        self.status = status
        self.packets = packets
        self.rows = rows
        self.extra = extra
    }
}

/// Why a sync ended early or did not finish cleanly.
public enum SyncFailure: Error, Sendable, Equatable, CustomStringConvertible {
    /// Finding or connecting to the ring failed.
    case connect(RingLinkError)
    /// The services or characteristics were not found, or notifications could not be turned on.
    case discovery(RingLinkError)
    /// A write failed.
    case write(RingLinkError)
    /// The ring disconnected during the sync.
    case disconnected(String?)
    /// Several requests in a row got no usable reply.
    case ringStoppedAnswering
    /// The sync was cancelled.
    case cancelled
    /// Storing a reply failed. The text is the database's message.
    case storage(String)
    /// The sync reached its end, but this many of the requests it needs did not get a usable reply
    /// (extras are not counted; `SyncStepReport.extra`).
    case incomplete(failedRequests: Int)
    /// The sync reached its end, but the ring's date moved on during the history pull (its midnight
    /// passed), so some replies may be dated a day off or were held raw; the clock was not set, and the next
    /// full pull reads the days again (issue 191).
    case ringDateChanged
    /// The sync reached its end, but the zone the ring's clock keeps is not known, and the ring's activity
    /// replies did not show its date for every other reply (`RingDateProof`), so readings dated only as
    /// "days ago" were held raw, or the clock was not set because the ring's midnight could have passed. The next full
    /// pull reads them again.
    case ringDateUnknown
    /// Another sync on this engine is still running.
    case alreadyRunning

    public var description: String {
        switch self {
        case .connect(let error): return "connect: \(error)"
        case .discovery(let error): return "discovery: \(error)"
        case .write(let error): return "write: \(error)"
        case .disconnected(let why): return "the ring disconnected" + (why.map { " (\($0))" } ?? "")
        case .ringStoppedAnswering: return "the ring stopped answering"
        case .cancelled: return "cancelled"
        case .storage(let message): return "storage: \(message)"
        case .incomplete(let n): return "incomplete: \(n) request(s) without a usable reply"
        case .ringDateChanged: return "incomplete: the ring's date changed during the sync"
        case .ringDateUnknown: return "incomplete: the ring's date is not known"
        case .alreadyRunning: return "another sync is running"
        }
    }
}

/// The result of one sync.
public struct SyncResult: Sendable, Equatable {
    public enum Outcome: Sendable, Equatable {
        /// Every request the sync needs got what it needed. An extra (`SyncStepReport.extra`) may have
        /// gone without a usable reply; `steps` says so.
        case complete
        /// The sync reached its end, but some requests it needs did not get a usable reply. What did
        /// arrive is stored.
        case partial
        /// The sync ended early (connect, disconnect, the ring stopped answering, storage). Whatever
        /// arrived before is stored.
        case failed
        /// The sync was cancelled. Whatever arrived before is stored.
        case cancelled
    }

    public var outcome: Outcome
    /// Why the sync was not complete; nil when it was.
    public var failure: SyncFailure?
    /// The sync_runs key: the wall-clock minute the sync started.
    public var startedAt: WallMinute
    /// The guard mode in force: min(build mode, marker mode).
    public var mode: GuardMode
    /// Rows stored per kind over the whole sync.
    public var rows: [String: Int]
    /// The last battery reading of the sync.
    public var battery: BatteryStatus?
    /// From the start of the connect to the end of the disconnect, on the monotonic clock.
    public var duration: Duration
    /// Every request in the order sent (or refused).
    public var steps: [SyncStepReport]
    /// The settings the ring reported (§5), after any owner-mode writes.
    public var settings: [RingSetting]
    /// Profile settings the ring does not match: drift found in read-only mode, or writes the
    /// read-back did not confirm in owner mode.
    public var settingsDrift: [RingSetting]
    /// The time written to the ring's clock, when owner mode set it.
    public var clockSetTo: WallSecond?
    /// The clock set once it was written, confirmed or not (the ring may have taken a write whose reply
    /// never came, for example on a cancel), with the phone's UTC offset at that moment. The app keeps
    /// that offset as the ring's zone (issue 191).
    public var clockWrite: ClockWrite?
    /// Whether the ring still looked connected at system level after the disconnect.
    public var systemHold: Bool
    /// Unsolicited packets seen during the sync (device events, packet size; §8).
    public var unsolicitedPackets: Int
    /// Notifications that were not valid 16-byte packets with a correct checksum.
    public var badPackets: Int

    /// Whether today's activity reply (`43` with days_ago 0: today's steps) came in whole. Its rows are
    /// stored before the next request, so this holds whatever became of the rest of the sync, and the
    /// app keeps the sync's start as the time today's steps are "as of". False when that request timed
    /// out, stalled, was refused or was not sent.
    public var todaysStepsRead: Bool {
        steps.contains { $0.command == .activity(daysAgo: 0) && $0.status == .complete }
    }

    /// Whether yesterday's activity reply (`43` with days_ago 1) came in whole: in a full pull, or in a
    /// sync that also asked for yesterday's steps. False when it timed out, stalled, was refused or was
    /// not sent.
    public var yesterdaysStepsRead: Bool {
        steps.contains { $0.command == .activity(daysAgo: 1) && $0.status == .complete }
    }

    /// Whether the sync got as far as its first request: the ring was found and connected, and a
    /// request was at least tried (a step is recorded for every request the sync gets to, also one the
    /// guard refuses or whose write fails). False when finding or connecting to the ring failed.
    public var reachedRing: Bool { !steps.isEmpty }

    /// How many nights the ring's sleep reply held (V2 sleep; the ring sends its recent nights each
    /// time): the sleep sessions stored from a reply that came in whole. A full pull asks for it, and
    /// a today-only sync that reads last night again (`SyncOptions.rereadNight`). 0 when the reply was
    /// empty, timed out, stalled or was corrupt twice, and when the request was refused or never
    /// reached. The sessions are stored before the next request, so the count holds whatever became of
    /// the rest of the sync. A reply that comes only after its request gave up counts as 0 here too,
    /// whatever became of its chunks (`ios/RingKit/README.md` has the rules for late packets). The
    /// caller takes the night as not read, and the ring still has it for the next read.
    public var nightsRead: Int {
        steps.filter { $0.command == .v2(.sleep) && $0.status == .complete }
            .reduce(0) { $0 + ($1.rows["sleep_sessions"] ?? 0) }
    }

    /// Steps the guard refused, with why.
    public var refusals: [(command: RingCommand, refusal: GuardRefusal)] {
        steps.compactMap { step -> (command: RingCommand, refusal: GuardRefusal)? in
            switch step.status {
            case .notAllowed(let refusal), .refused(let refusal): return (command: step.command, refusal: refusal)
            default: return nil
            }
        }
    }
}

/// Where a sync is, for the "Updating…" line.
public struct SyncProgress: Sendable, Equatable {
    public enum Stage: Sendable, Equatable {
        case connecting
        case discovering
        /// Waiting for the reply to this request.
        case request(RingCommand)
        case disconnecting
        case finished(SyncResult.Outcome)
    }

    public var stage: Stage
    /// Requests finished so far.
    public var completedRequests: Int
    /// Requests planned (the owner-mode settings writes are added when they are known).
    public var plannedRequests: Int
    /// In a full pull: today's block of history requests (`SyncPlan.todayBlockCount`: today and last
    /// night) has been answered and stored, whatever each reply's status, and the older days are still to
    /// come. The app may show what is stored now. False in every other sync, and before that point.
    public var todayStored: Bool
    /// With `todayStored`: whether today's activity reply (`43`, days_ago 0) came in whole in this sync, as
    /// `SyncResult.todaysStepsRead` says at the end. False in every other report.
    public var todaysStepsRead: Bool

    public init(stage: Stage, completedRequests: Int, plannedRequests: Int, todayStored: Bool = false,
                todaysStepsRead: Bool = false) {
        self.stage = stage
        self.completedRequests = completedRequests
        self.plannedRequests = plannedRequests
        self.todayStored = todayStored
        self.todaysStepsRead = todayStored && todaysStepsRead
    }

    /// Whether the app may show what is stored now, before the sync ends: today's block is stored and
    /// today's steps came in whole, so the steps shown and the time they are "as of" (this sync's start)
    /// come from the same read. When today's steps reply was cut or missing, the screens keep the data as
    /// it was when the sync started, steps and time together, until the sync ends.
    public var showsTodayEarly: Bool { todayStored && todaysStepsRead }

    /// 0...1, for a progress bar.
    public var fractionComplete: Double {
        if case .finished = stage { return 1 }
        guard plannedRequests > 0 else { return 0 }
        return min(1, Double(completedRequests) / Double(plannedRequests))
    }
}

/// The requests of one sync, in the plan's order.
public enum SyncPlan {
    /// The history requests (steps 4–6 of the plan's "Order of each sync"): for today activity `43`, the
    /// heart-rate log `15` for today's midnight and HRV `39`; for `.todayAndYesterday`, then yesterday's
    /// activity `43` (days_ago 1) alone; then stress `37` (today only); then, for a full pull, the V2
    /// sleep, SpO2 and temperature frames, and for a today-only pull the V2 temperature frames alone
    /// (daytime skin temperature), or all three when it reads last night again (`rereadNight`). A full
    /// pull then reads days 1...6 the same way (`43`, `15`, `39` for each), after today's block
    /// (`todayBlockCount`): today and last night come first, in the order a today-only sync that reads the
    /// night again has always used, so the screens can show them before the older days are in
    /// (`SyncProgress.todayStored`). `.steps` is activity `43` alone: days_ago 0, then days_ago 1 when it
    /// asks for yesterday.
    public static func historyCommands(scope: SyncScope, today: RingDay,
                                       rereadNight: Bool = false) -> [RingCommand] {
        let days: ClosedRange<Int>
        switch scope {
        case .full: days = RingCommand.daysAgoRange
        case .todayOnly, .todayAndYesterday: days = 0...0
        case .steps(let yesterday):
            return yesterday ? [.activity(daysAgo: 0), .activity(daysAgo: 1)] : [.activity(daysAgo: 0)]
        }
        func day(_ n: Int) -> [RingCommand] {
            var out: [RingCommand] = [.activity(daysAgo: n)]
            if let day = today.adding(days: -n) { out.append(.hrLog(day: day)) }
            out.append(.hrv(daysAgo: n))
            return out
        }
        var commands = day(days.lowerBound)
        if scope == .todayAndYesterday { commands.append(.activity(daysAgo: 1)) }
        commands.append(.stress)
        if scope == .full || rereadNight {
            commands += [.v2(.sleep), .v2(.spo2), .v2(.temperature)]
        } else {
            commands.append(.v2(.temperature))
        }
        for n in days.dropFirst() { commands += day(n) }
        return commands
    }

    /// The same requests in the order for a ring whose date the zone does not give (`RingDateProof`): the first and
    /// the last activity request stand around everything dated as "days ago", and the heart-rate days, asked
    /// for by date, come after all the activity they can. No two requests of one kind follow each other: a
    /// reply the ring sends twice would pass for the next one's.
    static func historyCommandsByRingDate(scope: SyncScope, today: RingDay, rereadNight: Bool = false) -> [RingCommand] {
        let usual = historyCommands(scope: scope, today: today, rereadNight: rereadNight)
        guard scope == .full else {
            // One heart-rate day: last.
            func isHeartRate(_ command: RingCommand) -> Bool { if case .hrLog = command { return true } else { return false } }
            return usual.filter { !isHeartRate($0) } + usual.filter(isHeartRate)
        }
        func heartRate(_ n: Int) -> [RingCommand] { today.adding(days: -n).map { [.hrLog(day: $0)] } ?? [] }
        var commands: [RingCommand] = [.activity(daysAgo: 0), .stress, .activity(daysAgo: 1), .v2(.sleep), .activity(daysAgo: 2), .v2(.spo2),
                                       .activity(daysAgo: 3), .v2(.temperature), .activity(daysAgo: 4), .hrv(daysAgo: 0),
                                       .activity(daysAgo: 5), .hrv(daysAgo: 1)]
        for n in 0...4 { commands += heartRate(n) + [.hrv(daysAgo: n + 2)] }
        return commands + heartRate(5) + [.activity(daysAgo: 6)] + heartRate(6)
    }

    /// How many of a full pull's history requests (`historyCommands`) make up today's block: today's
    /// activity, heart-rate log and HRV, stress, and the V2 sleep, SpO2 and temperature frames. Once they
    /// are stored the engine reports `SyncProgress.todayStored`. Nil for every other scope, whose history
    /// is today's block already.
    public static func todayBlockCount(scope: SyncScope, today: RingDay) -> Int? {
        guard scope == .full else { return nil }
        let all = historyCommands(scope: .full, today: today)
        guard let end = all.firstIndex(of: .v2(.temperature)) else { return nil }
        return end + 1
    }

    /// The history requests of a sync that the sync does not need (its extras): the V2 sleep and SpO2
    /// requests of a today-only sync that reads last night again (`rereadNight`). Such a sync runs for
    /// the day's data, and the two requests ride along with it, so a reply of theirs that does not come
    /// in whole must not spoil the sync: it is not marked partial for it, and a ring that is silent on
    /// one does not end it (`SyncStepReport.extra`), so as far as the ring's silence goes the sync ends
    /// as it would have ended without them. An extra that is answered counts like any answered request:
    /// it shows the ring is there. Once the ring was silent on an extra, the extras after it are not
    /// sent in that sync, so a ring that does not answer costs one wait (`SyncTimeouts.firstReply`,
    /// then `settle`), not two. What an extra cannot give back is the time it takes: a sync whose
    /// background time runs out, or whose link drops, ends as any sync does. In a full pull the same
    /// two requests are needed like every other, and a steps-only sync never sends them.
    public static func extraCommands(scope: SyncScope, rereadNight: Bool) -> [RingCommand] {
        switch scope {
        case .todayOnly, .todayAndYesterday: return rereadNight ? [.v2(.sleep), .v2(.spo2)] : []
        case .full, .steps: return []
        }
    }

    /// The requests a sync sends whatever the mode: live stops (when the live flag is set), battery
    /// (unless `readBattery` is off), settings reads (when asked for), history, battery again. The engine
    /// adds the clock set before the last battery read when it is asked for (the guard decides whether it
    /// is written), and in owner mode the settings writes and their read-back once the drift is known.
    public static func commands(options: SyncOptions, today: RingDay) -> [RingCommand] {
        var commands: [RingCommand] = []
        if options.liveOpen { commands += [.liveStop(.heartRate), .liveStop(.spo2)] }
        if options.readBattery { commands.append(.battery) }
        if options.readSettings { commands += SettingKind.allCases.map { .settingsRead($0) } }
        commands += historyCommands(scope: options.scope, today: today, rereadNight: options.rereadNight)
        if options.readBattery { commands.append(.battery) }
        return commands
    }
}

/// A clock set the sync wrote to the ring (`SyncResult.clockWrite`, and `SyncEngine`'s `onClockWrite` as it
/// happens).
public struct ClockWrite: Sendable, Equatable {
    public enum Outcome: String, Sendable, Equatable {
        /// Written; no answer yet. The ring may already have taken it.
        case sending
        /// The ring answered with its set-time reply.
        case acknowledged
        /// The ring sent no reply in time, which the set-time request allows: the usual success.
        case sent
        /// The ring answered with an error reply: it kept its old clock.
        case rejected
        /// The wait ended without an answer some other way (timeout, stall, cancel, disconnect): unknown.
        case unconfirmed
    }

    /// The wall time written.
    public var wall: WallSecond
    /// The phone's UTC offset when `wall` was read, when known.
    public var offsetSeconds: Int?
    /// The offset the ring's clock was taken to keep before this write (`RingClockZone.ringOffsetSeconds`).
    /// Nil when none was remembered.
    public var previousOffsetSeconds: Int?
    /// Whether the ring was known to keep `previousOffsetSeconds` (`RingClockZone.confirmed`).
    public var previousConfirmed: Bool
    /// When that was not known: the latest date the ring can have shown before this write.
    public var ringDay: RingDay?
    public var outcome: Outcome

    public init(wall: WallSecond, offsetSeconds: Int?, previousOffsetSeconds: Int? = nil, previousConfirmed: Bool = false,
                ringDay: RingDay? = nil, outcome: Outcome) {
        self.wall = wall
        self.offsetSeconds = offsetSeconds
        self.previousOffsetSeconds = previousOffsetSeconds
        self.previousConfirmed = previousConfirmed
        self.ringDay = ringDay
        self.outcome = outcome
    }

    /// What the phone keeps about the ring's clock after this write. Pure, so it is tested through the next
    /// sync (`ChaosLoopTests`).
    /// - `day`: the day of the last clock set the ring took; nil: the next full sync sets the clock again.
    /// - `offsetSeconds`: the offset its clock keeps. Written but unanswered (or the app stopped before the
    ///   answer): the ring most likely took it, so the new one. Rejected: the ring kept its old clock.
    /// - `confirmed`: whether the ring is known to keep that offset. An unanswered set leaves it unknown,
    ///   unless both offsets are the same.
    /// - `log`: whether it goes in the clock-set log as a set the ring took.
    /// - `maybe`: whether it goes there as one the ring may have taken, so Apple Health leaves out what could
    ///   belong to either zone.
    public var kept: (day: String?, offsetSeconds: Int?, confirmed: Bool, log: Bool, maybe: Bool) {
        let offset = offsetSeconds ?? previousOffsetSeconds
        switch outcome {
        case .acknowledged, .sent: return (wall.minute.ringDay.iso, offset, offset != nil, true, false)
        case .sending, .unconfirmed:
            return (nil, offset, previousConfirmed && offset == previousOffsetSeconds, false, true)
        case .rejected: return (nil, previousOffsetSeconds, previousConfirmed, false, false)
        }
    }
}
