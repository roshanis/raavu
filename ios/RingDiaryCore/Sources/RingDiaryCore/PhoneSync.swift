import Foundation

// The rules behind the phone's own ring sync (docs/IPHONE.md, step 2), kept apart from Bluetooth so
// they are tested on Linux: when an automatic sync may start, how much it reads, whether last night is
// in, when last night is read again, when the 08:30 reminder is due, and which summary the Today screen
// shows.

/// What the phone remembers about its syncs. Kept as JSON in the app's UserDefaults.
public struct PhoneSyncLog: Codable, Equatable, Sendable {
    /// The last sync that stored data (complete, or partial with some replies missing), other than a
    /// steps-only read or an early read on opening the app (`recording`). The automatic syncs count their
    /// 6 hours from here.
    public var lastGoodSync: Date?
    /// The last complete full pull (days 0 to 6 and last night).
    public var lastFullSync: Date?
    /// The last time a sync was tried, automatic or not, whatever came of it.
    public var lastAttempt: Date?
    /// Whether that last try failed (the ring was not found, the connection dropped, ...).
    public var lastAttemptFailed: Bool
    /// The last time a sync could not reach the chosen ring because another ring is paired to this phone.
    /// The chosen ring itself paired to this phone is normal and never recorded here. A ring the Mac
    /// holds is not seen this way: it just isn't found.
    public var heldBySystemAt: Date?
    /// The start of the last sync in which the ring's activity reply for today (steps, `43` with
    /// days_ago 0) came in whole: the moment today's steps are "as of". A sync where that request failed
    /// leaves it as it was, even when the rest of the sync stored data. Nil in a log written before this
    /// was recorded.
    public var stepsReadAt: Date?
    /// The start of the last sync in which the ring's activity reply for the day before (`43` with
    /// days_ago 1) came in whole: in the morning's full pull, or in a sync after midnight that also asked
    /// for yesterday's steps. Until it is on the current day, yesterday's late evening may still be
    /// missing (`AutoSyncPolicy.readsYesterdaysSteps`). Nil in a log written before this was recorded.
    public var yesterdaysStepsReadAt: Date?
    /// How many syncs since the last complete full pull tried to read last night again: they set out
    /// to and reached the ring, whatever came of it (`NightReply`). A complete full pull sets it back
    /// to 0, so it counts the tries after one morning's pull (`AutoSyncPolicy.maxNightRereads`). An
    /// early read on opening the app (`recording`, `openedEarly`) counts too, until the morning's pull.
    public var nightRereads: Int
    /// The start of the last of those tries. The next one waits `AutoSyncPolicy.nightRereadGap` from
    /// here, and one today means opening the app reads the night early no more that morning
    /// (`SmartWakeSync.triedNightToday`). Nil when there was none since the last complete full pull, and
    /// in a log written before this was recorded.
    public var nightTriedAt: Date?
    /// The end of the night the phone held for today when the last of those tries that brought nights
    /// back started. When the night the phone holds now ends at that same minute, that read changed
    /// nothing: the night is over, and it is not read again. Nil when the phone held no night then,
    /// when no try since the last complete full pull brought nights back (so every morning's night is
    /// read once more), and in a log written before this was recorded. It is kept as a moment in
    /// time, not as a time on the clock, so after a change of time zone the stored night no longer
    /// seems to end then, and is read once more.
    public var nightEndBeforeReread: Date?

    public init(lastGoodSync: Date? = nil, lastFullSync: Date? = nil, lastAttempt: Date? = nil,
                lastAttemptFailed: Bool = false, heldBySystemAt: Date? = nil, stepsReadAt: Date? = nil,
                yesterdaysStepsReadAt: Date? = nil, nightRereads: Int = 0, nightTriedAt: Date? = nil,
                nightEndBeforeReread: Date? = nil) {
        self.lastGoodSync = lastGoodSync
        self.lastFullSync = lastFullSync
        self.lastAttempt = lastAttempt
        self.lastAttemptFailed = lastAttemptFailed
        self.heldBySystemAt = heldBySystemAt
        self.stepsReadAt = stepsReadAt
        self.yesterdaysStepsReadAt = yesterdaysStepsReadAt
        self.nightRereads = nightRereads
        self.nightTriedAt = nightTriedAt
        self.nightEndBeforeReread = nightEndBeforeReread
    }

    private enum CodingKeys: String, CodingKey {
        case lastGoodSync, lastFullSync, lastAttempt, lastAttemptFailed, heldBySystemAt, stepsReadAt
        case yesterdaysStepsReadAt, nightRereads, nightTriedAt, nightEndBeforeReread
    }

