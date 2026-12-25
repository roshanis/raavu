// RingSync: one sync with the ring, from connect to disconnect.
// Source of truth: docs/PROTOCOL.md (what each request is and how its reply ends) and the iPhone plan's
// "Sync design" (the order of each sync, replies ending on protocol markers, timeouts only as a safety
// net, raw replies committed before the next request, the clock set only after the history pull).
//
// The engine builds no bytes. Every request goes through `PacketGuard.prepare`, which encodes it and
// checks it in the effective mode, min(build mode, marker mode); the link writes only the
// `GuardedWrite` that comes back. Every reply is followed by RingProtocol's `ReplyTracker` and stored
// through `RingHistory.syncSessionAsync`, raw first, as soon as it ends, so a sync cut off at any point
// keeps everything it got. The phone's build mode is owner for the clock set alone: it passes no
// settings profile and builds the engine with `settingsWrites: false`, so no setting is ever written.
import Foundation
import RingGuard
import RingKit
import RingProtocol
import RingTime

/// Drives one sync at a time over a `RingLink`.
///
/// Give the engine its own `RingHistory` (for example one opened on the same database file): it uses it
/// only from inside this actor, and the screens keep theirs. Cancel a running sync with `cancel()` or by
/// cancelling the task that awaits `run`; the engine stores the part of the reply that already arrived,
/// disconnects and reports `.cancelled`.
public actor SyncEngine {
    public nonisolated let link: any RingLink
    /// The mode this build was approved for. The phone passes `.owner`, for the clock set alone (see
    /// `settingsWrites`); the default is `.readOnly`.
    public nonisolated let buildMode: GuardMode
    /// False: settings are never written, whatever the mode and the options; drift is only reported.
    /// The phone passes false, so its owner mode lets through the clock set alone.
    public nonisolated let settingsWrites: Bool
    public nonisolated let timeouts: SyncTimeouts

    private let history: RingHistory
    private let markerMode: @Sendable () -> GuardMode
    private let wallNow: @Sendable () -> WallSecond
    private let ringClock: RingClockZone?
    private let clock: any SyncClock
    private let onProgress: (@Sendable (SyncProgress) -> Void)?
    private let onClockWrite: (@Sendable (ClockWrite) -> Void)?
    private let onZoneLost: (@Sendable () -> Void)?
    /// A projection only for this pull. The dated activity replies can disprove it.
    private var runRingOffset: Int?
    /// The offset the ring's clock is taken to keep between runs of this engine: `ringClock`'s at first,
    /// then the one each clock write left (`ClockWrite.kept`), so a second run of the
    /// same engine dates by what the first one did.
    private var rememberedOffset: Int?
    private let cancelFlag = CancelFlag()
    private var running = false

    /// - Parameters:
    ///   - markerMode: the mode the owner's marker allows, read before every request, so lowering the
    ///     marker lowers the guard at once. The effective mode is min(`buildMode`, marker).
    ///   - wallNow: the phone's local wall clock (the clock the ring is set to).
    ///   - ringClock: the zone the ring's clock was last set in, and the phone's clock with its UTC offset
    ///     (issue 191). When given, its `phoneNow` is read instead of `wallNow`. The ring dates HRV, stress,
    ///     sleep, SpO2 and temperature only as "days ago" from its own date, so they are dated, and heart
    ///     rate is asked for, by the ring's wall clock: the phone's, moved by the difference
    ///     (`RingClockZone.differenceSeconds`). With no zone kept (before this app's first clock set, or
    ///     after a reinstall) the ring's clock is taken as the phone's, as without `ringClock`. Nil: `wallNow` is the ring's clock.
    ///   - clock: the monotonic clock for timeouts; `FakeRing` passes its virtual clock.
    ///   - onProgress: called on this actor at each stage; hop to the main actor to show it.
    ///   - settingsWrites: false turns settings writes off even in owner mode (see `settingsWrites`).
    public init(link: any RingLink, history: RingHistory, buildMode: GuardMode = .readOnly,
                settingsWrites: Bool = true,
                markerMode: @escaping @Sendable () -> GuardMode, wallNow: @escaping @Sendable () -> WallSecond,
                ringClock: RingClockZone? = nil,
                clock: any SyncClock = SystemSyncClock(), timeouts: SyncTimeouts = .standard,
                onProgress: (@Sendable (SyncProgress) -> Void)? = nil,
                onClockWrite: (@Sendable (ClockWrite) -> Void)? = nil,
                onZoneLost: (@Sendable () -> Void)? = nil) {
        self.link = link
        self.history = history
        self.buildMode = buildMode
        self.settingsWrites = settingsWrites
        self.markerMode = markerMode
        self.wallNow = wallNow
        self.ringClock = ringClock
        self.clock = clock
        self.timeouts = timeouts
        self.onProgress = onProgress
        self.onClockWrite = onClockWrite
        self.onZoneLost = onZoneLost
        self.runRingOffset = ringClock?.ringOffsetSeconds
        self.rememberedOffset = ringClock?.ringOffsetSeconds
    }

    /// One reading of the phone's clock: its wall time and, when the app gives it, its UTC offset at that
    /// same moment, so the two never straddle a zone change.
    nonisolated func phoneNow() -> PhoneTime {
        ringClock?.phoneNow() ?? PhoneTime(wall: wallNow(), offsetSeconds: nil)
    }

    /// How far the ring's clock is ahead of the phone's at `now`, in seconds (0 when unknown).
    func ringDifference(_ now: PhoneTime) -> Int {
        guard ringClock != nil else { return 0 }
        return RingClockZone.differenceSeconds(ring: runRingOffset, phone: now.offsetSeconds)
    }

    /// The ring's wall clock at `now`: the phone's, moved by `ringDifference`. Counted in seconds, so a
    /// sync at 23:59:58 keeps its day.
    func ringWall(_ now: PhoneTime) -> WallSecond { now.projected(in: runRingOffset) }


    /// Asks the running sync to stop. It stops at its next packet or timeout check, keeps what it has
    /// stored, disconnects and reports `.cancelled`. A cancel before `run` starts cancels that run.
    public nonisolated func cancel() {
        cancelFlag.set()
    }

    /// The effective guard mode right now: min(build mode, marker mode).
    public var effectiveMode: GuardMode { min(buildMode, markerMode()) }

    // MARK: - One sync

    /// Runs one sync: connect, discover, the requests in the plan's order, disconnect, then the
    /// system-hold check. Never throws: everything that happened is in the result, and the run is
    /// logged in sync_runs ("ok", or "failed" with the reason).
    public func run(_ options: SyncOptions = SyncOptions()) async -> SyncResult {
        let startedAtWall = phoneNow().wall
        let started = clock.elapsed
        let state = RunState(mode: effectiveMode)
        state.batteryRequested = options.readBattery
        guard !running else {
            return result(state, options: options, startedAt: startedAtWall.minute, started: started,
                          failure: .alreadyRunning)
        }
        running = true
        defer {
            running = false
            cancelFlag.clear()
        }
        runRingOffset = rememberedOffset
        // Not through `self`: the engine keeps its link.
        link.stampArrivals { [ringClock, wallNow] in ringClock?.phoneNow() ?? PhoneTime(wall: wallNow(), offsetSeconds: nil) }

        // Add bounded date checks and recovery reads only when needed.
        state.planned = SyncPlan.commands(options: options, today: startedAtWall.minute.ringDay).count
            + (options.setClock ? 1 : 0)

        var failure: SyncFailure?
        do {
            try await history.syncSessionAsync(at: startedAtWall.minute) { (session: RingSyncSession) async throws -> Void in
                state.session = session
                defer {
                    if let trigger = options.trigger {
                        let elapsed = (state.requestsOverAt ?? self.clock.elapsed) - started
                        let (secs, attos) = elapsed.components
                        let ms = Int(max(0, secs * 1000 + attos / 1_000_000_000_000_000))
                        session.telemetry = SyncRunTelemetry(
                            durationMs: ms,
                            trigger: trigger,
                            scope: options.scope.label,
                            packets: state.packetsReceived,
                            wholeStepDays: self.wholeStepDays(state).map(\.iso)
                        )
                    }
                }
                try await self.connectAndDiscover(state)
                // An unbound phone may have changed zones while connecting. Do not
                // project the clock until the link is ready to read the history.
                let today = self.phoneNow().wall.minute.ringDay
                do {
                    try await self.requests(options, today: today, state: state, session: session)
                } catch {
                    // Even a cancelled closing read can leave a clock rejection
                    // queued. Count it before the session writes its failure log.
                    if state.clockWrite != nil { await self.closeLink(state) }
                    // A disconnect must not strand replies already safe to place.
                    try self.flush(state, session: session)
                    throw error
                }
                // Finish any outstanding clock decision before logging the outcome.
                if state.clockWrite != nil { await self.closeLink(state) }
                // Extras are not counted: they ride along with a sync that runs for something else.
                let failed = state.steps.filter { !$0.status.isSuccess && !$0.extra }.count
                if failed > 0 { throw SyncFailure.incomplete(failedRequests: failed) }
                // A date conflict or a rollover can leave part of the history unread.
                if state.ringDateChanged || state.stepsMissing { throw SyncFailure.ringDateChanged }
            }
        } catch let error as SyncFailure {
            failure = error
        } catch is CancellationError {
            failure = .cancelled
        } catch {
            failure = .storage("\(error)")
        }
        if !state.disconnected { await closeLink(state) }
        // The system-hold check waits a few seconds and then asks the system (after a sync that reached the
        // pinned ring it answers at once: that is never a hold); after a cancel there is no
        // time for that (the background time ran out), and asking at once could mistake this app's own
        // connection, still being taken down, for a hold. So a cancelled sync never reports a hold.
        if failure != SyncFailure.cancelled {
            state.systemHold = await link.checkSystemHold()
        }
        if failure == SyncFailure.connect(.heldBySystem) { state.systemHold = true }
        let outcome = result(state, options: options, startedAt: startedAtWall.minute, started: started,
                             failure: failure)
        report(.finished(outcome.outcome), state)
        return outcome
    }

    // MARK: - Steps

    private func connectAndDiscover(_ state: RunState) async throws {
        try checkCancelled()
        report(.connecting, state)
        do {
            try await link.connect(timeout: timeouts.connect)
        } catch let error as RingLinkError {
            throw SyncFailure.connect(error)
        } catch is CancellationError {
            throw SyncFailure.cancelled
        } catch {
            throw SyncFailure.connect(.connectFailed("\(error)"))
        }
        try checkCancelled()
        report(.discovering, state)
        do {
            try await link.discover(timeout: timeouts.discovery)
        } catch let error as RingLinkError {
            throw SyncFailure.discovery(error)
        } catch is CancellationError {
            throw SyncFailure.cancelled
        } catch {
            throw SyncFailure.discovery(.discoveryFailed("\(error)"))
        }
    }

    /// The plan's "Order of each sync".
    private func requests(_ options: SyncOptions, today: RingDay, state: RunState,
                          session: RingSyncSession) async throws {
        // 1. Live stops, when a live reading may still be running.
        if options.liveOpen {
            for kind in LiveKind.allCases {
                _ = try await exchange(.liveStop(kind), state: state, session: session)
            }
        }

        // 2. Battery (not in a steps-only sync).
        if options.readBattery {
            try await readBattery(state: state, session: session)
        }

        // 3. Settings reads; owner mode writes the settings that drifted from the profile.
        if options.readSettings {
            for kind in SettingKind.allCases {
                if let setting = try await readSetting(kind, state: state, session: session) {
                    state.settings.append(setting)
                }
            }
            if let profile = options.settingsProfile {
                try await applyProfile(profile, state: state, session: session)
            }
        }

        // 4–6. History: days 0...6 (or today) of 43, 15 and 39; then 37; then the V2 frames (in a
        //      today-only sync the temperature alone, or all three when it reads last night again; the
        //      sleep and SpO2 requests are then extras, which cannot spoil the sync they ride along with).
        let extras = SyncPlan.extraCommands(scope: options.scope, rereadNight: options.rereadNight)
        var historyComplete = true
        // Set once the ring was silent on an extra. The extras after it are then not sent: a ring that
        // does not answer the sleep request would most likely leave the SpO2 request unanswered too, and
        // each such wait is time the requests the sync needs may not have (in the background iOS allows
        // a sync only a limited time).
        var extraUnanswered = false
        let todayBlock = SyncPlan.todayBlockCount(scope: options.scope, today: today)
        let pullStart = phoneNow()
        state.stepsOnly = options.scope.isStepsOnly
        let zoneUnknown = ringClock != nil && runRingOffset == nil
        if runRingOffset == nil { runRingOffset = pullStart.offsetSeconds }
        state.pullStart = pullStart
        state.ringToday = ringWall(pullStart).minute.ringDay
        for (index, planned) in SyncPlan.historyCommands(scope: options.scope, today: today,
                                                         rereadNight: options.rereadNight).enumerated() {
            var command = planned
            if case .hrLog = planned {
                let now = phoneNow()
                let day = historyDay(now, state)
                // Keep the phone week anchored as on main. Only dated
                // evidence should displace its oldest day during a pull.
                if let next = state.dates.nextHeartDay(today: day, phone: today,
                                                       full: options.scope == .full) {
                    command = .hrLog(day: next)
                    state.dates.asked.insert(next)
                } else {
                    state.ringDateChanged = true
                    state.planned -= 1
                    continue
                }
            }
            if let todayBlock, index >= todayBlock, !state.announcedToday, !state.ringDateChanged,
               state.dates.pending.isEmpty, state.steps.contains(where: {
                   $0.command == .hrLog(day: state.ringToday ?? today) && $0.status == .complete
               }) {
                state.announcedToday = true
                report(.request(command), state, todayStored: true)
            }
            let extra = extras.contains(command)
            if extra && extraUnanswered {
                state.planned -= 1
                continue
            }
            let badBefore = state.badPackets
            let step = try await historyRequest(command, state: state, session: session, extra: extra)
            if case .activity = command, !options.scope.isStepsOnly {
                try await checkChange(command, state: state, session: session)
            }
            // Moving the clock back can erase activity, so what the ring has for these two days must be here.
            if options.setClock, case .activity(let ago) = command, ago <= 1, step.status == .complete {
                let first = PullDates.activitySlots(step.packets)
                if !first.whole {
                    state.planned += 1
                    let again = try await exchange(command, state: state, session: session, dateCheck: true)
                    try await checkChange(command, state: state, session: session)
                    let second = PullDates.activitySlots(again.packets)
                    // The same undamaged answer twice is how this ring counts, and can't hold the clock back for good.
                    let asBefore = second == first && !first.damaged && state.badPackets == badBefore
                    // A second reply that says it has fewer than the first said doesn't replace what was lost.
                    let covers = second.whole && first.slots.isSubset(of: second.slots) && second.total >= first.total
                    if again.status != .complete || !(covers || asBefore) {
                        state.stepsMissing = true
                    }
                }
            }
            // Every reply that was asked for, an extra's too, must be in whole before the clock is set.
            if step.status != .complete { historyComplete = false }
            if extra && step.unanswered { extraUnanswered = true }
        }
        // Even an apparently consistent offset may be stale. Check any
        // waiting tail before deciding what can be published or re-read.
        if !options.scope.isStepsOnly { try await confirmFirstDate(state, session: session) }
        try await confirmTail(state, session: session)
        try flush(state, session: session)
        if !state.dates.reread.isEmpty {
            // Even a successful recovery cannot make an uncertain rollover
            // whole. Keep the originals and bracket this single extra pass.
            state.ringDateChanged = true
            let originals = state.dates.reread
            let day = state.dates.observed
            state.dates.reread.removeAll()
            state.dates.recovering = true
            for reply in originals {
                let command = reply.command
                state.planned += 1
                let step = try await historyRequest(command, state: state, session: session, extra: extras.contains(command))
                if step.status != .complete { historyComplete = false }
            }
            let repeats = state.dates.pending
            try await confirmTail(state, session: session)
            if let day {
                let sure = day == state.dates.observed && state.dates.pending.isEmpty && state.dates.reread.isEmpty
                try recoverPreviousDay(originals, repeats: repeats, day: day, sure: sure, state: state, session: session)
            }
            try flush(state, session: session)
            state.dates.recovering = false
        }
        let end = phoneNow()
        let finalDay = historyDay(end, state)
        var expected = options.scope == .full ? PullDates.week(finalDay) : [finalDay]
        // A short pull on a ring already ahead of the phone still owes
        // the earlier phone day that the original plan would have read.
        if options.scope != .full, state.dates.observed == finalDay, today < finalDay,
           PullDates.week(finalDay).contains(today) {
            expected.append(today)
        }
        // A late correction can leave one edge outside both candidate weeks
        // (two dates apart), or the sole HR slot in a today-and-yesterday read
        // may have gone out before yesterday supplied the first usable date.
        // Use a single guarded read after the intervening history, never a
        // duplicate. A rollover always stays partial.
        let missing = expected.filter { !state.dates.asked.contains($0) }
        if !options.scope.isStepsOnly, !state.ringDateChanged,
           state.dates.observed == finalDay, missing.count == 1, let day = missing.first {
            state.planned += 1
            let repair = try await exchange(.hrLog(day: day), state: state, session: session)
            if repair.status == .complete { state.dates.asked.insert(day) }
            else { historyComplete = false }
        }
        if (!state.dates.dateOnly && ringDay(from: pullStart, to: phoneNow()) != state.ringToday) ||
            (!options.scope.isStepsOnly && !state.dates.asked.isSuperset(of: expected)) {
            state.ringDateChanged = true
        }
        // With no saved zone, another date on the ring contradicts nothing that was known. When its activity
        // showed the same date up to the end, everything is stored and the clock can be set. Refusing would
        // repeat on every sync for as long as the two dates differ. A saved zone that proved wrong is dropped
        // first, so the next sync comes here without one.
        if zoneUnknown, state.dates.dateOnly, !state.dates.conflict, state.dates.candidate == nil,
           state.dates.pending.isEmpty, state.dates.reread.isEmpty,
           let day = state.dates.observed, let evidence = state.dates.lastEvidence, let next = day.adding(days: 1) {
            state.settledDate = SettledDate(day: day, next: next, evidence: evidence)
        }
        state.historyPulled = historyComplete && !state.stepsMissing && !options.scope.isStepsOnly &&
            !state.ringDateChanged && (!state.dates.invalidated || state.settledDate != nil)

        // 7. The clock, only after the history pull. The guard refuses it below owner mode, and before
        //    the history flag is set; either way nothing is written.
        if options.setClock {
            let now = phoneNow()
            state.clockPending = now
            let step: Step
            do {
                step = try await exchange(.setTime(now.wall, language: options.clockLanguage), state: state,
                                          session: session)
            } catch {
                // Cancelled or disconnected after the write: whether the ring took it is unknown.
                settleClockWrite(.unconfirmed, state: state)
                throw error
            }
            if step.written {
                switch step.status {
                case .complete: settleClockWrite(.acknowledgedOpen, state: state)
                // Silence is the usual success. A late error reply can still reject it (`lateClockRejection`).
                case .noReplyNeeded: settleClockWrite(.silent, state: state)
                case .errorReply: settleClockWrite(.rejected, state: state)
                default: settleClockWrite(.unconfirmed, state: state)
                }
            }
            if step.written && step.status.isSuccess { state.clockSetTo = now.wall }
        }

        // 8. Battery again (not in a steps-only sync).
        if options.readBattery {
            try await readBattery(state: state, session: session)
        }
    }

    /// Closing the queue and taking its contents are one operation on the link.
    /// This also runs on cancellation. A battery packet can precede an already
    /// delivered 81, so silence is tentative until this point.
    private func closeLink(_ state: RunState) async {
        if state.requestsOverAt == nil { state.requestsOverAt = clock.elapsed }
        report(.disconnecting, state)
        let tail = await link.disconnectAndDrain()
        state.disconnected = true
        guard state.clockWrite != nil else { return }
        for event in tail {
            if case .uart(let bytes) = event, let packet = try? RingPacket(validating: bytes) {
                _ = lateClockRejection(packet, state: state)
            }
        }
        if state.clockWrite?.outcome == .silent, state.closingBatteryReceived {
            settleClockWrite(.sent, state: state)
        } else if state.clockWrite?.outcome == .acknowledgedOpen {
            if state.closingBatteryReceived || !state.batteryRequested {
                settleClockWrite(.acknowledged, state: state)
            } else {
                invalidate(state)
            }
        }
    }

    /// Keeps the clock write's outcome so far, passes it on (the app keeps it at once, so it holds even if the app is
    /// stopped before the sync ends), and keeps the ring's offset for a later run of this engine.
    private func settleClockWrite(_ outcome: ClockWrite.Outcome, state: RunState) {
        guard var write = state.clockWrite else { return }
        write.outcome = outcome
        state.clockWrite = write
        if outcome == .rejected || outcome == .rejectedLate { state.clockSetTo = nil }
        if ringClock != nil { rememberedOffset = write.ringOffsetSeconds }
        onClockWrite?(write)
    }

    /// An error reply to the clock set that comes after its wait ended (the ring was taken as silent):
    /// the ring kept its old clock. The set's step becomes the error reply it is, as if it had come in
    /// time, so the sync ends partial and a later one sets the clock again.
    private func lateClockRejection(_ packet: RingPacket, state: RunState) -> Bool {
        guard packet.isErrorReply, packet.commandID == RingCommandID.setTime,
              state.clockWrite?.outcome == .silent || state.clockWrite?.outcome == .acknowledgedOpen else { return false }
        // The current request did not accept this packet. Count it with
        // the clock step even when it was waiting at disconnect.
        state.packetsReceived += 1
        settleClockWrite(.rejectedLate, state: state)
        invalidate(state)
        if let i = state.steps.lastIndex(where: { if case .setTime = $0.command { return true } else { return false } }) {
            let step = state.steps[i]
            state.steps[i] = SyncStepReport(command: step.command, status: .errorReply(RingCommandID.setTime | 0x80),
                                            packets: step.packets + 1, rows: step.rows, extra: step.extra)
        }
        return true
    }

    private func readBattery(state: RunState, session: RingSyncSession) async throws {
        let step = try await exchange(.battery, state: state, session: session)
        guard step.status == .complete, let bytes = step.packets.last,
              let packet = try? RingPacket(validating: bytes), let status = BatteryStatus(reply: packet) else { return }
        if state.clockWrite != nil { state.closingBatteryReceived = true }
        state.battery = status
        do {
            try session.recordBattery(percent: status.percent, charging: status.charging, at: phoneNow().wall.minute)
        } catch {
            throw SyncFailure.storage("\(error)")
        }
    }

    private func readSetting(_ kind: SettingKind, state: RunState,
                             session: RingSyncSession) async throws -> RingSetting? {
        let step = try await exchange(.settingsRead(kind), state: state, session: session)
        guard step.status == .complete, let bytes = step.packets.last,
              let packet = try? RingPacket(validating: bytes) else { return nil }
        return RingSetting(readReply: packet, kind: kind)
    }

    /// Settings that the ring reported and that differ from the profile. A setting whose read failed is
    /// never written blindly. Owner mode writes them and reads them back; below owner mode they are
    /// only reported.
    private func applyProfile(_ profile: SettingsProfile, state: RunState,
                              session: RingSyncSession) async throws {
        let read = state.settings
        let drift = profile.settings.filter { wanted in
            read.contains { $0.kind == wanted.kind } && !read.contains(wanted)
        }
        guard !drift.isEmpty else { return }
        guard effectiveMode >= .owner, settingsWrites else {
            state.settingsDrift = drift
            return
        }
        state.planned += drift.count * 2
        for setting in drift {
            _ = try await exchange(.settingsWrite(setting), state: state, session: session)
        }
        var readBack: [RingSetting] = []
        for setting in drift {
            if let value = try await readSetting(setting.kind, state: state, session: session) {
                readBack.append(value)
            }
        }
        state.settings = state.settings.map { old in readBack.first { $0.kind == old.kind } ?? old }
        state.settingsDrift = drift.filter { !readBack.contains($0) }
    }

    // MARK: - One request

    /// What one request produced.
    private struct Step {
        var status: SyncStepStatus
        /// The accepted UART packets, or every V2 chunk received, in arrival order.
        var packets: [[UInt8]]
        /// Whether the request was written (false when the guard refused it).
        var written: Bool

        /// Whether the wait gave up without a single packet: the ring was silent on this request.
        var unanswered: Bool { (status == .timedOut || status == .stalled) && packets.isEmpty }
    }

    /// Sends one request through the guard and follows its reply to its end marker, a timeout, a stall,
    /// an error reply, a disconnect or a cancel. Whatever arrived is stored before this returns or
    /// throws. Throws only what ends the whole sync. `extra` marks a request the sync does not need
    /// (`SyncPlan.extraCommands`): its step is reported as one, and its silence never ends the sync.
    private func exchange(_ command: RingCommand, state: RunState, session: RingSyncSession,
                          retry: Bool = false, extra: Bool = false, dateCheck: Bool = false) async throws -> Step {
        try checkCancelled()
        // The clock set is checked against the phone's clock it writes; a heart-rate day against the ring's.
        let now = phoneNow()
        let hostNow: WallSecond
        switch command {
        case .hrLog where state.dates.observed != nil:
            hostNow = now.labelTime(for: historyDay(now, state), hint: runRingOffset) ?? now.wall
        default: hostNow = now.wall
        }
        let context = GuardContext(buildMode: buildMode, markerMode: markerMode(), hostNow: hostNow,
                                   historyPulled: state.historyPulled)
        let request: GuardedWrite
        do {
            request = try PacketGuard.prepare(command, context: context)
        } catch let refusal as GuardRefusal {
            let expected = refusal.kind == .mode || refusal.kind == .needsHistoryFirst
            let status: SyncStepStatus = expected ? .notAllowed(refusal) : .refused(refusal)
            finish(command, status, packets: 0, rows: [:], extra: extra, state: state)
            return Step(status: status, packets: [], written: false)
        } catch {
            let status = SyncStepStatus.refused(GuardRefusal(.payloadShape, "the request cannot be encoded"))
            finish(command, status, packets: 0, rows: [:], extra: extra, state: state)
            return Step(status: status, packets: [], written: false)
        }

        report(.request(command), state)
        let stamp = SendStamp()
        let pending = state.clockPending.map {
            ClockWrite(wall: $0.wall, offsetSeconds: $0.offsetSeconds,
                       previousOffsetSeconds: rememberedOffset, outcome: .sending)
        }
        let offset = runRingOffset, day = state.ringToday, start = state.pullStart, settled = state.settledDate
        do {
            // The link can throw after the final check, even after transmitting.
            // Install the same pending write on either exit so the outer catch
            // can publish .unconfirmed and a second run cannot reuse the hint.
            defer {
                if case .setTime = command, stamp.value != nil {
                    state.clockWrite = pending
                    rememberedOffset = nil
                }
            }
            let sent = try await link.write(request, onlyIf: { [onClockWrite] in
                let instant = self.phoneNow()
                if case .setTime = command, let pending, let start {
                    guard instant.offsetSeconds == pending.offsetSeconds,
                          instant.wall.minute.ringDay == pending.wall.minute.ringDay,
                          abs(instant.wall.secondsSince1970 - pending.wall.secondsSince1970) <= 120
                    else { return false }
                    if let settled {
                        // Only the ring's date is known, not its zone. Moving its clock forward erases nothing. To move
                        // it back, no zone may have reached the next date since the activity was read.
                        guard settled.day < instant.wall.minute.ringDay || !instant.spansMidnight(of: settled.next, since: settled.evidence, hint: nil,
                                                     otherZones: true) else { return false }
                    } else {
                        guard self.ringDay(from: start, to: instant, ringOffset: offset,
                                           drift: RingClockZone.driftSeconds) == day else { return false }
                    }
                    // Publish uncertainty on the link queue, before writeValue.
                    // An app killed inside the write must never reuse the old hint.
                    stamp.mark(instant)
                    onClockWrite?(pending)
                } else {
                    stamp.mark(instant)
                }
                return true
            })
            guard sent else {
                let status = SyncStepStatus.notAllowed(
                    GuardRefusal(.needsHistoryFirst, "the clock may have changed before the write"))
                finish(command, status, packets: 0, rows: [:], extra: extra, state: state)
                return Step(status: status, packets: [], written: false)
            }
        } catch let error as RingLinkError {
            finish(command, .interrupted, packets: 0, rows: [:], extra: extra, state: state)
            throw SyncFailure.write(error)
        } catch {
            finish(command, .interrupted, packets: 0, rows: [:], extra: extra, state: state)
            if isCancelled || error is CancellationError { throw SyncFailure.cancelled }
            throw SyncFailure.write(.writeFailed("\(error)"))
        }

        var wait = ReplyWait(command: command, sentAt: clock.elapsed, timeouts: timeouts)
        var times: [PhoneTime] = []
        var ending: SyncFailure?
        // Whether a one-frame-per-day V2 reply (temperature) ended on its quiet gap rather than on the
        // frame for today: a frame may still be on its way.
        var endedOnQuiet = false
        while wait.status == nil {
            if isCancelled {
                ending = .cancelled
                break
            }
            let now = clock.elapsed
            if let expired = wait.statusIfExpired(at: now, retry: retry) {
                wait.status = expired
                endedOnQuiet = wait.tracker.endsOnQuiet
                break
            }
            let arrived: RingArrival?
            do {
                arrived = try await link.nextArrival(timeout: wait.deadline - now)
            } catch {
                ending = (isCancelled || error is CancellationError) ? SyncFailure.cancelled : SyncFailure.disconnected("\(error)")
                break
            }
            guard let arrived else { continue }
            switch arrived.event {
            case .disconnected(let why):
                ending = .disconnected(why)
            case .uart(let bytes):
                guard let packet = try? RingPacket(validating: bytes) else {
                    state.badPackets += 1
                    continue
                }
                let before = wait.packets.count
                if !wait.accept(packet, bytes: bytes, at: clock.elapsed),
                   !lateClockRejection(packet, state: state), packet.isUnsolicited {
                    state.unsolicitedPackets += 1
                }
                if wait.packets.count > before { times.append(arrived.at ?? phoneNow()) }
            case .bigData(let chunk):
                let before = wait.packets.count
                wait.accept(chunk: chunk, at: clock.elapsed, retry: retry)
                if wait.packets.count > before { times.append(arrived.at ?? phoneNow()) }
            }
            if ending != nil { break }
        }

        let status: SyncStepStatus = ending == nil ? (wait.status ?? .interrupted) : .interrupted
        if ending == nil, status == .timedOut || status == .stalled || endedOnQuiet {
            // Late packets of this request drain into its own reply, so they are stored with it and the
            // next request cannot take them as its own. The step keeps its status (timeout, stall, or
            // what the quiet gap of a temperature reply made it: complete, or a corrupt frame).
            do {
                try await settle(&wait, state: state, times: &times)
            } catch let failure as SyncFailure {
                ending = failure
            } catch {
                ending = .disconnected("\(error)")
            }
        }

        state.packetsReceived += wait.packets.count   // also those of a reply that can't be stored
        // Raw first: whatever arrived is stored before the next request (or before the sync ends).
        let rows = try store(command, packets: wait.packets, sent: stamp.value ?? now, times: times,
                             state: state, session: session, acceptDate: !dateCheck || status == .complete)
        finish(command, status, packets: wait.packets.count, rows: rows, extra: extra, state: state)
        if case .activity(let ago) = command, ago > 0 {
            let days = Set(history.ingestor.decoder.steps(wait.packets).map(\.start.ringDay))
            state.stepDays[ago] = status == .complete && days.count == 1 ? days.first : nil
        }
        if let ending { throw ending }

        let step = Step(status: status, packets: wait.packets, written: true)
        if !step.unanswered {
            // Any packet, or a reply that ended some other way, shows the ring is there.
            state.silentInARow = 0
        } else if !extra {
            state.silentInARow += 1
            if state.silentInARow >= timeouts.maxFailuresInARow { throw SyncFailure.ringStoppedAnswering }
        }
        // A silent extra is left out of the row: it neither adds to it nor breaks it, so as far as the
        // ring's silence goes the sync ends as it would have ended without the extra.
        return step
    }

    /// The days before the ring's today whose steps came in whole, oldest first: the reply was complete and holds that
    /// day's date, and nothing speaks against the ring's date being the same all through the pull. A day without a step
    /// is not in it.
    private func wholeStepDays(_ state: RunState) -> [RingDay] {
        guard !state.ringDateChanged, !state.stepsMissing, !state.dates.conflict, state.dates.candidate == nil,
              state.dates.pending.isEmpty, let start = state.pullStart, let today = state.dates.observed ?? state.ringToday,
              state.dates.dateOnly || ringDay(from: start, to: phoneNow()) == today else { return [] }
        return state.stepDays.filter { today.adding(days: -$0.key) == $0.value }.map(\.value).sorted()
    }

    /// The ring's date, when it is the same all through `from` to `to`, also with the ring's
    /// clock up to `drift` seconds off. Nil: its midnight may have passed.
    private func ringDay(from: PhoneTime, to: PhoneTime) -> RingDay? { ringDay(from: from, to: to, ringOffset: runRingOffset, drift: 0) }

    private nonisolated func ringDay(from: PhoneTime, to: PhoneTime, ringOffset: Int?, drift: Int64) -> RingDay? {
        let first = WallSecond(secondsSince1970: from.projected(in: ringOffset).secondsSince1970 - drift)?.minute.ringDay
        let last = WallSecond(secondsSince1970: to.projected(in: ringOffset).secondsSince1970 + drift)?.minute.ringDay
        return first == last ? first : nil
    }

    /// A saved offset is a hint. Either clock can put these bytes within
    /// the drift margin of midnight, even inside the same quarter hour.
    private func possibleMidnight(from: PhoneTime, to: PhoneTime) -> Bool {
        let margin = RingClockZone.driftSeconds
        return ringDay(from: from, to: to, ringOffset: runRingOffset, drift: margin) == nil ||
            ringDay(from: from, to: to, ringOffset: to.offsetSeconds, drift: margin) == nil
    }

    /// A failed check must cover every plausible rollover that caused us
    /// to wait, including a third zone catching up to the phone's date.
    private func rolloverPossible(_ state: RunState, since evidence: PhoneTime, through last: PhoneTime) -> Bool {
        possibleMidnight(from: evidence, to: last) ||
            state.dates.couldAdvance(to: last.wall.minute.ringDay, at: last, hint: runRingOffset)
    }

    /// Keep the clock used to detect a midnight separate from the day used
    /// to label a reply. A contradicted hint is never replaced by a guessed zone.
    private func historyDay(_ now: PhoneTime, _ state: RunState) -> RingDay {
        // A slow ring may still be on the previous day after the
        // projected midnight. Use the last demonstrated week for HR.
        state.dates.observed ?? ringWall(now).minute.ringDay
    }

    private func historyTime(_ now: PhoneTime, _ state: RunState) -> WallSecond? {
        if state.dates.dateOnly, let day = state.dates.observed {
            return now.labelTime(for: day, hint: nil)
        }
        return ringWall(now)
    }

    /// Rollover recovery has the same one-retry limit for a bad V2 frame as the original read.
    private func historyRequest(_ command: RingCommand, state: RunState, session: RingSyncSession,
                                extra: Bool) async throws -> Step {
        let first = try await exchange(command, state: state, session: session, extra: extra)
        guard first.status == .corruptFrameRetried else { return first }
        return try await exchange(command, state: state, session: session, retry: true, extra: extra)
    }

    /// A request can receive its predecessor's packets. A single new date is
    /// insufficient to move the remaining history. Repeat that read at most
    /// once, without recursing through the history plan.
    private func checkChange(_ command: RingCommand, state: RunState, session: RingSyncSession) async throws {
        guard let candidate = state.dates.candidate else { return }
        // A timeout on this retry cannot turn an impossible midday jump into
        // evidence of midnight. Only hold data whose day really is in doubt.
        let possible = state.dates.couldAdvance(to: candidate, at: phoneNow(), hint: runRingOffset)
        state.planned += 1
        let check = try await exchange(command, state: state, session: session, dateCheck: true)
        if state.dates.candidate != nil || check.status != .complete {
            state.ringDateChanged = true
            state.dates.conflict = possible && state.dates.candidate != nil
            state.dates.candidate = nil
            invalidate(state)
        }
    }

    /// After an activity request that did not finish, ask for one day twice in a row at the end. When replies
    /// lag behind, the first answers an earlier request, for another day, so the two disagree. Being late can only
    /// make the date too late, so the earliest date the pull saw picks the day to ask for, and a later one
    /// is never taken. Without two whole replies that agree the readings go by the expected date, as if the ring
    /// had sent no dates.
    private func confirmFirstDate(_ state: RunState, session: RingSyncSession) async throws {
        guard state.activityUnfinished, state.dates.observed == nil, let earliest = state.dates.unproven.values.min(),
              let ago = state.dates.unproven.filter({ $0.value == earliest }).keys.min() else { return }
        let command = RingCommand.activity(daysAgo: ago)
        for _ in 0..<2 {
            state.dates.unproven = [:]
            state.planned += 1
            let step = try await exchange(command, state: state, session: session, dateCheck: true)
            guard step.status == .complete, PullDates.activitySlots(step.packets).whole else { return }
            guard state.dates.observed == nil, let day = state.dates.unproven[ago], day <= earliest else { return }
            state.dates.firstAgain = day
        }
    }

    private func confirmTail(_ state: RunState, session: RingSyncSession) async throws {
        guard !state.dates.pending.isEmpty, let ago = state.dates.evidenceAgo else { return }
        // Prefer a day which actually supplied a date. If that is empty now, midnight may have moved it
        // one further back. The oldest day is gone then, so look where another day that had a date went.
        let moved = ago < 6 ? ago + 1 : state.dates.dated.filter { $0 < 5 }.max().map { $0 + 1 }
        for check in [ago] + (moved.map { [$0] } ?? []) {
            state.planned += 1
            let command = RingCommand.activity(daysAgo: check)
            let step = try await exchange(command, state: state, session: session, dateCheck: true)
            guard step.status == .complete else { break }
            try await checkChange(command, state: state, session: session)
            if state.dates.pending.isEmpty { return }
        }
        // A complete but empty 43 is no confirmation either. This makes
        // historyPulled false even when every step technically completed.
        // flush decides independently which individual replies remain safe.
        state.ringDateChanged = true
    }

    /// Commit bytes first, including for activity. A half-finished pull can be
    /// replayed safely: only labels released by resolve() produce samples.
    private func store(_ command: RingCommand, packets: [[UInt8]], sent: PhoneTime, times: [PhoneTime],
                       state: RunState, session: RingSyncSession, acceptDate: Bool) throws -> [String: Int] {
        guard let receipt = times.first else { return [:] }
        let reply = TimedReply(command: command, sent: sent, packets: packets, times: times,
                               step: state.steps.count)
        switch command {
        case .activity(let ago):
            // Steps carry their own dates. record stores raw before decoding,
            // so one batch suffices unless the cutoff or date is in doubt.
            // Even with no hint a date-line crossing can exceed 24 hours.
            let farAhead = ago == 0 && receipt.offsetSeconds.map {
                RingClockZone.offsets.upperBound - $0 >= 24 * 3600
            } == true
            let hold = farAhead || ringDifference(receipt) != 0 || state.dates.dateOnly ||
                state.dates.conflict || !state.dates.pending.isEmpty
            let recorded = try session.record(command, packets: packets, requestedAt: sent.wall.minute,
                                              receivedAt: receipt.wall.minute, hold: hold)
            let decoded = history.ingestor.decoder.steps(packets)
            let days = PullDates.activityDays(decoded, ago: ago, receipt: receipt, hint: runRingOffset)
            if acceptDate { try observe(days, ago: ago, reply: reply, state: state, session: session) }
            guard hold else { return recorded?.rows ?? [:] }
            // An old slot cannot establish today's date, even when its end
            // is right on the 30-day limit. Use the ring minute for any
            // batch that can reach that limit, including mixed dates.
            let couldBeStale = decoded.contains {
                receipt.wall.minute.minutes(since: $0.start) >= RingIngestor.pastLimitMinutes - RingLabel.maxRingMinutes
            }
            let at = days.count == 1 || couldBeStale ? historyTime(receipt, state) : receipt.wall
            return try resolve(reply, at: at, state: state, session: session)
        case .hrLog:
            let minutes = state.dates.observed == nil ? 0 :
                historyTime(receipt, state)?.minute.minutes(since: receipt.wall.minute) ?? 0
            return try session.record(command, packets: packets, requestedAt: sent.wall.minute,
                                      receivedAt: receipt.wall.minute, ringMinutes: minutes)?.rows ?? [:]
        case .hrv, .stress, .v2:
            // Framing and timestamps suffice to decide whether to wait. A
            // held batch is immutable. Append a dated copy only once resolved.
            let last = reply.lastData
            let waiting = state.dates.recovering || state.dates.dateOnly || state.dates.conflict ||
                (ringClock != nil && (state.dates.lastEvidence.map {
                    $0.quarter != last.quarter || rolloverPossible(state, since: $0, through: last)
                } ?? true))
            if waiting || reply.safeCount(offset: runRingOffset) < packets.count {
                try session.record(command, packets: packets, requestedAt: sent.wall.minute,
                                   receivedAt: receipt.wall.minute, hold: true)
                if waiting {
                    state.dates.pending.append(reply)
                    return [:]
                }
            }
            return try resolve(reply, at: ringWall(receipt), state: state, session: session)
        default: return [:]
        }
    }

    private func invalidate(_ state: RunState) {
        state.dates.invalidated = true
        rememberedOffset = nil
        onZoneLost?()
    }

    private func observe(_ days: Set<RingDay>, ago: Int, reply: TimedReply, state: RunState,
                         session: RingSyncSession) throws {
        guard let day = days.first else { return }
        // A mixed reply supplies no date. Its individually dated steps are
        // still ingestible. An independent, consistent reply can settle it.
        guard days.count == 1 else {
            if state.dates.observed == nil, state.stepsOnly || !state.activityUnfinished { state.dates.conflict = true }
            return
        }
        state.dates.dated.insert(ago)
        let now = reply.receipt
        let previous = state.dates.observed
        let changed = previous != nil && previous != day
        let contradicted = day != ringWall(now).minute.ringDay
        // Late replies after an activity request that did not finish can each pass for the next one, and then
        // several show the same wrong day. So after such a request the replies of the pull don't settle the
        // first date: only `confirmFirstDate` does. Steps carry their own dates, so a steps-only sync doesn't need this.
        if previous == nil, !state.stepsOnly, state.activityUnfinished {
            state.dates.unproven[ago] = min(day, state.dates.unproven[ago] ?? day)
            guard state.dates.firstAgain == day, PullDates.activitySlots(reply.packets).whole else { return }
        }
        if changed && (state.dates.dateOnly || contradicted) {
            guard let candidate = state.dates.candidate else {
                state.dates.candidate = day
                return
            }
            guard candidate == day else { return }
            guard state.dates.couldAdvance(to: day, at: now, hint: runRingOffset) else {
                // Repeating the wrong group still cannot move the calendar
                // at midday. Keep the demonstrated date for later data, but
                // do not write a clock over the missed activity.
                state.dates.candidate = nil
                state.ringDateChanged = true
                invalidate(state)
                return
            }
        }
        // The projected clock can catch up while the confirming request
        // is in flight. The first report still contradicted that clock.
        let earlyChange = changed && state.dates.candidate == day
        state.dates.candidate = nil
        state.dates.conflict = false
        let crossed = !state.dates.dateOnly && state.pullStart.map { ringDay(from: $0, to: now) == nil } == true
        if crossed || changed { state.ringDateChanged = true }
        if !state.dates.dateOnly && (contradicted || earlyChange) {
            state.dates.dateOnly = true
            invalidate(state)
            if previous == nil { state.ringToday = day }
        }
        // Without an earlier date, the first observation proves nothing
        // about replies that could precede the start of the reported day.
        // Check each send, including a fast ring just short of midnight.
        // When the ring is ahead, a stale hint can already show the
        // new date even though a different civil zone just reached it.
        let thirdZone = day > now.wall.minute.ringDay
        var safe: [TimedReply] = []
        for pending in state.dates.pending {
            let uncertain: Bool
            if previous == nil {
                uncertain = now.spansMidnight(of: day, since: pending.sent, hint: runRingOffset,
                                              otherZones: thirdZone)
            } else if changed, pending.splitForGood(offset: runRingOffset) {
                uncertain = true
                state.dates.split.insert(pending.step)
            } else if changed, case .hrv(let n) = pending.command, n > 0 {
                // A slow ring may have answered n just after the projected
                // midnight but before its own. It would overwrite day n-1.
                uncertain = state.dates.dateOnly || ringWall(pending.sent).minute.ringDay == day
            } else {
                uncertain = changed && state.dates.dateOnly
            }
            if uncertain {
                if !state.dates.reread.contains(where: { $0.command == pending.command }) {
                    state.dates.reread.append(pending)
                }
            } else {
                safe.append(pending)
            }
        }
        state.dates.pending = safe
        state.dates.observed = day
        state.dates.evidenceAgo = ago
        // A reply generated before midnight can arrive after it.
        state.dates.lastEvidence = reply.sent
        try flush(state, session: session, confirmed: true)
    }

    /// The ring can no longer return yesterday's stress or its oldest day.
    /// Restore those originals only when a confirmed reread shows that
    /// they, or a later reply, were made before midnight.
    private func recoverPreviousDay(_ originals: [TimedReply], repeats: [TimedReply], day: RingDay, sure: Bool,
                                    state: RunState, session: RingSyncSession) throws {
        let temp = RingCommand.v2(.temperature)
        // After an HRV request that did not finish, a late reply could pass for another day's.
        let hrvSure = state.steps.allSatisfy { step in
            if case .hrv = step.command { return step.status == .complete }
            return true
        }
        let proven = !sure ? [] : originals.filter { original in
            guard state.steps[original.step].status == .complete,
                  let current = repeats.last(where: { $0.command == original.command }),
                  state.steps[current.step].status == .complete else { return false }
            if case .hrv(let ago) = original.command {
                // Only the oldest day needs this. "No data" now must fit what the day after it had before midnight.
                let empty = (state.steps[current.step].rows["hrv"] ?? 0) == 0
                let had = state.steps.contains { $0.command == .hrv(daysAgo: ago - 1) && ($0.rows["hrv"] ?? 0) > 0 }
                guard ago == 6, hrvSure, !(empty && had) else { return false }
            }
            return original.rolledForward(to: current)
        }.map(\.step)
        let last = proven.max() ?? -1
        // Where that shows nothing, what came before midnight by the clock counts as the old day's, unless the
        // answer didn't change.
        for reply in originals where reply.step > last && !state.dates.dateOnly && state.dates.split.contains(reply.step) {
            if repeats.contains(where: { $0.command == reply.command && reply.sameAnswer(as: $0) }) { continue }
            updateRows(try resolve(reply, at: historyTime(reply.receipt, state), state: state, session: session), for: reply, state: state)
        }
        guard let yesterday = day.adding(days: -1) else { return }
        for reply in originals where reply.step <= last {
            // A short pull has no HRV(1) to cover the previous day.
            let onlyHRV = reply.command == .hrv(daysAgo: 0) &&
                !state.steps.contains { $0.command == .hrv(daysAgo: 1) && ($0.rows["hrv"] ?? 0) > 0 }
            guard reply.command == .stress || reply.command == temp || onlyHRV || proven.contains(reply.step) else { continue }
            guard let time = reply.receipt.labelTime(for: yesterday, hint: runRingOffset) else { continue }
            let result = try session.record(reply.command, packets: reply.packets, requestedAt: time.minute,
                                            receivedAt: reply.receipt.wall.minute,
                                            ringMinutes: time.minute.minutes(since: reply.receipt.wall.minute))
            updateRows(result?.rows ?? [:], for: reply, state: state)
        }
    }

    private func updateRows(_ rows: [String: Int], for reply: TimedReply, state: RunState) {
        let step = state.steps[reply.step]
        state.steps[reply.step] = SyncStepReport(command: step.command, status: step.status,
                                                 packets: step.packets, rows: rows, extra: step.extra)
    }

    private func flush(_ state: RunState, session: RingSyncSession, confirmed: Bool = false) throws {
        let pending = state.dates.pending
        state.dates.pending.removeAll()
        if state.dates.conflict || (!pending.isEmpty && !confirmed && (state.dates.dateOnly || state.dates.candidate != nil)) {
            state.ringDateChanged = true
            if !state.dates.invalidated { invalidate(state) }
            return
        }
        for reply in pending {
            // A quarter-hour boundary prompts a check, but is not by
            // itself a reason to lose data if that check fails.
            if !confirmed, let evidence = state.dates.lastEvidence,
               rolloverPossible(state, since: evidence, through: reply.lastData) {
                state.ringDateChanged = true
                continue
            }
            // Neither the phone nor a stored offset proves which side of
            // midnight an undated ring is on. Leave only disputed replies raw.
            if state.dates.observed == nil,
               ringWall(reply.sent).minute.ringDay != reply.sent.wall.minute.ringDay ||
                reply.conflictingPhoneDay(in: pending, hint: runRingOffset) {
                state.ringDateChanged = true
                continue
            }
            let rows = try resolve(reply, at: historyTime(reply.receipt, state), state: state, session: session)
            updateRows(rows, for: reply, state: state)
        }
    }

    private func resolve(_ reply: TimedReply, at: WallSecond?, state: RunState,
                         session: RingSyncSession) throws -> [String: Int] {
        guard let at else {
            state.ringDateChanged = true
            return [:]
        }
        let count: Int
        if case .activity = reply.command { count = reply.packets.count }
        else if state.dates.dateOnly { count = reply.packets.count }
        else { count = reply.safeCount(offset: runRingOffset) }
        if count < reply.packets.count { state.ringDateChanged = true }
        guard count > 0 else { return [:] }
        let date = state.dates.dateOnly ? at : ringWall(reply.sent)
        return try session.record(reply.command, packets: Array(reply.packets.prefix(count)),
                                  requestedAt: date.minute, receivedAt: reply.receipt.wall.minute,
                                  ringMinutes: at.minute.minutes(since: reply.receipt.wall.minute))?.rows ?? [:]
    }

    /// After a timeout or a stall, or a temperature reply that ended on its quiet gap: for
    /// `timeouts.settle`, late packets go to the reply that ended, as if it were still waiting, so they
    /// are stored with it and the next request cannot take them as its own. Its status stays what the
    /// wait made it. Throws on a disconnect or a cancel.
    private func settle(_ wait: inout ReplyWait, state: RunState, times: inout [PhoneTime]) async throws {
        let status = wait.status
        wait.status = nil
        defer { wait.status = status }
        let until = clock.elapsed + timeouts.settle
        while !isCancelled {
            let now = clock.elapsed
            guard now < until else { return }
            let arrived: RingArrival?
            do {
                arrived = try await link.nextArrival(timeout: until - now)
            } catch {
                if isCancelled || error is CancellationError { throw SyncFailure.cancelled }
                throw SyncFailure.disconnected("\(error)")
            }
            guard let arrived else { return }
            switch arrived.event {
            case .disconnected(let why):
                throw SyncFailure.disconnected(why)
            case .uart(let bytes):
                guard let packet = try? RingPacket(validating: bytes) else {
                    state.badPackets += 1
                    continue
                }
                let before = wait.packets.count
                if !wait.accept(packet, bytes: bytes, at: clock.elapsed),
                   !lateClockRejection(packet, state: state), packet.isUnsolicited {
                    state.unsolicitedPackets += 1
                }
                if wait.packets.count > before { times.append(arrived.at ?? phoneNow()) }
            case .bigData(let chunk):
                let before = wait.packets.count
                wait.accept(chunk: chunk, at: clock.elapsed, retry: true)
                if wait.packets.count > before { times.append(arrived.at ?? phoneNow()) }
            }
        }
        throw SyncFailure.cancelled
    }

    // MARK: - Helpers

    private var isCancelled: Bool { cancelFlag.isSet || Task.isCancelled }

    private func checkCancelled() throws {
        if isCancelled { throw SyncFailure.cancelled }
    }

    private func finish(_ command: RingCommand, _ status: SyncStepStatus, packets: Int, rows: [String: Int],
                        extra: Bool, state: RunState) {
        state.steps.append(SyncStepReport(command: command, status: status, packets: packets, rows: rows,
                                          extra: extra))
    }

    private func report(_ stage: SyncProgress.Stage, _ state: RunState, todayStored: Bool = false) {
        let stepsRead = todayStored
            && state.steps.contains { $0.command == .activity(daysAgo: 0) && $0.status == .complete }
        onProgress?(SyncProgress(stage: stage, completedRequests: state.steps.count,
                                 plannedRequests: max(state.planned, state.steps.count), todayStored: todayStored,
                                 todaysStepsRead: stepsRead))
    }

    private func result(_ state: RunState, options: SyncOptions, startedAt: WallMinute, started: Duration,
                        failure: SyncFailure?) -> SyncResult {
        let outcome: SyncResult.Outcome
        switch failure {
        case .none: outcome = .complete
        case .some(.incomplete(_)), .some(.ringDateChanged): outcome = .partial
        case .some(.cancelled): outcome = .cancelled
        case .some: outcome = .failed
        }
        return SyncResult(outcome: outcome, failure: failure, startedAt: startedAt, mode: state.mode,
                          rows: state.session?.rows ?? [:], battery: state.battery,
                          duration: clock.elapsed - started, steps: state.steps, settings: state.settings,
                          settingsDrift: state.settingsDrift, clockSetTo: state.clockSetTo, clockWrite: state.clockWrite,
                          systemHold: state.systemHold, unsolicitedPackets: state.unsolicitedPackets,
                          badPackets: state.badPackets)
    }
}

