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
    /// The offset the ring's clock is taken to keep for this run: the remembered one, or with none, the
    /// phone's at the start of the run (the ring's clock is taken as the phone's then, so a zone change
    /// during the run is still followed).
    private var runRingOffset: Int?
    /// The offset the ring's clock is taken to keep between runs of this engine: `ringClock`'s at first,
    /// then the one each run assumed and each clock write left (`ClockWrite.kept`), so a second run of the
    /// same engine dates by what the first one did.
    private var rememberedOffset: Int?
    /// Whether `rememberedOffset` is known to be the ring's zone (`RingClockZone.confirmed`), or only taken to be.
    private var rememberedConfirmed: Bool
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
    ///     (`RingClockZone.differenceSeconds`). With no zone known for sure the phone's is assumed, and
    ///     those readings are decoded only once an activity reply shows the ring's date is the assumed one
    ///     (`RingDateCheck`). Nil: `wallNow` is the ring's clock.
    ///   - clock: the monotonic clock for timeouts; `FakeRing` passes its virtual clock.
    ///   - onProgress: called on this actor at each stage; hop to the main actor to show it.
    ///   - settingsWrites: false turns settings writes off even in owner mode (see `settingsWrites`).
    public init(link: any RingLink, history: RingHistory, buildMode: GuardMode = .readOnly,
                settingsWrites: Bool = true,
                markerMode: @escaping @Sendable () -> GuardMode, wallNow: @escaping @Sendable () -> WallSecond,
                ringClock: RingClockZone? = nil,
                clock: any SyncClock = SystemSyncClock(), timeouts: SyncTimeouts = .standard,
                onProgress: (@Sendable (SyncProgress) -> Void)? = nil,
                onClockWrite: (@Sendable (ClockWrite) -> Void)? = nil) {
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
        self.runRingOffset = ringClock?.ringOffsetSeconds
        self.rememberedOffset = ringClock?.ringOffsetSeconds
        self.rememberedConfirmed = ringClock.map { $0.confirmed && $0.ringOffsetSeconds != nil } ?? true
    }

    /// One reading of the phone's clock: its wall time and, when the app gives it, its UTC offset at that
    /// same moment, so the two never straddle a zone change.
    nonisolated func phoneNow() -> PhoneTime {
        ringClock?.phoneNow() ?? PhoneTime(wall: wallNow(), offsetSeconds: nil)
    }

    /// How far the ring's clock is ahead of the phone's at `now`, in seconds (0 when unknown).
    func ringDifference(_ now: PhoneTime) -> Int { difference(now, ringOffset: runRingOffset) }

    private nonisolated func difference(_ now: PhoneTime, ringOffset: Int?) -> Int {
        guard ringClock != nil else { return 0 }
        return RingClockZone.differenceSeconds(ring: ringOffset, phone: now.offsetSeconds)
    }

    /// The ring's wall clock at `now`: the phone's, moved by `ringDifference`. Counted in seconds, so a
    /// sync at 23:59:58 keeps its day.
    func ringWall(_ now: PhoneTime) -> WallSecond { ringWall(now, ringOffset: runRingOffset) }

    /// The same for a given ring offset, off this actor (the link checks the ring's date as it writes).
    private nonisolated func ringWall(_ now: PhoneTime, ringOffset: Int?) -> WallSecond {
        WallSecond(secondsSince1970: now.wall.secondsSince1970 + Int64(difference(now, ringOffset: ringOffset))) ?? now.wall
    }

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
        // One reading of the phone's clock for the start: its wall time, and its offset for the zone the
        // ring is taken to keep when none is remembered.
        let start = phoneNow()
        let startedAtWall = start.wall
        let started = clock.elapsed
        let state = RunState(mode: effectiveMode)
        guard !running else {
            return result(state, options: options, startedAt: startedAtWall.minute, started: started,
                          failure: .alreadyRunning)
        }
        running = true
        defer {
            running = false
            cancelFlag.clear()
        }
        // With no zone remembered, the ring's clock is taken as the phone's at the start (issue 191). A zone
        // not known for sure is checked against the ring's own date first (`checkRingDate`).
        if ringClock != nil {
            state.zoneAssumed = rememberedOffset == nil
            runRingOffset = rememberedOffset ?? start.offsetSeconds
            state.zoneConfirmed = rememberedConfirmed && !state.zoneAssumed
            state.dateCheck = state.zoneConfirmed ? .trusted : .unchecked
        }

        // The count of requests does not depend on the day.
        state.planned = SyncPlan.commands(options: options, today: startedAtWall.minute.ringDay).count
            + (options.setClock ? 1 : 0)

        var failure: SyncFailure?
        do {
            try await history.syncSessionAsync(at: startedAtWall.minute) { (session: RingSyncSession) async throws -> Void in
                state.session = session
                try await self.connectAndDiscover(state)
                // The ring's today, read once connected (a slow connect can cross its midnight): the
                // heart-rate days asked for are the ring's (it keeps its own last seven).
                let today = self.ringWall(self.phoneNow()).minute.ringDay
                state.ringToday = today
                try await self.requests(options, today: today, state: state, session: session)
                // Extras are not counted: they ride along with a sync that runs for something else.
                let failed = state.steps.filter { !$0.status.isSuccess && !$0.extra }.count
                if failed > 0 { throw SyncFailure.incomplete(failedRequests: failed) }
                // The ring's date moved on during the pull: some replies may be dated a day off, so the
                // sync is not whole (the next full pull reads the days again).
                if state.ringDateChanged { throw SyncFailure.ringDateChanged }
                // Readings were held raw because the ring's date could not be shown to be the assumed one.
                if state.ringDateUnknown { throw SyncFailure.ringDateUnknown }
            }
        } catch let error as SyncFailure {
            failure = error
        } catch is CancellationError {
            failure = .cancelled
        } catch {
            failure = .storage("\(error)")
        }
        // A clock set the ring was silent on is the usual success; it is settled only now, after the last
        // request, so an error reply that came late (during the battery read) still counts as a rejection.
        settleClockWrite(.sent, state: state, onlyIfQuiet: true)
        // An assumed zone is kept for the next sync only when the ring's date agreed with it, and no clock
        // write settled the zone.
        if state.zoneAssumed, state.dateCheck == .matched, state.clockWrite == nil {
            state.assumedRingOffset = runRingOffset
            rememberedOffset = runRingOffset
            rememberedConfirmed = false
        }

        report(.disconnecting, state)
        // The link lets the ring go even when the task running this sync was cancelled.
        await link.disconnect()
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
        for (index, command) in SyncPlan.historyCommands(scope: options.scope, today: today,
                                                         rereadNight: options.rereadNight).enumerated() {
            // A full pull: today's block is stored (each reply is committed as it ends), so the screens
            // may read it before the older days come in.
            if let todayBlock, index == todayBlock { report(.request(command), state, todayStored: true) }
            let extra = extras.contains(command)
            if extra && extraUnanswered {
                state.planned -= 1
                continue
            }
            var step = try await exchange(command, state: state, session: session, extra: extra)
            if step.status == .corruptFrameRetried {
                step = try await exchange(command, state: state, session: session, retry: true, extra: extra)
            }
            // Every reply that was asked for, an extra's too, must be in whole before the clock is set.
            if step.status != .complete { historyComplete = false }
            if extra && step.unanswered { extraUnanswered = true }
        }
        // The ring's date moved on during the pull (its midnight passed): the days asked for were the old
        // date's, so the newest day may be unread or two replies dated the same day. The pull does not
        // count as whole: the sync ends partial (`SyncFailure.ringDateChanged`), the clock is not set, and
        // the next full pull reads the days again.
        if ringWall(phoneNow()).minute.ringDay != today { state.ringDateChanged = true }
        if state.ringDateChanged { historyComplete = false }
        // Only the full pull (all seven days and the night) counts as the history pull the clock set waits
        // for: a today-only one leaves older days as last read, perhaps by a sync that crossed the ring's
        // midnight, so the clock is set only once every day the ring keeps was read again on its old clock.
        state.historyPulled = historyComplete && options.scope == .full

        // 7. The clock, only after the history pull. The guard refuses it below owner mode, and before
        //    the history flag is set; either way nothing is written.
        if options.setClock {
            let now = phoneNow()
            // Checked again with the time that will be written: a midnight just passed is no whole pull.
            if ringWall(now).minute.ringDay != today {
                state.ringDateChanged = true
                state.historyPulled = false
            }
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
                case .complete: settleClockWrite(.acknowledged, state: state)
                // Silence is the usual success, settled after the last request (`run`): a late error reply
                // still rejects it.
                case .noReplyNeeded: state.clockQuiet = true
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

    /// Settles the written clock set's outcome and passes it on (the app keeps it at once, so it holds even
    /// if the app is stopped before the sync ends), and keeps its offset for a later run of this engine.
    /// `onlyIfQuiet`: only a set the ring was silent on (settled at the end of the run).
    private func settleClockWrite(_ outcome: ClockWrite.Outcome, state: RunState, onlyIfQuiet: Bool = false) {
        guard var write = state.clockWrite, write.outcome == .sending, !onlyIfQuiet || state.clockQuiet else { return }
        write.outcome = outcome
        state.clockWrite = write
        if outcome == .rejected { state.clockSetTo = nil }
        if ringClock != nil {
            rememberedOffset = write.kept.offsetSeconds
            rememberedConfirmed = write.kept.confirmed
        }
        onClockWrite?(write)
    }

    /// An error reply to the clock set that comes after its wait ended (the ring was taken as silent):
    /// the ring kept its old clock. The set's step becomes the error reply it is, as if it had come in
    /// time, so the sync ends partial and the next one is a full pull that sets the clock again.
    private func lateClockRejection(_ packet: RingPacket, state: RunState) -> Bool {
        guard packet.isErrorReply, packet.commandID == RingCommandID.setTime, state.clockQuiet,
              state.clockWrite?.outcome == .sending else { return false }
        settleClockWrite(.rejected, state: state)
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
                          retry: Bool = false, extra: Bool = false) async throws -> Step {
        try checkCancelled()
        // The clock set is checked against the phone's clock it writes; a heart-rate day against the ring's.
        let now = phoneNow()
        let hostNow: WallSecond
        if case .setTime = command { hostNow = now.wall } else { hostNow = ringWall(now) }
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
        // The phone's clock before the request can have gone out: the time its label is dated by. The link may
        // wait for the ring to be ready, and may return only after the ring confirmed the write, so a time
        // read afterwards could be past a midnight the ring answered before.
        let before = phoneNow()
        do {
            // The clock set only: the link asks again right before the bytes go out, after any wait, whether
            // the ring's date is still the one the pull read. If its midnight passed, nothing is written.
            let ringOffset = runRingOffset
            let pulledDay = state.ringToday
            let sent: Bool
            if case .setTime = command {
                sent = try await link.write(request, onlyIf: {
                    self.ringWall(self.phoneNow(), ringOffset: ringOffset).minute.ringDay == pulledDay
                })
            } else {
                sent = try await link.write(request, onlyIf: { true })
            }
            guard sent else {
                state.ringDateChanged = true
                state.historyPulled = false
                let status = SyncStepStatus.notAllowed(
                    GuardRefusal(.needsHistoryFirst, "the ring's date changed before the clock set went out"))
                finish(command, status, packets: 0, rows: [:], extra: extra, state: state)
                return Step(status: status, packets: [], written: false)
            }
            // Once the clock set is written the ring may have taken it, even if no reply confirms it.
            if case .setTime = command, let pending = state.clockPending {
                let write = ClockWrite(wall: pending.wall, offsetSeconds: pending.offsetSeconds,
                                       previousOffsetSeconds: ringClock == nil || !state.offsetIsKept ? nil : runRingOffset,
                                       previousConfirmed: ringClock != nil && state.zoneConfirmed, outcome: .sending)
                state.clockWrite = write
                onClockWrite?(write)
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
        // When the reply began to arrive, by the phone's clock: its receipt time (raw_packets.synced_at),
        // taken as the packet comes, in the main wait or the settle wait, so no wait can move it past a
        // midnight. And when its last packet came.
        var arrival: PhoneTime?
        var lastArrival: PhoneTime?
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
            let event: RingLinkEvent?
            do {
                event = try await link.nextEvent(timeout: wait.deadline - now)
            } catch {
                ending = (isCancelled || error is CancellationError) ? SyncFailure.cancelled : SyncFailure.disconnected("\(error)")
                break
            }
            guard let event else { continue }
            switch event {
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
                if wait.packets.count > before { Self.arrived(phoneNow(), first: &arrival, last: &lastArrival) }
            case .bigData(let chunk):
                let before = wait.packets.count
                wait.accept(chunk: chunk, at: clock.elapsed, retry: retry)
                if wait.packets.count > before { Self.arrived(phoneNow(), first: &arrival, last: &lastArrival) }
            }
            if ending != nil { break }
        }

        let status: SyncStepStatus = ending == nil ? (wait.status ?? .interrupted) : .interrupted
        if ending == nil, status == .timedOut || status == .stalled || endedOnQuiet {
            // Late packets of this request drain into its own reply, so they are stored with it and the
            // next request cannot take them as its own. The step keeps its status (timeout, stall, or
            // what the quiet gap of a temperature reply made it: complete, or a corrupt frame).
            do {
                try await settle(&wait, state: state, arrival: &arrival, lastArrival: &lastArrival)
            } catch let failure as SyncFailure {
                ending = failure
            } catch {
                ending = .disconnected("\(error)")
            }
        }

        // Raw first: whatever arrived is stored before the next request (or before the sync ends).
        checkRingDate(command, packets: wait.packets, before: before, lastArrival: lastArrival, state: state)
        let rows = try store(command, packets: wait.packets, before: before, arrival: arrival,
                             lastArrival: lastArrival, state: state, session: session)
        finish(command, status, packets: wait.packets.count, rows: rows, extra: extra, state: state)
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

    /// The first and last arrival of a reply's packets.
    private static func arrived(_ now: PhoneTime, first: inout PhoneTime?, last: inout PhoneTime?) {
        if first == nil { first = now }
        last = now
    }

    /// With a zone not known for sure, the ring's own date from an activity reply: its slots carry their
    /// dates, so a reply for `n` days ago whose slots are all on one day says the ring's today. A reply with
    /// no slots, or slots of several dates, says nothing. Once the ring's date was another than the assumed
    /// one, that holds for the rest of the run. Two replies that give different dates mean its midnight passed.
    private func checkRingDate(_ command: RingCommand, packets: [[UInt8]], before: PhoneTime,
                               lastArrival: PhoneTime?, state: RunState) {
        guard state.dateCheck != .trusted, case .activity(let daysAgo) = command,
              let today = Self.ringToday(packets, daysAgo: daysAgo) else { return }
        if let seen = state.seenRingToday, seen != today { state.ringDateChanged = true }
        state.seenRingToday = today
        let asked = ringWall(before).minute.ringDay
        guard asked == ringWall(lastArrival ?? before).minute.ringDay else { return }
        if asked != today {
            state.dateCheck = .different
        } else if state.dateCheck == .unchecked {
            state.dateCheck = .matched
        }
    }

    /// The ring's today by an activity reply for `daysAgo`: the one date all its slots carry, moved on.
    static func ringToday(_ packets: [[UInt8]], daysAgo: Int) -> RingDay? {
        var days = Set<RingDay>()
        for bytes in packets {
            guard let packet = try? RingPacket(validating: bytes), packet.commandID == RingCommandID.activity,
                  let day = RingDay(bcdYear: packet.byte(1), month: packet.byte(2), day: packet.byte(3)) else { continue }
            days.insert(day)
        }
        guard days.count == 1 else { return nil }
        return days.first?.adding(days: daysAgo)
    }

    /// Whether the ring dates this reply only as "days ago" from its own date.
    private static func isRelative(_ command: RingCommand) -> Bool {
        switch command {
        case .hrv, .stress, .v2: return true
        default: return false
        }
    }

    /// Stores one reply raw, then decoded, through the sync session. Non-history replies store nothing.
    /// A reply dated only as "days ago" (HRV, stress, V2) is held raw (`RingSyncSession.record(hold:)`), not
    /// decoded, when the date it counts from is not certain: the ring's midnight passed somewhere between
    /// the moment before its request went out and its last packet, or the ring's zone is only assumed and no
    /// activity reply has shown its date yet (or one showed another). The run then ends partial, so the
    /// next full pull reads it again.
    private func store(_ command: RingCommand, packets: [[UInt8]], before: PhoneTime, arrival: PhoneTime?,
                       lastArrival: PhoneTime?, state: RunState, session: RingSyncSession) throws -> [String: Int] {
        guard !packets.isEmpty else { return [:] }
        // One reading of the phone's clock, so the receipt time and the ring's difference agree.
        let received = arrival ?? phoneNow()
        let requested = ringWall(before).minute
        let relative = Self.isRelative(command)
        let crossed = relative && requested.ringDay != ringWall(lastArrival ?? received).minute.ringDay
        let unproven = relative && (state.dateCheck == .unchecked || state.dateCheck == .different)
        if crossed { state.ringDateChanged = true }
        do {
            let rows = try session.record(command, packets: packets, requestedAt: requested,
                                          receivedAt: received.wall.minute, ringMinutes: ringDifference(received) / 60,
                                          hold: crossed || unproven)?.rows ?? [:]
            if unproven, !state.ringDateUnknown,
               try holdsReadings(command, packets: packets, requestedAt: requested, receivedAt: received.wall.minute) {
                state.ringDateUnknown = true
            }
            return rows
        } catch {
            throw SyncFailure.storage("\(error)")
        }
    }

    /// Whether a reply held raw has any reading in it (a new ring's empty replies must not make a sync
    /// partial): decoded into a database in memory that is dropped at once.
    private func holdsReadings(_ command: RingCommand, packets: [[UInt8]], requestedAt: WallMinute,
                               receivedAt: WallMinute) throws -> Bool {
        guard let label = RingLabel(command: command, requestedAt: requestedAt) else { return false }
        return try RingHistory.inMemory().record(label, packets: packets, at: receivedAt).rows.values.contains { $0 > 0 }
    }

    /// After a timeout or a stall, or a temperature reply that ended on its quiet gap: for
    /// `timeouts.settle`, late packets go to the reply that ended, as if it were still waiting, so they
    /// are stored with it and the next request cannot take them as its own. Its status stays what the
    /// wait made it. Throws on a disconnect or a cancel.
    private func settle(_ wait: inout ReplyWait, state: RunState, arrival: inout PhoneTime?,
                        lastArrival: inout PhoneTime?) async throws {
        let status = wait.status
        wait.status = nil
        defer { wait.status = status }
        let until = clock.elapsed + timeouts.settle
        while !isCancelled {
            let now = clock.elapsed
            guard now < until else { return }
            let event: RingLinkEvent?
            do {
                event = try await link.nextEvent(timeout: until - now)
            } catch {
                if isCancelled || error is CancellationError { throw SyncFailure.cancelled }
                throw SyncFailure.disconnected("\(error)")
            }
            guard let event else { return }
            switch event {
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
                if wait.packets.count > before { Self.arrived(phoneNow(), first: &arrival, last: &lastArrival) }
            case .bigData(let chunk):
                let before = wait.packets.count
                wait.accept(chunk: chunk, at: clock.elapsed, retry: true)
                if wait.packets.count > before { Self.arrived(phoneNow(), first: &arrival, last: &lastArrival) }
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
        case .some(.incomplete(_)), .some(.ringDateChanged), .some(.ringDateUnknown): outcome = .partial
        case .some(.cancelled): outcome = .cancelled
        case .some: outcome = .failed
        }
        return SyncResult(outcome: outcome, failure: failure, startedAt: startedAt, mode: state.mode,
                          rows: state.session?.rows ?? [:], battery: state.battery,
                          duration: clock.elapsed - started, steps: state.steps, settings: state.settings,
                          settingsDrift: state.settingsDrift, clockSetTo: state.clockSetTo, clockWrite: state.clockWrite,
                          assumedRingOffset: state.assumedRingOffset,
                          systemHold: state.systemHold, unsolicitedPackets: state.unsolicitedPackets,
                          badPackets: state.badPackets)
    }
}

/// What one sync has gathered so far. Used only inside the engine's actor.
final class RunState {
    let mode: GuardMode
    var session: RingSyncSession?
    var steps: [SyncStepReport] = []
    var planned = 0
    var battery: BatteryStatus?
    var settings: [RingSetting] = []
    var settingsDrift: [RingSetting] = []
    var clockSetTo: WallSecond?
    /// The phone's clock read for the clock set, before it is written.
    var clockPending: PhoneTime?
    /// The clock set once written (`SyncResult.clockWrite`).
    var clockWrite: ClockWrite?
    var historyPulled = false
    /// The ring's date when the history pull began (read once connected).
    var ringToday: RingDay?
    /// The ring's date moved on during the pull, or a reply was held raw across it.
    var ringDateChanged = false
    /// How far the ring's date is known (`RingDateCheck`).
    var dateCheck = RingDateCheck.trusted
    /// The ring's today by the last activity reply that said it (only with a zone not known for sure).
    var seenRingToday: RingDay?
    /// Readings were held raw because the ring's date is not known.
    var ringDateUnknown = false
    /// No zone was remembered: the phone's at the start stands in.
    var zoneAssumed = false
    /// The remembered zone is known to be the ring's.
    var zoneConfirmed = false
    var assumedRingOffset: Int?
    /// The clock set was written and the ring was silent on it (settled at the end of the run).
    var clockQuiet = false
    var systemHold = false
    var unsolicitedPackets = 0
    var badPackets = 0
    /// Requests in a row that got no packet at all. A silent extra is left out (`SyncPlan.extraCommands`).
    var silentInARow = 0

    init(mode: GuardMode) {
        self.mode = mode
    }

    /// Whether this run's ring offset is worth keeping if a clock set is rejected: not when the ring's date
    /// was another, nor when it was only assumed and never checked.
    var offsetIsKept: Bool {
        switch dateCheck {
        case .trusted, .matched: return true
        case .unchecked: return !zoneAssumed
        case .different: return false
        }
    }
}

/// How far a run knows the ring's date (issue 191).
enum RingDateCheck {
    /// The ring's zone is known: from a clock set it took, or the caller's clock is the ring's.
    case trusted
    /// The zone is assumed and no activity reply has shown the ring's date yet.
    case unchecked
    /// The zone is assumed, and the ring's date is the one it gives.
    case matched
    /// The ring's date is another than the assumed zone gives.
    case different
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
/// clock (the app keeps it per ring with each clock set; nil when none is remembered, for example after a
/// reinstall or a switch to another ring, until the next full sync sets the clock); `confirmed` says the
/// ring is known to keep it (it took that clock set), not only taken to; `phoneNow` reads the phone's wall
/// clock and UTC offset together.
public struct RingClockZone: Sendable {
    /// The furthest a UTC offset can be from UTC, as `ClockSet` takes it.
    public static let maxOffsetSeconds = 18 * 3600
    /// The furthest apart two zones can be: 26 hours (UTC-12 to UTC+14).
    public static let maxDifferenceSeconds = 26 * 3600

    public let ringOffsetSeconds: Int?
    public let confirmed: Bool
    public let phoneNow: @Sendable () -> PhoneTime

    public init(ringOffsetSeconds: Int?, confirmed: Bool = true, phoneNow: @escaping @Sendable () -> PhoneTime) {
        self.ringOffsetSeconds = ringOffsetSeconds
        self.confirmed = confirmed
        self.phoneNow = phoneNow
    }

    /// How far the ring's clock is ahead of the phone's, in seconds: the ring's offset less the phone's.
    /// 0 when either offset is unknown or not a real one (over `maxOffsetSeconds`), or when the difference
    /// is not a whole number of quarter hours within `maxDifferenceSeconds`.
    public static func differenceSeconds(ring: Int?, phone: Int?) -> Int {
        let real = -maxOffsetSeconds...maxOffsetSeconds
        guard let ring, let phone, real.contains(ring), real.contains(phone) else { return 0 }
        let difference = ring - phone
        guard abs(difference) <= maxDifferenceSeconds, difference % 900 == 0 else { return 0 }
        return difference
    }
}