    /// Every key may be missing, so a log kept by an earlier build (without `stepsReadAt`,
    /// `yesterdaysStepsReadAt`, `nightRereads`, `nightTriedAt` or `nightEndBeforeReread`) still reads.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        lastGoodSync = try c.decodeIfPresent(Date.self, forKey: .lastGoodSync)
        lastFullSync = try c.decodeIfPresent(Date.self, forKey: .lastFullSync)
        lastAttempt = try c.decodeIfPresent(Date.self, forKey: .lastAttempt)
        lastAttemptFailed = try c.decodeIfPresent(Bool.self, forKey: .lastAttemptFailed) ?? false
        heldBySystemAt = try c.decodeIfPresent(Date.self, forKey: .heldBySystemAt)
        stepsReadAt = try c.decodeIfPresent(Date.self, forKey: .stepsReadAt)
        yesterdaysStepsReadAt = try c.decodeIfPresent(Date.self, forKey: .yesterdaysStepsReadAt)
        let rereads = try c.decodeIfPresent(Int.self, forKey: .nightRereads) ?? 0
        nightRereads = max(0, rereads)
        nightTriedAt = try c.decodeIfPresent(Date.self, forKey: .nightTriedAt)
        nightEndBeforeReread = try c.decodeIfPresent(Date.self, forKey: .nightEndBeforeReread)
    }

    /// When today's steps were last read: `stepsReadAt`, or, in a log from before it was recorded, the
    /// last sync that stored data.
    public var stepsLastRead: Date? { stepsReadAt ?? lastGoodSync }

    /// What a sync did about last night's sleep (the ring's V2 sleep request).
    public enum NightReply: Equatable, Sendable {
        /// The sync was not meant to read the night (a today-only sync that left it alone, a steps-only
        /// sync), or it never reached the ring.
        case notAsked
        /// It was meant to and reached the ring, but no nights came of it: the sync ended before that
        /// request, the reply did not come in whole, or the reply held no nights.
        case incomplete
        /// The reply came in whole and held nights (they are stored before the next request).
        case whole

        /// From what the app knows when a sync ends. `planned`: the sync set out to read the night (the
        /// full pull, a later sync that reads it again, or an early read on opening the app, which is
        /// there for the night whatever it asked for). `reachedRing`: it got as far as its first
        /// request (`SyncResult.reachedRing`). `nightsRead`: how many nights the sleep reply held
        /// (`SyncResult.nightsRead`).
        public init(planned: Bool, reachedRing: Bool, nightsRead: Int) {
            if nightsRead > 0 {
                self = .whole
            } else if planned && reachedRing {
                self = .incomplete
            } else {
                self = .notAsked
            }
        }
    }

    /// How a sync ended, as far as these rules care.
    public enum Outcome: Equatable, Sendable {
        /// Every request got its reply.
        case complete
        /// Some replies are missing; what came is stored.
        case partial
        /// Nothing usable came (not found, held, dropped, cancelled).
        case failed
    }

    /// The log after a sync that started at `startedAt`. A sync that stored data reached the chosen ring,
    /// so an earlier hold no longer holds anything back and is cleared. `stepsRead` says that today's
    /// activity reply came in whole (it is stored before the next request), whatever became of the rest
    /// of the sync: today's steps are then as of `startedAt`. `yesterdaysStepsRead` says the same of
    /// yesterday's activity reply (days_ago 1).
    ///
    /// A steps-only sync (`stepsOnly`, opening the app between the automatic syncs) moves the steps times
    /// and counts as a try (`lastAttempt`, so opening the app tries again at most every `openRetry`), but
    /// never moves `lastGoodSync` or `lastFullSync`: it read only the steps, so the automatic syncs, the
    /// morning's full pull and the 08:30 reminder keep their own times.
    ///
    /// An early read on opening the app (`openedEarly`: the whole sync `SmartWakeSync.openSync` runs
    /// between 04:00 and the wake time) is recorded as a whole sync but for `lastGoodSync`, which it does
    /// not move: the automatic syncs keep their own times, so the morning's full pull still comes at the
    /// wake time. Its try to read the night counts (`nightRereads`, `nightTriedAt`) also when it is the
    /// full pull (after a morning with no complete one), so a full pull that did not come in whole is not
    /// run again at every open before the wake time. One that did starts the morning again, as any does.
    ///
    /// `night` says what the sync did about last night's sleep. A sync that is not the full pull and
    /// tried to read the night (`.incomplete` or `.whole`) counts as one more try (`nightRereads`) and
    /// moves `nightTriedAt`, whatever came of it, so a ring that keeps failing, or a link that keeps
    /// dropping, is not asked again and again. When nights came back (`.whole`), the log also keeps
    /// `nightEndBefore`, the end of the night the phone held for today when the sync started
    /// (`NightOnPhone.end`), so the next sync can tell whether that read changed the night
    /// (`AutoSyncPolicy.rereadsNight`). A complete full pull starts the morning again: the count goes
    /// back to 0, and the time of the last try and the kept end are forgotten.
    public func recording(_ outcome: Outcome, full: Bool, startedAt: Date, heldBySystem: Bool,
                          stepsRead: Bool = false, yesterdaysStepsRead: Bool = false,
                          stepsOnly: Bool = false, openedEarly: Bool = false, night: NightReply = .notAsked,
                          nightEndBefore: Date? = nil) -> PhoneSyncLog {
        var log = self
        log.lastAttempt = startedAt
        // An early read counts for the automatic syncs in no way: a failed one does not make the next
        // automatic sync wait `retryAfterFailure` either, so the morning's full pull stays at the wake time.
        log.lastAttemptFailed = outcome == .failed && !openedEarly
        if outcome != .failed && !stepsOnly && !openedEarly { log.lastGoodSync = startedAt }
        if stepsRead { log.stepsReadAt = startedAt }
        if yesterdaysStepsRead { log.yesterdaysStepsReadAt = startedAt }
        if !stepsOnly && (!full || openedEarly) && night != .notAsked {
            log.nightRereads += 1
            log.nightTriedAt = startedAt
            if night == .whole { log.nightEndBeforeReread = nightEndBefore }
        }
        if outcome == .complete && full && !stepsOnly {
            log.lastFullSync = startedAt
            log.nightRereads = 0
            log.nightTriedAt = nil
            log.nightEndBeforeReread = nil
        }
        if heldBySystem {
            log.heldBySystemAt = startedAt
        } else if outcome != .failed {
            log.heldBySystemAt = nil
        }
        return log
    }

    /// What `heldBySystemAt` means in this version: another ring is paired to this phone. Earlier builds
    /// also recorded the chosen ring paired to this phone as a hold, which is now the normal way to sync;
    /// the app drops such a hold once (`forgettingHold`) when it first runs this version, so it doesn't
    /// keep automatic syncs back for 6 hours.
    public static let holdMeaningVersion = 2

    /// The log without its recorded hold.
    public func forgettingHold() -> PhoneSyncLog {
        var log = self
        log.heldBySystemAt = nil
        return log
    }
}

/// How much one sync reads (the plan's "How much per sync").
public enum PullScope: String, Codable, Equatable, Sendable {
    /// The morning pull: the last 7 days and last night.
    case full
    /// Any other sync of the day: today only.
    case todayOnly
    /// A today-only sync while yesterday's steps were not yet read on the current day (Sync now at 06:00,
    /// or a sync after midnight; `AutoSyncPolicy.readsYesterdaysSteps`): today, plus yesterday's steps
    /// (activity, days_ago 1), so the evening after yesterday's last sync is not missing until the
    /// morning's full pull.
    case todayAndYesterday
}

/// What the phone holds of last night (the night that ended today), as far as the sync rules can tell.
/// When more than one stretch of sleep ended today, the app looks at the one its screens show, the
/// longest.
public enum NightOnPhone: Equatable, Sendable {
    /// The app has not looked yet, could not look (its data could not be read), or could not tell which
    /// day it is: the rules leave the night alone.
    case unknown
    /// No night that ended today is stored.
    case missing
    /// The night stored for today ended at this time, by the ring's record.
    case ended(Date)