/// What one sync has gathered so far. Thread-safety comes exclusively from `SyncEngine` actor
/// isolation (`syncSessionAsync` inherits `#isolation`), not from `NSLock` or internal locking;
/// `@unchecked Sendable` only lets the actor pass `state` into its own `#isolation`-bound closure.
final class RunState: @unchecked Sendable {
    let mode: GuardMode
    var session: RingSyncSession?
    var steps: [SyncStepReport] = []
    var planned = 0
    /// Packets that came as replies, for the sync log.
    var packetsReceived = 0
    var battery: BatteryStatus?
    var settings: [RingSetting] = []
    var settingsDrift: [RingSetting] = []
    var clockSetTo: WallSecond?
    /// The phone's clock read for the clock set, before it is written.
    var clockPending: PhoneTime?
    /// The clock set once written (`SyncResult.clockWrite`).
    var clockWrite: ClockWrite?
    var historyPulled = false
    var batteryRequested = false
    var closingBatteryReceived = false
    var disconnected = false
    /// When the ring began to be let go, for the logged duration: a sync that set the clock lets go before it is logged.
    var requestsOverAt: Duration?
    var dates = PullDates()
    var announcedToday = false
    /// The first day sought by this pull, corrected by the first usable dated reply.
    var ringToday: RingDay?
    /// The ring's date moved on during the pull, or a reply was held raw across it.
    var ringDateChanged = false
    /// The phone's clock before the first history request: no midnight may have passed since when the clock
    /// set goes out.
    var pullStart: PhoneTime?
    var stepsOnly = false
    /// The date in each whole activity reply for a day before today, by its days ago (`wholeStepDays`).
    var stepDays: [Int: RingDay] = [:]
    /// Steps of today or yesterday that the ring has did not arrive, also when asked again: the clock waits.
    var stepsMissing = false
    var activityUnfinished: Bool {
        steps.contains { if case .activity = $0.command { return $0.status != .complete } else { return false } }
    }
    /// Set when the ring's zone was unknown and its activity showed one date, not the phone's, to the end.
    var settledDate: SettledDate?
    var systemHold = false
    var unsolicitedPackets = 0
    var badPackets = 0
    /// Requests in a row that got no packet at all. A silent extra is left out (`SyncPlan.extraCommands`).
    var silentInARow = 0