    /// The end of the stored night, when there is one.
    public var end: Date? {
        if case .ended(let end) = self { return end }
        return nil
    }
}

/// What opening the app does (`AutoSyncPolicy.openSync`, and on top of it `SmartWakeSync.openSync`, which
/// the app asks).
public enum OpenSync: Equatable, Sendable {
    /// Nothing: the automatic sync is planned as usual.
    case noSync
    /// A whole sync, by `AutoSyncPolicy.scope`: an automatic sync is due, last night is missing, or last
    /// night is due to be read again (`AutoSyncPolicy.opensForNight`); with `SmartWakeSync.openSync` also
    /// the early read and the daytime whole sync.
    case sync
    /// Only today's steps are more than `openFreshness` old: a sync that reads the steps and nothing
    /// else (activity `43`, days_ago 0, and 1 when `readsYesterdaysSteps`).
    case stepsOnly
}

/// When the phone syncs the ring by itself.
///
/// - An automatic sync starts at most once every 6 hours (`minimumGap`), except one evening read from
///   22:30 when the 6 hours would carry the next one past 23:30 (`eveningMinute`): the ring hands
///   over stress for the current day only, so the evening's stress would otherwise be lost.
/// - Mornings come first: no automatic sync starts between midnight and the wake time (07:30, or the
///   wake time the person chose in Settings); one
///   that would fall in those hours waits for the wake time, so last night is read once it is over.
/// - A failed try waits `retryAfterFailure` before the next automatic try, and another ring paired to
///   this phone waits `retryAfterHold` (the person chooses the right ring first), so the phone never
///   retries in a tight loop.
/// - These rules hold also when the ring is paired to this phone: iOS then keeps its own link, so the
///   pending connect completes the moment it is armed, and it is armed only while a sync is due.
/// - "Sync now" ignores these rules; it is the person asking.
/// - Opening the app reads today's steps, and nothing else, when they are more than `openFreshness`
///   (30 minutes) old, at any time of day, the night hold included (`openSync`): the person is looking.
///   That steps-only read does not count as an automatic sync's "last good sync", so the automatic syncs
///   above keep their 6 hours, their night hold and the morning's full pull, for the ring's battery.
///   The app asks `SmartWakeSync.openSync`, which runs a whole sync instead at two times: once a morning
///   from 04:00 to the wake time while last night is missing (an early read, which does not count for
///   the automatic syncs either), and by day when the last whole sync is 3 hours old or more.
/// - The morning's full pull may come before the night is over (the person sleeps past the wake time, or
///   has only just got up). So a later whole sync reads the night once more, and again while each read
///   still changes it (`rereadsNight`); opening the app runs a whole sync for it (`opensForNight`). Tries
///   are at least `nightRereadGap` apart, at most `maxNightRereads` after a morning's pull, and none
///   from `nightRereadEndMinute` (22:00) on. The rule has no say in `nextAutoSync`, so by itself it never
///   makes an automatic sync due sooner, and the two night requests are extras of the sync they ride
///   along with (the engine's `SyncPlan.extraCommands`): one that gets no answer does not make that sync
///   partial and does not end it. What they cost is time (one wait of about 6 seconds when the ring is
///   silent on the sleep request; the SpO2 request is then not sent). A sync fails because of them only
///   when the link drops while they are answered, when their reply cannot be stored, or when the
///   background time iOS allows a sync runs out, which the time they took can bring about later in the
///   same sync. The try of such a sync is counted when its end is recorded (`PhoneSyncLog.recording`;
///   it is not when the app is ended before that), so the night requests are not added to any sync
///   that starts within `nightRereadGap` of a counted try.
public struct AutoSyncPolicy: Sendable {
    public var minimumGap: TimeInterval
    /// Minutes after midnight: 07:30 unless the person chose another wake time (`forWake`).
    public var wakeMinute: Int
    /// Minutes after midnight: 08:30 (an hour after the wake time), the "Tap to load last night" reminder.
    public var reminderMinute: Int
    public var retryAfterFailure: TimeInterval
    public var retryAfterHold: TimeInterval
    /// Opening the app tries again at most this often (for last night, or for today's steps).
    public var openRetry: TimeInterval
    /// Opening the app syncs when today's steps were last read longer ago than this.
    public var openFreshness: TimeInterval
    /// The shortest time between two tries to read last night after the morning's full pull, and between
    /// two such tries before the wake time (`SmartWakeSync.shouldReadNight`). The full pull at the wake time
    /// itself may follow an early read sooner. It gives the ring time to add to a night that was still
    /// going, so a read that leaves the night as it was shows the night is over; and a try that failed is
    /// not repeated at once.
    public var nightRereadGap: TimeInterval
    /// The most syncs that try to read last night again after a morning's full pull.
    public var maxNightRereads: Int
    /// Minutes after midnight: from this time on (22:00) last night is not read again. A whole sync
    /// late in the evening would push the next morning's full pull back for an early wake time, and a
    /// sleep reply must not arrive across midnight (its days are counted back from the day it arrives).
    public var nightRereadEndMinute: Int
    /// Minutes after midnight: the evening read (#116). The ring hands over stress for the current day
    /// only, so whatever it records after the day's last sync is lost at midnight. When the 6-hour gap
    /// would carry the next automatic sync past `eveningEndMinute` (23:30, into the night hold), one automatic
    /// sync may start from 22:30 instead, at most once an evening. It never ends less than `minimumGap`
    /// before the next wake time (`eveningEnd`), so the morning's full pull is never pushed back.
    public var eveningMinute: Int
    public var eveningEndMinute: Int
    /// The evening read comes only when the last good sync is at least this much older than its start.
    public var eveningAfter: TimeInterval = 2 * 3600
    public var calendar: Calendar

    public init(minimumGap: TimeInterval = 6 * 3600, wakeMinute: Int = 7 * 60 + 30,
                reminderMinute: Int = 8 * 60 + 30, retryAfterFailure: TimeInterval = 30 * 60,
                retryAfterHold: TimeInterval = 6 * 3600, openRetry: TimeInterval = 5 * 60,
                openFreshness: TimeInterval = 30 * 60, nightRereadGap: TimeInterval = 45 * 60,
                maxNightRereads: Int = 3, nightRereadEndMinute: Int = 22 * 60,
                eveningMinute: Int = 22 * 60 + 30, eveningEndMinute: Int = 23 * 60 + 30,
                calendar: Calendar = .current) {
        self.minimumGap = minimumGap
        self.wakeMinute = wakeMinute
        self.reminderMinute = reminderMinute
        self.retryAfterFailure = retryAfterFailure
        self.retryAfterHold = retryAfterHold
        self.openRetry = openRetry
        self.openFreshness = openFreshness
        self.nightRereadGap = nightRereadGap
        self.maxNightRereads = maxNightRereads
        self.nightRereadEndMinute = nightRereadEndMinute
        self.eveningMinute = eveningMinute
        self.eveningEndMinute = eveningEndMinute
        self.calendar = calendar
    }

    // MARK: the person's wake time

    /// The wake time when the person has not chosen one: 07:30.
    public static let defaultWakeMinute = 7 * 60 + 30
    /// The wake times Ring tab > Settings offers: every 15 minutes from 05:00 to 10:00.
    public static let wakeChoices: [Int] = Array(stride(from: 5 * 60, through: 10 * 60, by: 15))

    /// The policy for a person who wakes at `wakeMinute` (minutes after midnight). The reminder comes an
    /// hour later, as 08:30 does after 07:30. A stored value outside the offered range (an old or
    /// damaged setting) falls back to 07:30, so the night hold can never swallow the whole day.
    public static func forWake(_ wakeMinute: Int?, calendar: Calendar = .current) -> AutoSyncPolicy {
        let wake = wakeMinute.flatMap { wakeChoices.contains($0) ? $0 : nil } ?? defaultWakeMinute
        return AutoSyncPolicy(wakeMinute: wake, reminderMinute: wake + 60, calendar: calendar)
    }

    /// "06:30": a minute of the day as shown (`ClockText`), like every other time in the app.
    public static func clock(_ minute: Int) -> String {
        ClockText.minute(minute)
    }

    // MARK: times of day

    /// `minute` minutes after the start of `date`'s day, in the policy's calendar.
    public func time(_ minute: Int, on date: Date) -> Date {
        let start = calendar.startOfDay(for: date)
        return calendar.date(bySettingHour: minute / 60, minute: minute % 60, second: 0, of: start)
            ?? start.addingTimeInterval(TimeInterval(minute * 60))
    }

    /// The wake time (07:30) on `date`'s day.
    public func wake(on date: Date) -> Date { time(wakeMinute, on: date) }

    /// The most recent wake time at or before `now`: today's after 07:30, otherwise yesterday's.
    public func latestWake(atOrBefore now: Date) -> Date {
        let today = wake(on: now)
        if today <= now { return today }
        let yesterday = calendar.date(byAdding: .day, value: -1, to: now) ?? now.addingTimeInterval(-86_400)
        return wake(on: yesterday)
    }

    /// Whether `date` falls in the night hours (midnight to the wake time) when no automatic sync starts.
    public func inNightHold(_ date: Date) -> Bool { date < wake(on: date) }

    // MARK: automatic syncs

    /// The earliest time an automatic sync may start, at or after `now`. Equal to `now` when one may
    /// start at once.
    public func nextAutoSync(_ log: PhoneSyncLog, now: Date) -> Date {
        // The evening read: when the gap would run past this evening's window, the window's start counts
        // instead (once an evening: after it, the last good sync is inside the window), as long as the
        // sync can still start inside the window and the last good sync is `eveningAfter` (2 hours) older
        // than the window's start.
        let start = time(eveningMinute, on: now)
        let end = eveningEnd(on: now)
        if let good = log.lastGoodSync, start < end, good <= start.addingTimeInterval(-eveningAfter),
           good.addingTimeInterval(minimumGap) > end {
            let evening = nextAutoSync(log, now: now, gapEnd: start)
            if evening < end { return evening }
        }
        return nextAutoSync(log, now: now, gapEnd: log.lastGoodSync.map { $0.addingTimeInterval(minimumGap) })
    }

    private func nextAutoSync(_ log: PhoneSyncLog, now: Date, gapEnd: Date?) -> Date {
        var next = now
        if let gapEnd { next = max(next, gapEnd) }
        if log.lastAttemptFailed, let tried = log.lastAttempt {
            next = max(next, tried.addingTimeInterval(retryAfterFailure))
        }
        if let held = log.heldBySystemAt { next = max(next, held.addingTimeInterval(retryAfterHold)) }
        if inNightHold(next) { next = wake(on: next) }
        return next
    }

    /// The end of the evening read's window on `date`'s day: `eveningEndMinute` (23:30), or earlier so that
    /// it ends at least `minimumGap` before the next day's wake time (23:00 for a 05:00 wake time). It ends
    /// before midnight so no reply is dated by the next day.
    public func eveningEnd(on date: Date) -> Date {
        let latest = wakeMinute + 24 * 60 - Int(minimumGap / 60)
        return time(min(eveningEndMinute, latest), on: date)
    }

    /// Whether an automatic sync may start now.
    public func isDue(_ log: PhoneSyncLog, now: Date) -> Bool { nextAutoSync(log, now: now) <= now }

    /// What to do when the system completes the pending connect (the ring came into range): sync when one
    /// is due and the app can run it, otherwise let the ring go at once and arm again for `nextAutoSync`.
    /// The pending connect may complete later than the time it was armed for, for example after midnight,
    /// when the night hold moves the next sync to the wake time; letting go must not lose that sync.
    public func whenRingConnects(_ log: PhoneSyncLog, now: Date, canSync: Bool) -> RingConnectedAction {
        if canSync && isDue(log, now: now) { return .sync }
        return .letGo(armAgainAt: nextAutoSync(log, now: now))
    }

    /// How much a sync starting now reads: the full pull when there was no complete full pull since
    /// the latest wake time (the first sync of the morning, or the first one after a missed morning),
    /// otherwise today only, with yesterday's steps too while they were not read on the current day
    /// (`readsYesterdaysSteps`: the evening after yesterday's last sync would otherwise wait for the
    /// morning's full pull). Sync now, automatic syncs and syncs on opening the app all follow this rule.
    /// A sync that is not the full pull reads last night too when `SmartWakeSync.shouldReadNight` says so
    /// (which includes `rereadsNight`).
    public func scope(_ log: PhoneSyncLog, now: Date) -> PullScope {
        guard let full = log.lastFullSync else { return .full }
        if full < latestWake(atOrBefore: now) { return .full }
        return readsYesterdaysSteps(log, now: now) ? .todayAndYesterday : .todayOnly
    }