    init(mode: GuardMode) {
        self.mode = mode
    }
}

/// The wait for one reply: the tracker, what arrived, and when the wait ends. Pure, so the timeout and
/// stall rules are tested without a ring.
struct ReplyWait {
    let command: RingCommand
    let sentAt: Duration
    let timeouts: SyncTimeouts
    private(set) var tracker: ReplyTracker
    private var reassembler = BigDataReassembler()
    /// Accepted UART packets, or every V2 chunk, in arrival order.
    private(set) var packets: [[UInt8]] = []
    private(set) var lastPacketAt: Duration?
    var status: SyncStepStatus?

    init(command: RingCommand, sentAt: Duration, timeouts: SyncTimeouts) {
        self.command = command
        self.sentAt = sentAt
        self.timeouts = timeouts
        self.tracker = ReplyTracker(command: command)
    }

    var isBigData: Bool {
        if case .v2 = command { return true }
        return false
    }

    /// PROTOCOL.md promises no reply to these (§4, §5, §8).
    var replyOptional: Bool {
        if case .singleReply(_, let optional) = command.completionRule { return optional }
        return false
    }

    /// When the wait ends if nothing more arrives: the first-reply limit before any packet, the stall
    /// limit after one (shortened to the end-marker grace once stress or HRV covers the whole day, and
    /// to the frame gap once a one-frame-per-day V2 reply has a whole frame in), and never later than
    /// the request's overall limit.
    var deadline: Duration {
        if replyOptional { return sentAt + timeouts.optionalReply }
        let overall = sentAt + (isBigData ? timeouts.bigDataRequest : timeouts.request)
        guard let last = lastPacketAt else { return min(overall, sentAt + timeouts.firstReply) }
        let gap: Duration
        if tracker.coversWholeDay {
            gap = timeouts.endMarkerGrace
        } else if tracker.endsOnQuiet {
            gap = timeouts.bigDataFrameGap
        } else {
            gap = timeouts.stall
        }
        return min(overall, last + gap)
    }