    /// Whether a sync starting now also reads yesterday's steps (activity, days_ago 1): until a sync on
    /// the current day read them whole (`yesterdaysStepsReadAt`, or a complete full pull today). So a sync
    /// after midnight, or at 06:00, reads the evening after yesterday's last sync, and when that one
    /// request fails, the next sync asks again, even though today's steps came in.
    public func readsYesterdaysSteps(_ log: PhoneSyncLog, now: Date) -> Bool {
        let startOfToday = calendar.startOfDay(for: now)
        if let read = log.yesterdaysStepsReadAt, read >= startOfToday { return false }
        if let full = log.lastFullSync, full >= startOfToday { return false }
        return true
    }

    /// Whether last night is already on the phone: a complete full pull today after the wake time, or
    /// after the end of the night the ring recorded (`nightEnd`), whichever comes first.
    public func lastNightSynced(_ log: PhoneSyncLog, now: Date, nightEnd: Date? = nil) -> Bool {
        guard let full = log.lastFullSync, calendar.isDate(full, inSameDayAs: now) else { return false }
        if full >= wake(on: now) { return true }
        if let end = nightEnd, calendar.isDate(end, inSameDayAs: now), full >= end { return true }
        return false
    }

    /// Whether a whole sync starting now also reads last night again (the V2 sleep and SpO2 requests of
    /// the full pull), although today's full pull is done. That pull may have come while the person
    /// still slept (a lie-in past the wake time), or minutes after they got up, before the ring had
    /// closed the night; without a second read the night would stay cut short, or missing, until
    /// tomorrow's pull. The phone cannot tell from one read whether a night is over, so it reads the
    /// night again until a read leaves it as it was.
    ///
    /// True when all of these hold:
    /// - it is past the wake time, before `nightRereadEndMinute` (22:00), and today's full pull is done
    ///   (before that, the full pull itself reads the night);
    /// - the last try to read the night (the full pull, or a later try) is at least `nightRereadGap` old;
    /// - fewer than `maxNightRereads` syncs tried to read the night again since the full pull;
    /// - the night is not known to be over: no night is stored for today (`.missing`), or the stored
    ///   night does not end where the phone's night ended before the last read that brought nights back
    ///   (`nightEndBeforeReread`). That is so when that read moved the end, when no read has brought
    ///   nights back since the full pull, and when the stored night was changed some other way since
    ///   (history brought in from the Mac, or a change of time zone). `.unknown` (the app could not
    ///   look) never reads again.
    ///
    /// So every morning's night is read once more after the full pull. A night that was over comes back
    /// as it was, and that is the last read; one that grew (the person slept on) is read once more after
    /// that, and so on up to the count. A try that failed (the link dropped, the reply did not come in
    /// whole or held no nights) counts and is followed by the next one no sooner than `nightRereadGap`.
    /// A night that stays missing is never known to be over, so it is asked for up to the count; see
    /// `opensForNight` for what that may cost. Sync now, automatic syncs and syncs on opening the app
    /// all follow this rule, like `scope`.
    public func rereadsNight(_ log: PhoneSyncLog, now: Date, night: NightOnPhone) -> Bool {
        let wakeTime = wake(on: now)
        // "Past the wake time" also follows from the guards below (a full pull at or after the wake time,
        // and the gap after it); it is written out so the code reads like the list above.
        guard now >= wakeTime, now < time(nightRereadEndMinute, on: now) else { return false }
        guard let full = log.lastFullSync, full >= wakeTime else { return false }
        guard log.nightRereads < maxNightRereads else { return false }
        let tried = max(full, log.nightTriedAt ?? full)
        guard now.timeIntervalSince(tried) >= nightRereadGap else { return false }
        switch night {
        case .unknown:
            return false
        case .missing:
            return true
        case .ended(let end):
            guard calendar.isDate(end, inSameDayAs: now) else { return false }
            return log.nightEndBeforeReread != end
        }
    }

    /// Whether opening the app runs a whole sync to read last night again: whenever `rereadsNight` says
    /// a whole sync would read it, except for a night that is still missing after one try. No night at
    /// all is also what a ring that was not worn in the night looks like, so it is worth one whole
    /// sync, not three; the tries that are left go with syncs that run anyway (the automatic ones,
    /// Sync now), where they add two requests.
    public func opensForNight(_ log: PhoneSyncLog, now: Date, night: NightOnPhone) -> Bool {
        guard rereadsNight(log, now: now, night: night) else { return false }
        return !(night == .missing && log.nightRereads > 0)
    }

    /// Whether today's steps are older than `openFreshness`: last read longer ago than that, read on an
    /// earlier day (steps read at 23:50 are not today's at 00:10), or never.
    public func stepsAreStale(_ log: PhoneSyncLog, now: Date) -> Bool {
        guard let read = log.stepsLastRead, read >= calendar.startOfDay(for: now) else { return true }
        return now.timeIntervalSince(read) > openFreshness
    }

    /// What opening the app does. A whole sync (`.sync`) when an automatic sync is due, or, after the
    /// wake time, when last night is not in yet (the 08:30 reminder brings the person here), or when the
    /// night is due to be read again (`opensForNight`: the person is up and looking, so this is when a
    /// lie-in's night comes in whole). Otherwise a steps-only sync (`.stepsOnly`) when today's steps are
    /// stale (`stepsAreStale`), at any time of day (the night hold too: the person is looking). All but
    /// the first at most every `openRetry`, and never while another ring paired to this phone holds
    /// syncs back (`retryAfterHold`). `night` is what the phone holds of last night; left out
    /// (`.unknown`), the night is never read again. The app asks `SmartWakeSync.openSync`, which starts
    /// from this answer and runs a whole sync instead early in the morning and by day.
    public func openSync(_ log: PhoneSyncLog, now: Date, night: NightOnPhone = .unknown) -> OpenSync {
        if isDue(log, now: now) { return .sync }
        if let held = log.heldBySystemAt, now < held.addingTimeInterval(retryAfterHold) { return .noSync }
        if let tried = log.lastAttempt, now < tried.addingTimeInterval(openRetry) { return .noSync }
        if now >= wake(on: now) && !lastNightSynced(log, now: now, nightEnd: night.end) { return .sync }
        if opensForNight(log, now: now, night: night) { return .sync }
        if stepsAreStale(log, now: now) { return .stepsOnly }
        return .noSync
    }

    /// Whether opening the app syncs at all (`openSync` is not `.noSync`).
    public func syncOnOpen(_ log: PhoneSyncLog, now: Date, night: NightOnPhone = .unknown) -> Bool {
        openSync(log, now: now, night: night) != .noSync
    }

    // MARK: the morning reminder

    /// The 08:30 "Tap to load last night" reminders to keep scheduled: one a day for `days` days from
    /// today, dated (not repeating), leaving out times already past and today's once last night is in.
    public func reminderDates(_ log: PhoneSyncLog, now: Date, nightEnd: Date? = nil, days: Int = 7) -> [Date] {
        let synced = lastNightSynced(log, now: now, nightEnd: nightEnd)
        var out: [Date] = []
        for offset in 0..<max(0, days) {
            guard let day = calendar.date(byAdding: .day, value: offset, to: calendar.startOfDay(for: now)) else {
                continue
            }
            let fire = time(reminderMinute, on: day)
            if fire <= now { continue }
            if offset == 0 && synced { continue }
            out.append(fire)
        }
        return out
    }

    /// The reminder's identifier for the day of `date` ("morning-2026-11-16"), so a day's reminder can
    /// be replaced or removed.
    public func reminderID(_ date: Date) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return MorningReminder.idPrefix + String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }
}

/// What the app does with a connection the system made by itself (the pending connect).
public enum RingConnectedAction: Equatable, Sendable {
    /// Run the sync; it takes the connection over.
    case sync
    /// Drop the connection at once (the ring is never left connected) and plan the automatic sync again,
    /// so the pending connect is armed at `armAgainAt`.
    case letGo(armAgainAt: Date)
}

/// The 08:30 reminder's wording. Generic on purpose: no numbers on the lock screen.
public enum MorningReminder {
    public static let idPrefix = "morning-"
    public static let title = "Raavu"
    public static let body = "Tap to load last night"
}

/// What the Today screen shows.
public enum TodaySource: String, Codable, Equatable, Sendable {
    /// Scores worked out on this phone from its own ring data.
    case ring
    /// Nothing yet.
    case none

    /// What Today draws for `source`: nothing but the header and the line that says to update while the
    /// phone's history is from a newer version, whatever the source.
    public static func shown(_ source: TodaySource, problem: SyncProblem?) -> TodaySource {
        problem == .dataFromNewerVersion ? .none : source
    }
}

/// Which actions on the ring's data the Ring tab offers while the phone's ring history can't be used.
public enum StoreAvailability {
    /// Sync now: off while the history was saved by a newer version (a sync could only be refused). After a
    /// failed open it stays on, because a sync opens the history again first.
    public static func canSync(_ problem: SyncProblem?) -> Bool {
        problem != .dataFromNewerVersion
    }

    /// Back up now: off while the history is from a newer version or can't be opened.
    public static func canBackUp(_ problem: SyncProblem?) -> Bool {
        problem != .dataFromNewerVersion && problem != .cannotOpenData
    }

    /// The line a backup shows when it can't run because the history isn't open (after a folder was just
    /// chosen, say): the problem's own line, or "can't open" when there is none.
    public static func backupBlockedLine(_ problem: SyncProblem?) -> String {
        RingWording.text(for: problem) ?? RingWording.cannotOpenData
    }
}

/// Why the last sync did not finish, in the terms the person can act on. The app maps the engine's
/// failure to one of these, and `RingWording.text(for:)` gives the line Settings, Today and Trends show.
public enum SyncProblem: Equatable, Sendable, CaseIterable {
    /// The ring was not found nearby (also what the phone sees while the Mac holds the ring).
    case notFound
    /// Another ring is paired to this phone and the chosen ring was not reached: choose the right ring,
    /// or Forget the other one in Settings > Bluetooth. (The chosen ring paired to this phone is normal.)
    case anotherRingPaired
    /// A device with the chosen ring's address was seen, but this phone doesn't know it as that ring (a copy
    /// of the address, or the ring on a new phone). Nothing was connected: choose the ring again.
    case ringNotRecognised
    case bluetoothOff
    case bluetoothNotAllowed
    case noRingChosen
    /// Some replies are missing; the rest is saved.
    case partial
    /// The sync stopped early (the ring dropped the connection, or the time ran out).
    case interrupted
    /// The phone's ring database could not be opened.
    case cannotOpenData
    /// The phone's ring database was saved by a newer version of the app (an older build was installed
    /// over it). It was left as it is.
    case dataFromNewerVersion

    /// What keeps Raavu from Bluetooth right now, nil when nothing does. `on` is nil while iOS can't tell (Bluetooth is starting or
    /// resetting); that is never called off.
    public static func bluetooth(allowed: Bool, on: Bool?) -> SyncProblem? {
        allowed ? (on == false ? .bluetoothOff : nil) : .bluetoothNotAllowed
    }

    /// Whether a line on the screen that asks for Bluetooth has done its work. While iOS can't tell, "off" stays: the link says when
    /// Bluetooth is on.
    public func isOver(allowed: Bool, on: Bool?) -> Bool {
        switch self {
        case .bluetoothOff: return !allowed || on == true
        case .bluetoothNotAllowed: return allowed
        default: return false
        }
    }

    /// What a line on the screen that asks for Bluetooth has to say now: nil once Bluetooth is there again, and the other of the two
    /// lines when that is what keeps Raavu from it by now. While iOS can't tell, the line stays: the link says when it can. A problem
    /// that isn't about Bluetooth stays as it is.
    public func lineNow(allowed: Bool, on: Bool?) -> SyncProblem? {
        guard self == .bluetoothOff || self == .bluetoothNotAllowed else { return self }
        if allowed, on == nil { return self }
        return Self.bluetooth(allowed: allowed, on: on)
    }

    /// The reason a try failed, as it is by the time the try has ended. A failed connection is known for up to 5 seconds before that,
    /// long enough to turn Bluetooth on: then the sync only stopped early.
    public func atTheEnd(bluetooth now: SyncProblem?) -> SyncProblem {
        (self == .bluetoothOff || self == .bluetoothNotAllowed) ? (now ?? .interrupted) : self
    }
}

/// Short lines for the Ring part of the app. Wellness wording only.
public enum RingWording {
    /// "From your ring · 07:42"
    public static func fromRing(syncedAt: Date, timeZone: TimeZone = .current) -> String {
        "From your ring · " + hourMinute(syncedAt, timeZone: timeZone)
    }