    /// How the wait ends at `now`, or nil while it goes on. A one-frame-per-day V2 reply (temperature)
    /// that has a whole frame in ends complete: the frames received are kept and decoded, and a later
    /// frame that never came does not fail the sync. If one of its frames was corrupt, it ends as a
    /// corrupt frame instead (`retry` as in `accept(chunk:at:retry:)`), so the request is sent again.
    func statusIfExpired(at now: Duration, retry: Bool = false) -> SyncStepStatus? {
        guard now >= deadline else { return nil }
        if replyOptional && packets.isEmpty { return .noReplyNeeded }
        if tracker.endsOnQuiet && tracker.corruptFrame != nil { return retry ? .corruptFrame : .corruptFrameRetried }
        if tracker.coversWholeDay || tracker.endsOnQuiet { return .complete }
        return packets.isEmpty ? .timedOut : .stalled
    }

    /// Considers one UART packet. Returns whether it belonged to this reply (an error reply does: it is
    /// kept with the others, so it is stored raw too).
    @discardableResult
    mutating func accept(_ packet: RingPacket, bytes: [UInt8], at now: Duration) -> Bool {
        guard !isBigData else { return false }
        switch tracker.accept(packet) {
        case .part:
            packets.append(bytes)
            lastPacketAt = now
            return true
        case .complete:
            packets.append(bytes)
            lastPacketAt = now
            status = .complete
            return true
        case .failed(let failure):
            // Kept raw with the request's reply; the decoders skip a packet that is not the request's id.
            packets.append(bytes)
            lastPacketAt = now
            switch failure {
            case .errorReply(let id): status = .errorReply(id)
            case .corruptFrame: status = .corruptFrame
            }
            return true
        case .unrelated, .reading:
            return false
        }
    }