    /// "07:42" in `timeZone`, as shown (`ClockText`).
    public static func hourMinute(_ date: Date, timeZone: TimeZone = .current) -> String {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = timeZone
        let parts = c.dateComponents([.hour, .minute], from: date)
        return ClockText.minute((parts.hour ?? 0) * 60 + (parts.minute ?? 0))
    }

    /// "Last synced 07:42 · ring 76%", "Last synced yesterday 21:10", and an older day in the phone's own
    /// order, as the app's other dates (`DashboardWording.shortDate`): "Last synced Nov 14 08:01" on a US
    /// English phone, "Last synced 14 Nov 08:01" on a British one, whatever calendar the phone uses.
    public static func lastSynced(_ date: Date?, battery: Int?, now: Date = Date(),
                                  calendar: Calendar = .current, locale: Locale = .current) -> String {
        guard let date else { return "Not synced from this phone yet" }
        let clock = hourMinute(date, timeZone: calendar.timeZone)
        let when: String
        if calendar.isDate(date, inSameDayAs: now) {
            when = clock
        } else if let y = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: y) {
            when = "yesterday " + clock
        } else {
            let isoDay = String(WallClock.isoMinute(date, timeZone: calendar.timeZone).prefix(10))
            when = DashboardWording.shortDate(isoDay, locale: locale) + " " + clock
        }
        return "Last synced " + when + (battery.map { " · ring \($0)%" } ?? "")
    }
}

/// Picks the freshest battery level between the last sync's reading and the battery log's last reading.
/// When a sync returned no battery reading and carried forward an earlier percentage (`syncBatteryAt != syncAt`),
/// keeps the original measurement minute so the UI never displays an hours-old reading as current.
public struct BatteryReadingDisplay: Equatable, Sendable {
    public let percent: Int
    /// Wall-clock minute ("YYYY-MM-DDTHH:MM") to show beside "Level", or nil when measured at the latest sync.
    public let at: String?

    public init(percent: Int, at: String?) {
        self.percent = percent
        self.at = at
    }

    public static func choose(syncAt: Date?, syncBattery: Int?, syncBatteryAt: Date?,
                              loggedPercent: Double?, loggedISO: String?,
                              timeZone: TimeZone = .current) -> BatteryReadingDisplay? {
        let synced: (percent: Int, iso: String, stale: Bool)? = syncAt.flatMap { at in
            syncBattery.map { pct in
                let measured = syncBatteryAt ?? at
                let iso = WallClock.isoMinute(measured, timeZone: timeZone)
                let stale = syncBatteryAt != nil && syncBatteryAt != at
                return (pct, iso, stale)
            }
        }
        let logged: BatteryReadingDisplay? = loggedPercent.flatMap { pct in
            loggedISO.map { BatteryReadingDisplay(percent: Int(pct.rounded()), at: $0) }
        }
        switch (synced, logged) {
        case let (s?, l?):
            if (l.at ?? "") > s.iso { return l }
            return BatteryReadingDisplay(percent: s.percent, at: s.stale ? s.iso : nil)
        case let (s?, nil):
            return BatteryReadingDisplay(percent: s.percent, at: s.stale ? s.iso : nil)
        case let (nil, l?):
            return l
        case (nil, nil):
            return nil
        }
    }
}

extension RingWording {

    /// The ring section's line for the chosen ring when iOS has it paired to this phone: the normal state
    /// once the ring has paired with the phone, as it did with the Mac.
    public static let pairedToThisPhone = "Paired to this iPhone"
    /// Choose my ring's line under a ring: whether it is paired, and whether it is known to be the ring chosen before
    /// (`chosen`, nil when none was). One that isn't may still be it, so the line doesn't rule that out.
    public static func candidateNote(paired: Bool, chosen: Bool?) -> String? {
        let known = chosen.map { $0 ? "the ring you chose before" : "may not be the ring you chose before" }
        guard paired else { return known.map { $0.prefix(1).uppercased() + $0.dropFirst() } }
        return [pairedToThisPhone, known].compactMap { $0 }.joined(separator: " · ")
    }
    /// The question before a ring that isn't known to be the chosen one replaces it.
    public static let confirmOtherRingTitle = "Use this ring?"
    public static let confirmOtherRing =
        "Raavu can't tell whether this is the ring you chose before. It may be someone else's ring. Choose it only if it's the ring you wear."
    public static let useThisRing = "Use this ring"
    /// Shown when another ring is paired to this phone and the chosen ring was not reached. The only sync
    /// problem line that mentions Forget: the ring the person chose, paired to this phone, is normal. It
    /// never tells the person to pick the paired ring: that ring may be someone else's.
    public static let anotherRingPaired = anotherRingPaired(then: "tap Choose my ring and choose it again.")
    public static let ringNotRecognised = ringNotRecognised(then: "open the Ring tab, tap Choose my ring again and pick yours.")

    /// Both end with where to choose a ring: the Ring tab, or the first setup's own button (`FirstSetup.problemText`).
    static func anotherRingPaired(then choose: String) -> String {
        "Another ring is paired to this iPhone, so Raavu couldn't reach the ring you chose. The paired ring may not be yours. If it isn't the ring you wear, open iPhone Settings > Bluetooth, tap ⓘ next to it, then Forget This Device. If it is the ring you wear, \(choose)"
    }

    static func ringNotRecognised(then choose: String) -> String {
        "Raavu saw a ring that looks like yours, but this iPhone can't confirm it's the one you chose, so it didn't connect. Go somewhere with no other rings nearby, then \(choose)"
    }

    /// After "Apply logging settings to ring", when the ring's settings did not come back. Nil when the ring
    /// was not reached: the sync problem's own line is on the same card and says what to do, and a second
    /// line would give other advice. After a sync that stopped early that line says what to do as well, so this
    /// one says only what is missing.
    public static func settingsNotRead(after problem: SyncProblem?) -> String? {
        switch problem {
        case nil, .partial?:
            return "Raavu couldn't read the ring's settings. Keep the ring close to the phone and try again."
        case .interrupted?:
            return "Raavu couldn't read the ring's settings."
        case .notFound?, .ringNotRecognised?, .anotherRingPaired?, .bluetoothOff?, .bluetoothNotAllowed?,
             .noRingChosen?, .cannotOpenData?, .dataFromNewerVersion?:
            return nil
        }
    }
    /// The ring was not found: too far away, an empty battery, or connected to another device, when it doesn't
    /// advertise. The likely causes come first.
    public static let notFound =
        "Raavu couldn't find your ring. Keep it close to the phone, and charge it if the battery may be empty. If it's connected to another phone or computer, disconnect it there. Then try again."
    public static let bluetoothOff = "Bluetooth is off. Turn it on in Control Center or iPhone Settings > Bluetooth."
    public static let bluetoothNotAllowed =
        "Raavu isn't allowed to use Bluetooth. Turn on Raavu in iPhone Settings > Privacy & Security > Bluetooth."
    public static let noRingChosen = "Choose your ring first: tap Choose my ring."
    public static let partial = "Some readings are missing. The rest are saved. The next sync may recover more."
    /// After a sync that reached the ring and then stopped: what to do next. It shows on Today and Trends too, so it names the tab
    /// that has the button; the first setup has its own (`FirstSetup.problemText`).
    public static let interrupted = interrupted(batteryIsLow: false, then: syncNowOnRingTab)
    static let syncNowOnRingTab = "tap Sync now on the Ring tab."

    /// `batteryIsLow`: charging comes first (RingKit's `BatteryStats.isLow`). The line doesn't say that this stopped the sync: the
    /// app can't know that.
    static func interrupted(batteryIsLow: Bool, then next: String) -> String {
        "The sync stopped early. What arrived is saved. "
            + (batteryIsLow ? "The ring's battery is low, so charge it. Then keep it close to the phone and \(next)"
                            : "Keep the ring close to the phone and \(next)")
    }
    public static let cannotOpenData = "Raavu couldn't open its ring data on this phone."
    public static let dataFromNewerVersion =
        "Your ring history was saved by a newer version of Raavu. Update Raavu to open it. Nothing was changed."

    /// The line for a sync that did not finish, or nil when there is nothing to say. `batteryIsLow` changes only the line of a sync
    /// that stopped early.
    public static func text(for problem: SyncProblem?, batteryIsLow: Bool = false) -> String? {
        switch problem {
        case nil: return nil
        case .notFound?: return notFound
        case .anotherRingPaired?: return anotherRingPaired
        case .ringNotRecognised?: return ringNotRecognised
        case .bluetoothOff?: return bluetoothOff
        case .bluetoothNotAllowed?: return bluetoothNotAllowed
        case .noRingChosen?: return noRingChosen
        case .partial?: return partial
        case .interrupted?: return interrupted(batteryIsLow: batteryIsLow, then: syncNowOnRingTab)
        case .cannotOpenData?: return cannotOpenData
        case .dataFromNewerVersion?: return dataFromNewerVersion
        }
    }
    /// A search that Bluetooth stopped, when Bluetooth is there again by its end.
    public static let searchStopped = "The search stopped early. Try again."
    /// Choose my ring's line, kept up with Bluetooth after the search or the try has ended (`SyncProblem.lineNow`). A search that
    /// stopped before iOS could say why, as while its permission question was still open, says it once iOS does.
    public static func choiceLine(_ line: String?, allowed: Bool, on: Bool?) -> String? {
        if line == searchStopped { return text(for: SyncProblem.bluetooth(allowed: allowed, on: on)) ?? line }
        let both: [SyncProblem] = [.bluetoothOff, .bluetoothNotAllowed]
        guard let asked = both.first(where: { text(for: $0) == line }) else { return line }
        return text(for: asked.lineNow(allowed: allowed, on: on))
    }
    public static let nothingFound =
        "No ring showed up. Keep your ring close to the phone, and charge it if the battery may be empty. If it's connected to another phone or computer, disconnect it there. Then try again."

    /// What a tap on a ring changes on it, in the order it happens. Said before the first ring in the list.
    public static func firstSyncChanges(_ prefs: RingLoggingPreferences) -> [String] {
        func isOn(_ on: Bool) -> String { on ? "on" : "off" }
        return [
            "It sets what the ring records, also overnight: heart rate every \(prefs.hrIntervalMinutes) minutes, daytime stress \(isOn(prefs.stressEnabled)), blood oxygen \(isOn(prefs.spo2Enabled)), HRV on, skin temperature on. If the ring was set differently before, that changes.",
            "It reads what the ring has stored, and then sends this iPhone's time to the ring when its clock needs it.",
        ]
    }
    /// Whether the last sync's problem shows under Choose my ring: not while a search runs, nor after one when it is
    /// "couldn't find your ring", which would read as the search's own result. The next sync clears `searched`.
    public static func showsSyncProblem(_ problem: SyncProblem?, finding: Bool, searched: Bool) -> Bool {
        problem != nil && !finding && !(searched && problem == .notFound)
    }

    public static let firstConnection = "The first connection can take about 40 seconds."

    /// The Ring tab's text above the rings that were found.
    public static func tapYourRing(_ prefs: RingLoggingPreferences) -> String {
        (["Tap only your own ring. Raavu connects to it and adds its readings to yours."] + firstSyncChanges(prefs) + [firstConnection]).joined(separator: " ")
    }

    /// While the ring that was tapped is being connected to.
    public static func connecting(to name: String?) -> String {
        "Connecting to \(candidateName(name))… This can take about 40 seconds. Keep the ring close to the phone."
    }

    /// The ring that was tapped could not be connected to: it was not saved, and a ring chosen before stays.
    public static func couldNotConnect(to name: String?, keeping current: String?) -> String {
        let stays = current.map { " Your ring is still \($0)." } ?? ""
        return "Raavu couldn't connect to \(candidateName(name)), so it wasn't saved." + stays
            + " Keep the ring close to the phone, make sure no other phone or computer is connected to it, then look for rings again."
    }

    /// Choose my ring found more than one ring that could be the chosen one: the app does not guess, and
    /// names them all.
    public static func severalRingsMatch(_ names: [String?]) -> String {
        let shown = names.map { candidateName($0) }
        let list: String
        switch shown.count {
        case 0, 1: list = shown.joined()
        case 2: list = shown[0] + " and " + shown[1]
        default: list = shown.dropLast().joined(separator: ", ") + " and " + (shown.last ?? "")
        }
        return "More than one ring could be yours: \(list). Tap the one you wear."
    }

    /// The name shown in "Choose my ring": the advertised name only, never an address.
    public static func candidateName(_ advertised: String?) -> String {
        guard let name = advertised?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else {
            return "Ring without a name"
        }
        return name
    }
}