    /// Considers one V2 notification chunk. Every chunk that arrives while a V2 request waits is kept
    /// (ingest reassembles them, as on the Mac), so all the frames of a one-frame-per-day reply go into
    /// one batch, one raw row per notification; the tracker says when the reply is complete.
    mutating func accept(chunk: [UInt8], at now: Duration, retry: Bool) {
        guard isBigData else { return }
        packets.append(chunk)
        lastPacketAt = now
        for event in reassembler.append(chunk) {
            switch tracker.accept(event) {
            case .complete:
                status = .complete
            case .failed:
                status = retry ? .corruptFrame : .corruptFrameRetried
            default:
                break
            }
            if status != nil { return }
        }
    }
}

/// A flag one thread sets and another reads.
final class CancelFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false

    var isSet: Bool {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    func set() {
        lock.lock()
        defer { lock.unlock() }
        value = true
    }

    func clear() {
        lock.lock()
        defer { lock.unlock() }
        value = false
    }
}

/// One reading of the phone's clock: its local wall time, and its UTC offset at that same moment when
/// known (nil in tests that give only a wall clock).
public struct PhoneTime: Sendable, Equatable {
    public var wall: WallSecond
    public var offsetSeconds: Int?

    public init(wall: WallSecond, offsetSeconds: Int?) {
        self.wall = wall
        self.offsetSeconds = offsetSeconds
    }
}

/// The zone the ring's clock keeps (issue 191). The phone sets the ring's clock to its own local time, and
/// the ring keeps that zone until the next clock set: after a flight, or a change to or from summer time,
/// the two differ until then. `ringOffsetSeconds` is the phone's UTC offset when it last wrote the ring's
/// clock (the app keeps it with each clock set; nil when it is not known, for example after a reinstall, a switch
/// to another ring or a clock set with no clear answer, until the next clock set); `phoneNow` reads the phone's wall
/// clock and UTC offset together.
public struct RingClockZone: Sendable {
    /// The UTC offsets there are: UTC-12 to UTC+14.
    public static let offsets = -12 * 3600 ... 14 * 3600
    /// How far the ring's clock may have drifted from the phone that set it.
    static let driftSeconds: Int64 = 120

    public let ringOffsetSeconds: Int?
    public let phoneNow: @Sendable () -> PhoneTime

    public init(ringOffsetSeconds: Int?, phoneNow: @escaping @Sendable () -> PhoneTime) {
        self.ringOffsetSeconds = ringOffsetSeconds.flatMap { Self.valid($0) ? $0 : nil }
        self.phoneNow = phoneNow
    }

    /// How far the ring's clock is ahead of the phone's, in seconds: the ring's offset less the phone's.
    /// 0 when either offset is unknown or not a real one (`offsets`), or when the difference
    /// is not a whole number of quarter hours.
    public static func differenceSeconds(ring: Int?, phone: Int?) -> Int {
        guard let ring, let phone, offsets.contains(ring), offsets.contains(phone), (ring - phone) % 900 == 0 else { return 0 }
        return ring - phone
    }
}
