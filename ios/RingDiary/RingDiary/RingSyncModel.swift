import Foundation
import RingDiaryCore
import RingKit
import RingSync
import UIKit
import UserNotifications

#if canImport(BackgroundTasks)
import BackgroundTasks
#endif

#if DEBUG && targetEnvironment(simulator)
/// The Simulator has no Bluetooth: there the app talks to pretend rings with made-up readings.
typealias PhoneLink = PretendRingLink
#else
typealias PhoneLink = CoreBluetoothLink
#endif

/// Identifiers shared with Info.plist (Config/Info.plist).
enum RingBackground {
    /// The background refresh that arms the morning sync (BGTaskSchedulerPermittedIdentifiers).
    static let refreshTaskID = "ringdiary.morning-sync"
}

/// The phone's own ring sync (docs/IPHONE.md, step 2): reads, plus the ring clock once a day.
///
/// - Owns the phone's database (`PhoneRingStore`, on one actor) and one
///   `CoreBluetoothLink` with a restore identifier, made only once a ring is chosen (or when the person
///   taps Choose my ring), so the Bluetooth question is never asked before then.
/// - Choose my ring lists rings by name only: first a ring iOS has paired to this phone ("Paired to this
///   iPhone"; such a ring does not advertise), then rings nearby. The one tapped is pinned in this app's
///   UserDefaults: by the address in its advertisement, or, for a paired ring, by this phone's identifier
///   for it. When more than one listed ring could be the chosen one, the app names them and does not
///   guess. A paired ring that can't be shown to be the ring chosen before (it may be someone else's) is
///   marked so, and the app asks before it replaces the chosen ring with it.
/// - The ring asks the phone to pair, as it did with the Mac, and iOS then keeps its own link to it. That
///   is normal: the Ring section says "Paired to this iPhone" and every sync goes through that link.
/// - Automatic sync: while the app runs, and after iOS relaunches it for Bluetooth, a pending connect to
///   the pinned ring waits whenever a sync is due (`AutoSyncPolicy`: at most once every 6 hours, never in
///   the night before the wake time, 07:30 unless the person chose another), so the phone syncs when the ring comes into range. The rules are in
///   RingDiaryCore and tested there.
/// - The 08:30 "Tap to load last night" reminder (an hour after the wake time), only when the person turns it on.
/// - The Monday "Tap to see your week" notification (the wake time plus 90 minutes, `WeekReminder`), only when
///   the person turns it on.
/// - Last night again: the morning's full pull may come before the night is over (a lie-in, or the person
///   had only just got up), so a later whole sync reads the night once more, and again while a read still
///   changes it; opening the app runs one for it (`AutoSyncPolicy.rereadsNight` and `opensForNight`: at
///   most 3 tries after a morning's pull, at least 45 minutes apart, none from 22:00 on).
/// - Opening the app early, and by day (`SmartWakeSync`): from 04:00 to the wake time, while no night is
///   stored for today, opening the app runs one whole sync a morning that also reads the night. That
///   early read does not count for the automatic syncs, so the morning's full pull keeps the wake time.
///   Sync now in those hours reads the night too. From the wake time to 22:00, opening the app runs a
///   whole sync instead of a steps read when the last whole sync is 3 hours old or more.
/// - If another ring is paired to this phone and the chosen ring was not reached, it says how to choose
///   the right ring (or Forget the other one) and waits 6 hours. A ring the Mac holds just isn't found,
///   and the "not found" line says why.
/// - Sync, Choose my ring and the Mac import each have their own flag, so one ending never clears another.
/// - Ring nearby (RingNearbyPage.swift) holds the ring's link for itself while a session runs
///   (`exclusiveLinkUse`): no sync, pending connect or search for rings starts then, and a Sync now tapped
///   meanwhile runs once the session has let the ring go.
@MainActor
final class RingSyncModel: ObservableObject {
    static let shared = RingSyncModel()

    /// The last sync that stored data, as Settings shows it.
    struct LastSync: Codable, Equatable {
        var at: Date
        var battery: Int?
        /// When `battery` was actually measured (nil for entries persisted before this field existed,
        /// or when no battery reading has been stored). Stays unchanged if a later sync gets no battery
        /// reply so an old percentage is never presented as newly measured.
        var batteryAt: Date?
        var rows: Int

        init(at: Date, battery: Int?, batteryAt: Date? = nil, rows: Int) {
            self.at = at
            self.battery = battery
            self.batteryAt = batteryAt
            self.rows = rows
        }
    }

    struct ImportSummary: Equatable {
        var title: String
        var lines: [String]
    }

    /// Choose my ring is scanning.
    @Published private(set) var isFinding = false
    /// The tapped ring that is being connected to for the first time; `isFinding` stays true meanwhile, so
    /// nothing else uses the link.
    @Published private(set) var connectingTo: RingCandidate?
    /// A page holds the ring's link for itself (a Ring nearby session), from its start until its run has
    /// let the ring go (`endExclusiveUse`). While it is true no sync, pending connect, search for rings or
    /// test starts. Not behind any build flag.
    @Published private(set) var exclusiveLinkUse = false
    /// Sync now was asked for while a page held the link: it runs once the page has let the ring go. The
    /// Ring tab shows it as syncing meanwhile (`isSyncing`).
    @Published private var syncNowAsked = false
    /// Set while a pending connect was armed by `backgroundRefresh()`, cleared when consumed or on foreground open.
    private var backgroundRefreshArmed = false
    /// The Mac import is copying or importing.
    @Published private(set) var isImporting = false
    /// The running sync's progress, 0...1; nil while no sync runs.
    @Published private(set) var syncFraction: Double? = nil
    /// Current human-readable sync stage ("Connecting…", "Reading sleep…", "Updating scores…"); nil when idle.
    @Published private(set) var syncStageLabel: String? = nil
    /// Why the last sync did not finish (nil when it did), shown in Settings, on Today and on Trends.
    @Published private(set) var syncProblem: SyncProblem? = nil
    @Published private(set) var candidates: [RingCandidate] = []
    /// A Choose my ring search finished (so an empty list means nothing was found).
    @Published private(set) var searched = false
    private var search = RingSearch()
    /// The chosen ring's advertised name, for display only.
    @Published private(set) var ringName: String? = nil
    /// iOS has the chosen ring paired to this phone ("Paired to this iPhone"): the normal state once the
    /// ring has paired with the phone. Shown while iOS holds its link to the ring (in range).
    @Published private(set) var pairedToThisPhone = false
    /// A ring the person tapped that needs a yes first (`RingChoice.confirm`): Settings asks.
    @Published private(set) var confirming: RingCandidate? = nil
    @Published private(set) var lastSync: LastSync? = nil
    /// When today's steps were last read from the ring (the start of the last sync whose activity reply
    /// for today came in whole): the Activity card's "as of", and the time that decides whether today's
    /// Activity is still "so far". Nil before a sync of this build recorded it.
    @Published private(set) var stepsReadAt: Date? = nil
    /// When the running sync started (nil once it ended), for the early look at today (`show`).
    private var syncStartedAt: Date?
    @Published private(set) var message: String? = nil
    /// How the last search for rings, or the last tap on one, ended when it needs saying. Apart from `message`,
    /// which every sync clears: it stays until the next search or tap.
    @Published private(set) var choiceMessage: String? = nil
    /// What Settings > Notifications says when a notification was turned on and iOS doesn't allow it.
    @Published private(set) var notificationProblem: String? = nil
    @Published private(set) var importSummary: ImportSummary? = nil
    /// Result of the last phone-backup restore in Ring tab > Settings > Your backups.
    @Published private(set) var restoreSummary: ImportSummary? = nil
    @Published private(set) var phoneSummary: TodaySummary? = nil
    @Published private(set) var phoneHasToday = false
    /// The phone holds ring data of its own (then Today shows the phone's dashboard by default). Kept in
    /// the app's storage and read at launch, so the first frame already shows This phone: the database is
    /// read off the main thread after the first frame (and, without WAL, can't be asked while a sync
    /// runs), and the stale Mac summary (or Setup) must never flash first.
    @Published private(set) var phoneHasData = false
    /// Goes up each time the phone's summary is read again (after a sync or an import), so the
    /// dashboard reloads.
    @Published private(set) var phoneDataVersion = 0
    /// That read came after the last sync's end: false from the start of a sync until its readings are read, so also
    /// for the early look at today (`show`), when the older days are not in yet.
    @Published private(set) var phoneDataIsWhole = true
    /// Goes up when a restored backup brought tags, check-ins or experiments, and when an experiment was started or
    /// changed, so the cards that show them read again.
    @Published private(set) var entriesVersion = 0
    @Published private(set) var remindersOn: Bool
    /// The Monday notification of the weekly summary is on (Ring tab > Settings > Notifications > Weekly summary). Off until
    /// the person turns it on.
    @Published private(set) var weekReminderOn: Bool
    /// The dream diary's morning notification, and whether iOS said no when it was last turned on.
    @Published private(set) var dreamNoticeOn: Bool
    @Published private(set) var dreamNoticeRefused = false
    /// The early-warning notice's switch (`DriftNotice`), off unless turned on.
    @Published private(set) var driftNoticeOn: Bool
    /// The early-warning notice being handed to iOS, if any.
    private var driftSending = DriftNotice.Sending()
    /// The tab a tap on a notification asked for (`NotificationRouter`). The tabs or the first screen,
    /// whichever shows, set it back to nil at once.
    @Published var requestedTab: AppTab? = nil
    /// A tap on the dream diary's notification: Trends opens the diary and clears it.
    @Published var requestedDreams = false
    /// The person's wake time, minutes after midnight (Ring tab > Settings). Automatic syncs wait for it; the
    /// morning reminder comes an hour later.
    @Published private(set) var wakeMinute: Int
    /// The sleep need the person set (Ring tab > Settings > Your sleep need), or nil for Automatic.
    @Published private(set) var ownSleepNeed: Int?
    /// The person finished the first setup or put it off ("Do this later"): the app opens on its tabs, also
    /// without a ring or a Mac backups folder.
    @Published private(set) var startedWithRing: Bool
    /// The screen of the first setup the person is on (`FirstSetup`); nil before it and once it is done.
    @Published private(set) var setupStep: FirstSetup.Step?
    /// The page of the feature tour, from 0.
    @Published private(set) var tourPage = 0
    /// What the ring's logging settings were at the last whole sync ("Heart rate every 30 min · SpO2 on …"),
    /// and whether they match "Turn on overnight logging". Nil before a sync has read them.
    @Published private(set) var loggingSummary: String?
    @Published private(set) var loggingIsOn: Bool?
    /// User-configurable sensor logging profile (defaults to 30-min HR + SpO2 + stress + HRV + temperature).
    @Published private(set) var loggingPrefs: RingLoggingPreferences

    /// Sample mode for Simulator screenshots (RING_DIARY_DEMO_FILE): made-up values, no Bluetooth.
    private(set) var isDemo = false
    /// Sample mode with a synthetic phone database (RING_DIARY_DEMO_DB), read like the real one.
    private var demoDatabase = false

    private let defaults = UserDefaults.standard
    /// The chosen ring. The link reads it through `trialPins`, which shows it the ring being tried instead
    /// while a tapped ring is connected to for the first time (`choose`).
    private let pinStore = UserDefaultsPinStore()
    private let trialPins = TrialPinStore(UserDefaultsPinStore())
    /// The first connection to a tapped ring, while it runs.
    private var tryoutTask: Task<Void, Never>?
    private var tryoutTimeID: UIBackgroundTaskIdentifier = .invalid
    /// The notification delegate. The notification center does not keep its delegate alive, so the model does.
    private let router = NotificationRouter()
    /// Ring tab > Settings > Your backups (`PhoneBackupModel`): a copy of the phone's data in a folder its owner chose:
    /// when they choose the folder, when they tap Back up now, and once a day after a sync if they leave that on.
    let backups: PhoneBackupModel
    private var store: PhoneRingStore? {
        didSet { store?.ownNeed.withLock { [ownSleepNeed] in $0 = ownSleepNeed } }
    }
    private var link: PhoneLink?
    private var log: PhoneSyncLog
    /// What the phone holds of last night, as of the last look at its data: `refreshPhoneSummary` (after
    /// every sync and import and whenever the app comes to the front), and the look every whole sync
    /// takes for itself before it decides (`runSync`). Unknown until the first look. A summary that
    /// cannot be read (the data is busy, or a read failed) keeps the value from before; a sync whose
    /// own look fails sets it to unknown. Opening the app and the reminders go by it. Opening the app
    /// reads the summary first, so it usually decides on that read; only when that read fails does it
    /// decide on what was seen last: an earlier read that worked or a whole sync's own look, whichever
    /// came later.
    private var night: NightOnPhone = .unknown
    /// The last read of the phone's summary that worked (`refreshPhoneSummary`), for the home screen widget's
    /// file; nil until one has worked since launch.
    private var lastPhoneSnapshot: PhoneRingStore.Snapshot?
    /// The ring's newest battery reading once a sync had failed, for that sync's line (`batteryIsLow`).
    private var batteryAfterFailure: RingBatteryReading?
    private var started = false
    /// The first start's work (the summary read, the pairing check and the sync plan), which a background
    /// refresh waits for after a launch.
    private var startTask: Task<Void, Never>?
    private var syncTask: Task<Void, Never>?
    private var armTimer: Task<Void, Never>?
    /// Serialized notification plans; each waits for the previous one so stale plans never overwrite newer state.
    private var reminderPlan: Task<Void, Never>?
    private var weekPlan: Task<Void, Never>?
    private var dreamPlan: Task<Void, Never>?
    private var expiryPlan: Task<Void, Never>?
    private var driftTask: Task<Void, Never>?
    private var backgroundTaskID: UIBackgroundTaskIdentifier = .invalid

    private enum Key {
        static let log = "ringsync.log"
        static let lastSync = "ringsync.last-sync"
        static let ringName = "ringsync.ring-name"
        static let reminders = "ringsync.morning-reminder"
        static let holdMeaning = "ringsync.hold-meaning"
        static let phoneHasData = "ringsync.phone-has-data"
        static let wakeMinute = "ringsync.wake-minute"
        static let startedWithRing = "ringsync.started-with-ring"
        static let setupStep = "ringsync.setup-step"
        /// The page of the feature tour, while `setupStep` is the tour.
        static let tourPage = "ringsync.setup-tour-page"
        /// The ids of the features the person was shown (`FeatureTour`), as a list. Missing: neither the tour nor "New in
        /// Raavu" was shown on this phone yet.
        static let seenFeatures = "features.seen"
        static let loggingSummary = "ringsync.logging-summary"
        static let loggingIsOn = "ringsync.logging-is-on"
        static let loggingUnread = "ringsync.logging-unread"
        static let loggingPrefs = "ringsync.logging-prefs"
        /// The last week end ("2026-11-15") whose summary was ready, and the last one the card showed.
        static let weekSettled = "ringsync.week-settled"
        static let weekSeen = "ringsync.week-seen"
        /// The Monday notification's switch (Bool).
        static let weekReminder = "ringsync.week-reminder"
        /// The early-warning notice's switch (Bool) and the wake day of the last notice sent ("2026-12-13").
        static let driftNotice = "ringsync.drift-notice"
        static let driftNotified = "ringsync.drift-notified"
    }

    private var policy: AutoSyncPolicy { AutoSyncPolicy.forWake(wakeMinute, calendar: .current) }

    /// Sample mode's file; nil in every build a person has. Known without making the model, which reads and tidies the
    /// settings: a deletion that waits for an answer about Apple Health opens nothing else.
    nonisolated static var demoFile: String? {
#if DEBUG && targetEnvironment(simulator)
        ProcessInfo.processInfo.environment["RING_DIARY_DEMO_FILE"]
#else
        nil
#endif
    }

    /// This app has pretend rings (`PhoneLink`), so its history is made up: nothing real comes in, and nothing goes to
    /// Apple Health, a backup or a report. True for every launch of such an app, also one that shows sample files:
    /// what one launch stores, the next one reads.
    nonisolated static var pretendsRings: Bool {
#if DEBUG && targetEnvironment(simulator)
        true
#else
        false
#endif
    }

    /// Stops a Debug Simulator app that doesn't have its own bundle id (`Config/Shared.xcconfig`; a `Local.xcconfig` can
    /// set another one), before it opens anything: it would use an ordinary app's history.
    nonisolated static func requireOwnBundleID() {
#if DEBUG && targetEnvironment(simulator)
        guard Bundle.main.bundleIdentifier?.hasSuffix(".pretend") == true else {
            fatalError("This build has pretend rings, so its bundle id must end in .pretend. In Config/Local.xcconfig set RING_BUNDLE_ID, not the whole id.")
        }
#endif
    }

    static let pretendNote = "This Simulator app has pretend rings, so no history can be brought in or saved outside it."

    private init() {
        backups = PhoneBackupModel()
        let defaults = UserDefaults.standard
        var loaded = defaults.data(forKey: Key.log).flatMap { try? JSONDecoder().decode(PhoneSyncLog.self, from: $0) }
            ?? PhoneSyncLog()
        // A hold recorded by an earlier build may be the chosen ring paired to this phone, which is now the
        // normal way to sync: drop it once, so it doesn't keep automatic syncs back for 6 hours.
        if defaults.integer(forKey: Key.holdMeaning) < PhoneSyncLog.holdMeaningVersion {
            loaded = loaded.forgettingHold()
            if let data = try? JSONEncoder().encode(loaded) { defaults.set(data, forKey: Key.log) }
            defaults.set(PhoneSyncLog.holdMeaningVersion, forKey: Key.holdMeaning)
        }
        log = loaded
        // The retired Apple-worded morning note (0.5.x) kept its switch and its tries (with the model's
        // words) here: removed once, so nothing of it stays on the phone.
        RetiredSettings.removeAll(from: defaults)
        remindersOn = defaults.bool(forKey: Key.reminders)
        weekReminderOn = defaults.bool(forKey: Key.weekReminder)
        dreamNoticeOn = defaults.bool(forKey: DreamDiary.noticeKey)
        driftNoticeOn = defaults.bool(forKey: Key.driftNotice)
        wakeMinute = AutoSyncPolicy.forWake(defaults.object(forKey: Key.wakeMinute) as? Int).wakeMinute
        ownSleepNeed = PhoneRingStore.ownSleepNeed(defaults)
        startedWithRing = defaults.bool(forKey: Key.startedWithRing)
        setupStep = defaults.string(forKey: Key.setupStep).flatMap { FirstSetup.Step(stored: $0) }
        tourPage = FeatureTour.page(stored: defaults.integer(forKey: Key.tourPage))
        loggingSummary = defaults.string(forKey: Key.loggingSummary)
        loggingIsOn = defaults.object(forKey: Key.loggingIsOn) as? Bool
        if let data = defaults.data(forKey: Key.loggingPrefs),
           let saved = try? JSONDecoder().decode(RingLoggingPreferences.self, from: data) {
            loggingPrefs = saved
        } else {
            loggingPrefs = .standard
        }
        // The properties below have starting values, so they are set once everything else is.
        lastSync = defaults.data(forKey: Key.lastSync).flatMap { try? JSONDecoder().decode(LastSync.self, from: $0) }
        stepsReadAt = loaded.stepsReadAt
        ringName = defaults.string(forKey: Key.ringName)
        // What the last read of the database said, or, before this build stored it, a sync that ran.
        phoneHasData = defaults.object(forKey: Key.phoneHasData) as? Bool ?? (lastSync != nil)
#if DEBUG && targetEnvironment(simulator)
        let env = ProcessInfo.processInfo.environment
        if env["RING_DIARY_DEMO_SETUP"]?.isEmpty == false || Self.demoFile != nil {
            // The same app may have a pretend ring from another launch: a picture shows none of it.
            ringName = nil
            setupStep = nil
            startedWithRing = false
            loggingIsOn = nil
            loggingSummary = nil
        }
        if let screen = env["RING_DIARY_DEMO_SETUP"], !screen.isEmpty {
            isDemo = true
            loadDemoSetup(screen)
        } else if let path = Self.demoFile {
            isDemo = true
            phoneHasData = false   // sample mode decides for itself
            ownSleepNeed = nil     // sample mode starts on Automatic and never stores a choice
            loadDemo(path: path, screen: env["RING_DIARY_DEMO_SCREEN"])
        }
#endif
    }

    // MARK: starting

    /// Called at launch (also a background launch for Bluetooth or a refresh): opens the database and,
    /// when a ring is chosen, the Bluetooth link, so iOS can hand back a pending connect. The notification
    /// delegate is set first, before every guard, also in sample mode: `RingDiaryApp.init` calls this, so it
    /// is set during launch, as a tap that launches the app needs.
    func start() {
        UNUserNotificationCenter.current().delegate = router
        guard !isDemo, !DeleteAllRun.shared.blocksWork else { return }
        openStoreIfNeeded()
        guard !started else { return }
        started = true
        if pinStore.load() != nil { _ = makeLink() }
        startTask = Task {
            await refreshPhoneSummary()
            refreshPairing()
            planAutomaticSync()
        }
    }

    /// What keeps Raavu from Bluetooth right now, from what iOS says; no search or connection is made for it.
    private var bluetoothProblem: SyncProblem? {
        SyncProblem.bluetooth(allowed: !PhoneLink.bluetoothNotAllowed, on: link?.bluetoothIsPoweredOn)
    }

    /// The line that asks for Bluetooth, whether a search or a sync left it, goes once Bluetooth is there again, and says the other
    /// reason when that one is left: allowed now, but off. It starts nothing.
    private func recheckBluetooth() {
        let allowed = !PhoneLink.bluetoothNotAllowed, on = link?.bluetoothIsPoweredOn
        let line = RingWording.choiceLine(choiceMessage, allowed: allowed, on: on)
        if line != choiceMessage { choiceMessage = line }
        let problem = syncProblem?.lineNow(allowed: allowed, on: on)
        if problem != syncProblem { syncProblem = problem }
    }

    /// Asks the link whether iOS has the chosen ring paired to this phone, for the Ring section. While the
    /// link can't tell (Bluetooth still starting, or this app's own connection to the ring open or just
    /// ended), the line stays as it was; the link asks again once Bluetooth is on (`onBluetoothReady`),
    /// and `finish` asks again once the link can tell after a sync.
    private func refreshPairing() {
        guard !isDemo, connectingTo == nil else { return }
        guard pinStore.load() != nil, let link else {
            pairedToThisPhone = false
            return
        }
        if let paired = link.pinnedRingIsPairedToThisPhone { pairedToThisPhone = paired }
    }

    /// Ring tab > Settings > Setup check (#129): the check's lines, from what the app already holds and the
    /// database's integrity check. Reads no readings, sends nothing to the ring, starts no sync.
    func setupCheck(now: Date) async -> [SetupCheck.Line] {
        if !isDemo { openStoreIfNeeded() }
        var databaseOK: Bool?
        if !isSyncing, let store { databaseOK = await store.integrityOK() }
        let facts = SetupCheck.Facts(ringChosen: hasRing, problem: syncProblem, log: log, databaseOK: databaseOK,
                                     databaseOpened: store != nil, backupFolderChosen: backups.hasFolder,
                                     lastBackupAt: backups.lastBackupAt, recoveryCode: backups.codeForSetupCheck,
                                     loggingIsOn: loggingIsOn)
        return SetupCheck.lines(facts, now: now)
    }

    /// Opens the phone's ring database, also again later when an earlier try failed.
    private func openStoreIfNeeded() {
        guard store == nil, !DeleteAllRun.shared.blocksWork else { return }
        do {
            store = try PhoneRingStore.open()
            if syncProblem == .cannotOpenData || syncProblem == .dataFromNewerVersion { syncProblem = nil }
        } catch is RingSchemaError {
            // An older build installed over a newer one: this build wrote no row, and every row the newer one committed is kept (SQLite may still recover a journal or fold a -wal into the file).
            syncProblem = .dataFromNewerVersion
        } catch {
            syncProblem = .cannotOpenData
        }
    }

    private func makeLink() -> PhoneLink {
        if let link { return link }
        let made = PhoneLink(pinStore: trialPins)
        made.onRingConnected = {
            Task { @MainActor in RingSyncModel.shared.ringCameIntoRange() }
        }
        made.onBluetoothReady = {
            Task { @MainActor in
                RingSyncModel.shared.recheckBluetooth()
                RingSyncModel.shared.refreshPairing()
            }
        }
        // Turned off or refused only after a search or a sync had ended.
        made.onBluetoothUnavailable = {
            Task { @MainActor in RingSyncModel.shared.recheckBluetooth() }
        }
        link = made
        return made
    }

    /// The app came to the front: refresh, and sync if the rules say so (`SmartWakeSync.openSync`, on top
    /// of `AutoSyncPolicy.openSync`): the whole sync when one is due, last night is missing after the wake
    /// time, last night is due to be read again (the morning's read may have come before the night was
    /// over), or once a morning from 04:00 to the wake time while no night is stored for today; otherwise,
    /// when today's steps are more than 30 minutes old (at any hour, so opening the app shows today as it
    /// is now), a sync that reads the steps and nothing else, or by day, when the last whole sync is 3
    /// hours old or more, a whole sync in its place.
    func appBecameActive() {
        guard !DeleteAllRun.shared.blocksWork else { return }
        guard !isDemo else {
            // Sample mode syncs nothing; the Apple Health export reads the synthetic store, if there is one.
            HealthExportModel.shared.trigger(.appActive)
            return
        }
        start()
        recheckNotifications()
        recheckBluetooth()   // it can have been allowed in iPhone Settings meanwhile
        refreshWidgetClock(foreground: true)
        Task {
            await refreshPhoneSummary()
            refreshPairing()
            backgroundRefreshArmed = false
            syncAsOnOpening()
            // Apple Health: while the sync just started runs, the store is busy and this starts nothing; the
            // sync's end is a trigger of its own.
            HealthExportModel.shared.trigger(.appActive)
        }
    }

    // Remember the style at launch, including when the phone starts the app in the background.
    private var widgetClock = WidgetClock(ClockText.style)

    /// The app has sampled the phone clock on activation or on a later locale notification.
    func refreshWidgetClock(foreground: Bool) {
        guard !DeleteAllRun.shared.blocksWork, !isDemo else { return }
        let hidden = Self.widgetHidesReadings
        let change = widgetClock.now(ClockText.style, hidden: hidden)
        WidgetPublisher.update(foreground: foreground, hidden: hidden, clockReload: change.reload) { publishWidget() }
        if change.changed { objectWillChange.send() }
    }

    /// Opening the app's decision (`SmartWakeSync.openSync`): a whole sync, a steps read, or only the
    /// automatic sync planned again. Never while a sync runs, the chooser searches or a page holds the link.
    /// Also run when a page lets the ring go while the app is in front (`endExclusiveUse`): the same decision, but
    /// nobody opened the app, so the sync log says it came due by itself.
    private func syncAsOnOpening(trigger: SyncTrigger = .appOpen) {
        let open: OpenSync = pinStore.load() != nil && syncTask == nil && !isFinding && !exclusiveLinkUse
            ? SmartWakeSync.openSync(policy: policy, log: log, now: Date(), night: night) : .noSync
        switch open {
        case .sync: runSync(userActive: true, onOpening: true, trigger: trigger)
        case .stepsOnly: runSync(stepsOnly: true, trigger: trigger)
        case .noSync: planAutomaticSync()
        }
    }

    /// The background refresh (BGAppRefreshTask): arm the pending connect if a sync is due, and ask for
    /// the next refresh. After a launch for the refresh it first waits for the start (the summary read)
    /// and, up to 5 s, for Bluetooth to be known, then lets the link's queue run what was asked, so the
    /// pending connect reaches the system before iOS suspends the app again. It does not wait for the
    /// notification plans: one of them can be waiting for the person to answer the permission prompt, and
    /// they finish the next time the app runs.
    func backgroundRefresh() async {
        start()
        await startTask?.value
        if let link {
            await link.waitForBackgroundReady(timeout: .seconds(5))
        }
        guard !Task.isCancelled else { return }
        backgroundRefreshArmed = true
        refreshPairing()
        planAutomaticSync()
        if let link {
            await link.flushQueue()
        }
    }

    // MARK: first start and wake time

    /// "Yes, set up my ring", in the first setup or from Today: the ring's screen, from its beginning. Nothing is searched for
    /// until "Look for my ring", so the Bluetooth question comes only after the screen has said why. No Mac folder is asked
    /// for, so a phone set up for someone else never sees the Mac's backups.
    func startWithRing() {
        if setupStep == .tour { noteFeaturesSeen() }   // its last page: not again after the ring
        clearRingList()
        setSetupStep(.ring)
    }

    /// "I've used Raavu before": the history from a backup first, then the ring.
    func startWithBackup() {
        clearRingList()
        setSetupStep(.restore)
    }

    /// "Not yet, show me the app": the example morning. Setup stays unfinished.
    func showExample() { setSetupStep(.example) }

    /// Back to "Do you have a ring?", or to the tabs for someone who came from Today.
    func backToQuestion() {
        clearRingList()
        setSetupStep(nil)
    }

    /// "Keep the saved ring": closes the list that "Choose another ring" opened.
    func keepSavedRing() {
        guard hasRing, !isFinding else { return }
        clearRingList()
    }

    private func clearRingList() {
        search.leave()
        candidates = []
        searched = false
        choiceMessage = nil
    }

    /// On from the ring's screen or the example, also with "Do this later": the feature tour, once, then the tabs. A first
    /// sync that still runs goes on.
    func leaveSetup() {
        clearRingList()   // the Ring tab begins without the rings of this search
        if tourSeen { finishSetup() } else { setSetupStep(.tour) }
    }

    /// The end of the tour, or "Skip": the tabs, from now on.
    func finishSetup() {
        startedWithRing = true
        if !isDemo { defaults.set(true, forKey: Key.startedWithRing) }
        // Only after the tour: someone who had it before may still have an update's news waiting on Today.
        if setupStep == .tour { noteFeaturesSeen() }
        setSetupStep(nil)
    }

    /// Next and Back in the tour. Kept, so a tour that is interrupted goes on at its page.
    func turnTour(to page: Int) {
        tourPage = FeatureTour.page(stored: page)
        if !isDemo { defaults.set(tourPage, forKey: Key.tourPage) }
    }

    /// Whether the tour or "New in Raavu" was shown on this phone.
    var tourSeen: Bool { !isDemo && defaults.object(forKey: Key.seenFeatures) != nil }

    /// What an update brought and this person hasn't been shown yet ("New in Raavu").
    var newFeatures: [Feature] {
        isDemo || DeleteAllRun.shared.blocksWork ? [] : FeatureTour.unseen(seen: defaults.stringArray(forKey: Key.seenFeatures))
    }

    func noteFeaturesSeen() {
        guard !isDemo, !DeleteAllRun.shared.blocksWork else { return }
        defaults.set(FeatureTour.noted(seen: defaults.stringArray(forKey: Key.seenFeatures)), forKey: Key.seenFeatures)
    }

    private func setSetupStep(_ step: FirstSetup.Step?) {
        setupStep = step
        tourPage = 0
        guard !isDemo else { return }
        defaults.set(step?.rawValue, forKey: Key.setupStep)
        defaults.removeObject(forKey: Key.tourPage)
    }

    /// What is known about the first sync (`FirstSetup.FirstSync`), for the setup's screen of a saved ring.
    var firstSync: FirstSetup.FirstSync {
        if let demoFirstSync { return demoFirstSync }
        return FirstSetup.FirstSync(running: isSyncing, stepsOnly: syncIsStepsOnly, readInWhole: log.lastFullSync != nil,
                                    loggingIsOn: loggingIsOn, timeSent: timeSent)
    }
    private var demoFirstSync: FirstSetup.FirstSync?
    /// The sync that runs, or ran last, reads the steps only (opening the app between the automatic syncs).
    private var syncIsStepsOnly = false

    /// Whether a sync has sent the chosen ring its time (choosing another ring forgets it). The ring doesn't
    /// have to answer that, so it is never called confirmed.
    var timeSent: Bool { PhoneRingStore.clockPolicy().lastSetDay != nil }

    /// The person picked a wake time in Settings: the night hold, the morning sync and the reminder
    /// move with it at once.
    func setWakeMinute(_ minute: Int) {
        let chosen = AutoSyncPolicy.forWake(minute).wakeMinute
        guard chosen != wakeMinute else { return }
        wakeMinute = chosen
        guard !isDemo else { return }
        defaults.set(chosen, forKey: Key.wakeMinute)
        planAutomaticSync()
        publishWidget()
    }

    /// Ring tab > Settings > Your sleep need: nil for Automatic. Kept in the app's settings (not in sample mode) and handed
    /// to the store at once; the screens read the pages again so Sleep debt, the picture, Tonight's bedtime
    /// and the night moment use it.
    func setOwnSleepNeed(_ minutes: Int?) {
        let chosen = SleepBalance.ownNeed(minutes)
        guard chosen != ownSleepNeed else { return }
        ownSleepNeed = chosen
        store?.ownNeed.withLock { $0 = chosen }
        if !isDemo { defaults.set(chosen ?? 0, forKey: SleepBalanceWording.ownNeedKey) }
        phoneDataVersion += 1
    }

    /// The times the "Correct the sleep times" sheet offers for a day; nil without a night, or while a sync runs.
    func sleepTimeChoices(_ day: String) async -> SleepTimeChoices? {
        guard let store else { return nil }
        return try? await store.sleepTimeChoices(day)
    }

    /// Keeps the corrected times of a night (nil for the ring's own) and has the pages read again. False when it couldn't
    /// be kept: nothing changed then.
    func correctSleep(_ day: String, to correction: SleepCorrection?) async -> Bool {
        guard let store, (try? await store.correctSleep(day, to: correction)) != nil else { return false }
        await refreshPhoneSummary()   // the widget and the pages, as after a sync
        return true
    }

    /// The nights "Before you go to bed" looks back on; nil while a sync runs.
    func previewNights() async -> [PreviewNight]? {
        guard let store else { return nil }
        return try? await store.previewNights(now: Date())
    }

    // MARK: choosing the ring

    /// Choose my ring: never while a sync runs (its scan would take over the sync's search for the ring).
    /// The first time, iOS asks whether the app may use Bluetooth; the search waits for the answer.
    func findRing() {
        guard !isDemo, !isFinding, syncTask == nil, !exclusiveLinkUse else { return }
        guard !DeleteAllRun.shared.blocksWork else { return }
        let link = makeLink()
        armTimer?.cancel()
        link.cancelPendingConnect()
        isFinding = true
        candidates = []
        searched = false
        message = nil
        choiceMessage = nil
        let asked = search.begin()
        Task {
            do {
                let found = try await link.scanForCandidates(duration: .seconds(8))
                if search.isAwaited(asked) {
                    // Turned off while it ran: the rings from before can't be reached now, and "no ring" would be the wrong reason.
                    if bluetoothProblem == nil { showFound(found, pin: link.pinnedRing) } else { showNotSearched() }
                }
            } catch {
                if search.isAwaited(asked) { showNotSearched() }
            }
            isFinding = false
            refreshPairing()
            planAutomaticSync()
        }
    }

    private func showFound(_ found: [RingCandidate], pin: RingPin?) {
        candidates = found
        searched = true
        // Two or more listed rings that could be the chosen one: name them, never guess. Not while one of them can't
        // be tapped yet: the line above the list then says what to do.
        if let pin, case .several(let rings) = pin.match(in: found), !rings.contains(where: { mustBeAlone($0) }) {
            choiceMessage = RingWording.severalRingsMatch(rings.map(\.name))
        }
    }

    /// The search couldn't run or finish: Bluetooth was off, or Raavu may not use it.
    private func showNotSearched() {
        if syncProblem == .notFound { syncProblem = nil }   // that is why; one message about it is enough
        choiceMessage = RingWording.text(for: bluetoothProblem) ?? RingWording.searchStopped
    }

    /// The person tapped a ring: connects to it, and only once it has answered keeps it as their ring and
    /// starts the first sync over the same connection. Until then the ring chosen before stays, with all that
    /// is known about it; a ring that can't be reached leaves everything as it was and says so. A ring
    /// that can't be shown to be the ring chosen before is tried only with `confirmed`; without it the Ring
    /// tab asks first.
    func choose(_ candidate: RingCandidate, confirmed: Bool = false) {
        guard let link, !isFinding, syncTask == nil, !exclusiveLinkUse else { return }
        guard !DeleteAllRun.shared.blocksWork, !mustBeAlone(candidate) else { return }
        let nextPin: RingPin
        switch RingPin.choice(candidate, current: pinStore.load()) {
        case .pin(let pin): nextPin = pin
        case .confirm(let pin):
            guard confirmed else {
                confirming = candidate
                return
            }
            nextPin = pin
        case .cannotPin: return
        }
        confirming = nil
        message = nil
        choiceMessage = nil
        armTimer?.cancel()
        link.cancelPendingConnect()
        isFinding = true
        connectingTo = candidate
        // Leaving the app during the wait: iOS gives it a little longer, then the ring is let go.
        tryoutTimeID = UIApplication.shared.beginBackgroundTask(withName: "First connection") {
            MainActor.assumeIsolated { RingSyncModel.shared.tryoutTimeRanOut() }
        }
        tryoutTask = Task {
            let end = await RingTryout.choose(nextPin, link: link, pins: trialPins) {
                tryoutEnded()
                keep(candidate)
            }
            if end != .reached {
                tryoutEnded()
                choiceMessage = Self.tryoutMessage(end, bluetooth: bluetoothProblem, name: candidate.name, keeping: ringName)
                refreshPairing()
                planAutomaticSync()
            }
            endTryoutTime()   // the first sync has asked for its own by now
        }
    }

    private func tryoutEnded() {
        tryoutTask = nil
        isFinding = false
        connectingTo = nil
    }

    /// The tapped ring answered: it is now the chosen ring, and its first sync takes the open connection over.
    private func keep(_ candidate: RingCandidate) {
        let switchedRing = trialPins.triesAnotherRing() ?? (lastSync != nil || loggingIsOn != nil)
        // What was known about the ring before goes first: stopped halfway, the app only reads more than it needs.
        if switchedRing {
            resetDeviceSyncState()
        } else {
            // A first pin: a clock-set zone kept from before (0.5.2's Forget left it) may be another ring's.
            if pinStore.load() == nil {
                PhoneRingStore.forgetRingZone()
                PhoneRingStore.forgetClockSet()
            }
            log = PhoneSyncLog(lastGoodSync: log.lastGoodSync, lastFullSync: log.lastFullSync, stepsReadAt: log.stepsReadAt,
                               yesterdaysStepsReadAt: log.yesterdaysStepsReadAt, nightRereads: log.nightRereads,
                               nightTriedAt: log.nightTriedAt, nightEndBeforeReread: log.nightEndBeforeReread)
            saveLog()
        }
        trialPins.keep()
        pairedToThisPhone = false
        ringName = RingWording.candidateName(candidate.name)
        defaults.set(ringName, forKey: Key.ringName)
        candidates = []
        searched = false
        if syncProblem == .anotherRingPaired || syncProblem == .ringNotRecognised { syncProblem = nil }
        if !runSync(userActive: true, trigger: .manual) {
            link?.cancelConnectionNow()   // never leave the ring connected
            planAutomaticSync()
        }
        publishWidget()
    }

    /// Why the tapped ring was not kept.
    static func tryoutMessage(_ end: RingTryoutEnd, bluetooth: SyncProblem?, name: String?, keeping current: String?) -> String {
        let notConnected = RingWording.couldNotConnect(to: name, keeping: current)
        switch end {
        case .notReached(.bluetoothNotAllowed), .notReached(.bluetoothUnavailable): return RingWording.text(for: bluetooth) ?? notConnected
        case .reached, .notReached, .cancelled: return notConnected
        }
    }

    /// The background time for the first connection ran out: let the ring go before iOS suspends the app.
    private func tryoutTimeRanOut() {
        if let tryoutTask {
            tryoutTask.cancel()
            link?.cancelConnectionNow()
        }
        endTryoutTime()
    }

    private func endTryoutTime() {
        guard tryoutTimeID != .invalid else { return }
        UIApplication.shared.endBackgroundTask(tryoutTimeID)
        tryoutTimeID = .invalid
    }

    /// Resets what was kept about the ring itself (sync, battery, logging) when another ring is chosen. The readings in
    /// `ring.db` are untouched.
    private func resetDeviceSyncState() {
        log = PhoneSyncLog()
        saveLog()
        lastSync = nil
        batteryAfterFailure = nil
        stepsReadAt = nil
        loggingSummary = nil
        loggingIsOn = nil
        // A problem with the data on this phone (not with the ring) stays: the store is still not open.
        if syncProblem != .dataFromNewerVersion && syncProblem != .cannotOpenData { syncProblem = nil }
        defaults.removeObject(forKey: Key.lastSync)
        defaults.removeObject(forKey: Key.loggingSummary)
        defaults.removeObject(forKey: Key.loggingIsOn)
        defaults.removeObject(forKey: Key.loggingUnread)
        PhoneRingStore.forgetRingZone()
        PhoneRingStore.forgetClockSet()
        PhoneRingStore.restartBattery()
        phoneDataVersion += 1   // the battery card still shows the ring before
    }

    /// What is kept of the ring's settings, as the last sync that read them left it.
    private var loggingKnown: SettingsKnown {
        SettingsKnown(confirmed: loggingIsOn, unread: defaults.bool(forKey: Key.loggingUnread))
    }

    /// The person said no to the question before choosing a ring: the chosen ring stays.
    func cancelChoosing() {
        confirming = nil
    }

    /// Whether a listed ring is known to be the ring chosen before; nil when none was.
    func isChosenRing(_ candidate: RingCandidate) -> Bool? {
        pinStore.load().map { !RingPin.needsConfirmation(candidate, current: $0) }
    }

    /// Whether a listed ring can't be chosen yet: another one in the list reads the same, and neither is known to be
    /// the ring chosen before.
    func mustBeAlone(_ candidate: RingCandidate) -> Bool {
        guard isChosenRing(candidate) != true else { return false }
        return FirstSetup.mustBeAlone(candidate.name, among: candidates.filter { isChosenRing($0) != true }.map(\.name))
    }

    // MARK: deleting everything (DeleteAllRun)

    /// Something is reading or writing the phone's data or using the ring's link: a deletion waits.
    var busyForDeletion: Bool { busyForBackup || exclusiveLinkUse || backups.isSaving }

    /// The deletion was confirmed and its mark is set: stop every plan, let the ring go and close the database, then
    /// wait for the plans that were already running. Each looks at its cancellation or at `blocksWork` before it
    /// schedules or saves anything, so once this returns none of them can put a notification or a setting back.
    /// Nothing here writes a setting or a file.
    func closeForDeletion() async {
        armTimer?.cancel()
        link?.cancelPendingConnect()
        lastPhoneSnapshot = nil
        phoneSummary = nil
        store = nil
#if canImport(BackgroundTasks)
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: RingBackground.refreshTaskID)
#endif
        let running = [startTask, reminderPlan, weekPlan, dreamPlan, expiryPlan, driftTask]
        for task in running { task?.cancel() }
        for task in running { await task?.value }
    }

    var hasRing: Bool { isDemo ? ringName != nil : pinStore.load() != nil }

    // MARK: syncing

    /// "Sync now": always tries, whatever the automatic rules say. While a page holds the link (Ring nearby)
    /// it waits: the sync runs once the page has let the ring go (`endExclusiveUse`).
    func syncNow() {
        guard !isDemo else { return }
        start()
        guard !exclusiveLinkUse else {
            syncNowAsked = true
            return
        }
        runSync(userActive: true, trigger: .manual)
    }

    /// Starts "Sync now" and waits for the active sync task to complete (for pull-to-refresh). Awaiting an
    /// unstructured Task does not cancel the sync if the pull-to-refresh gesture is dismissed.
    func syncNowAndWait() async {
        syncNow()
        guard let task = syncTask else { return }
        await task.value
    }

    /// The SettingsProfile matching the user's current Ring tab logging preferences.
    var desiredLoggingProfile: SettingsProfile {
        PhoneRingStore.loggingProfile(for: loggingPrefs)
    }

    /// Saves updated sensor logging preferences (HR interval, SpO2, stress) and marks the ring as needing
    /// confirmation on the next sync or when the user taps "Apply settings to ring".
    func setLoggingPreferences(_ next: RingLoggingPreferences) {
        guard next != loggingPrefs else { return }
        loggingPrefs = next
        if let data = try? JSONEncoder().encode(next) {
            defaults.set(data, forKey: Key.loggingPrefs)
        }
        loggingIsOn = false
        defaults.set(false, forKey: Key.loggingIsOn)
    }

    /// "Turn on overnight logging" / "Apply settings to ring" (Ring tab): one sync that writes the ring's
    /// logging settings where they differ from `desiredLoggingProfile` and reads each one back.
    func turnOnLogging() {
        guard !isDemo else { return }
        start()
        if syncProblem == .dataFromNewerVersion {
            message = nil  // no sync can start until Raavu is updated; the problem line already says so
            return
        }
        guard !exclusiveLinkUse else {
            message = "Close Ring nearby first, then try again."
            return
        }
        if !runSync(userActive: true, profile: desiredLoggingProfile, trigger: .manual) {
            message = message ?? "Raavu couldn't start. Wait for the sync to finish, then try again."
        }
    }

    /// iOS completed the pending connect: the ring came into range. Either a sync takes the connection
    /// over, or the ring is let go at once and the automatic sync is planned again (the connection may
    /// come in the night hold, after the time it was armed for; the morning sync must not be lost).
    /// With the ring paired to this phone, iOS holds the link already, so this comes the moment the
    /// pending connect is armed; it is armed only while a sync is due, and `whenRingConnects` checks the
    /// rules again, so the phone still syncs at most once every 6 hours and never in the night hold.
    func ringCameIntoRange() {
        guard !exclusiveLinkUse else { return }  // a page holds the connection: never drop it here
        guard connectingTo == nil else { return }  // a tapped ring is being tried on this link
        guard syncTask == nil else { return }   // a sync is running and owns the connection
        openStoreIfNeeded()
        let trigger = Self.pendingConnectTrigger(backgroundRefreshArmed: backgroundRefreshArmed,
                                                 applicationState: UIApplication.shared.applicationState)
        backgroundRefreshArmed = false
        let canSync = !isDemo && store != nil && pinStore.load() != nil && !isFinding
        if case .sync = policy.whenRingConnects(log, now: Date(), canSync: canSync), runSync(trigger: trigger) { return }
        link?.cancelConnectionNow()              // never leave the ring connected
        planAutomaticSync()
    }

    /// What started a sync over the pending connect, for the sync log. Opening the app starts its own sync
    /// (`syncAsOnOpening`), so with the app in front it is a sync that came due by itself, also when a background
    /// refresh armed it: that one can end after the app was opened.
    static func pendingConnectTrigger(backgroundRefreshArmed: Bool,
                                      applicationState: UIApplication.State) -> SyncTrigger {
        let refreshed = backgroundRefreshArmed && applicationState != .active
        return refreshed || applicationState == .background ? .background : .automatic
    }

    /// Starts a sync. False, and nothing started, when one runs already, Choose my ring is searching, a page
    /// holds the link (Ring nearby), the phone's ring data can't be opened or no ring is chosen. `stepsOnly`
    /// (opening the app between the automatic syncs) reads today's steps, and yesterday's while they are not
    /// read on the current day, and nothing else: no battery, settings, heart rate, HRV or stress. A whole
    /// sync after the morning's full pull also reads last night again, until a read leaves the night as it
    /// was (`rereadsNight`). `userActive` (Sync now, opening the app) lets a whole sync read last night
    /// from 04:00 to the wake time too (`SmartWakeSync.shouldReadNight`). `onOpening` (opening the app)
    /// makes a whole sync that starts in those hours an early read, which does not count for the automatic
    /// syncs (`PhoneSyncLog.recording`, `openedEarly`).
    @discardableResult
    private func runSync(stepsOnly: Bool = false, userActive: Bool = false, onOpening: Bool = false,
                         profile: SettingsProfile? = nil, trigger: SyncTrigger) -> Bool {
        guard syncTask == nil, !isFinding, !exclusiveLinkUse else { return false }
        guard !DeleteAllRun.shared.blocksWork else { return false }
        openStoreIfNeeded()
        guard let store else {
            if syncProblem != .dataFromNewerVersion { syncProblem = .cannotOpenData }
            return false
        }
        guard pinStore.load() != nil else {
            syncProblem = .noRingChosen
            return false
        }
        armTimer?.cancel()
        let link = makeLink()
        let startedAt = Date()
        syncStartedAt = startedAt
        // An early read on opening the app: decided on the time the sync starts, like everything below.
        let openedEarly = onOpening && !stepsOnly && SmartWakeSync.isInEarlyWakeWindow(policy: policy, now: startedAt)
        // The same rule for Sync now, automatic syncs and syncs on opening the app; a steps-only sync
        // reads yesterday's steps by the same rule (`readsYesterdaysSteps`).
        let scope = policy.scope(log, now: startedAt)
        let engineScope: SyncScope = stepsOnly
            ? .steps(yesterday: policy.readsYesterdaysSteps(log, now: startedAt))
            : Self.syncScope(scope)
        // Overnight logging is on by default (the owner's choice, 2026-11-21): every whole sync passes the
        // logging profile until a sync has read the ring's settings and found them all as the profile wants,
        // and again once a read finds them changed or was cut short (`SettingsKnown`). The engine reads the settings first and writes only the
        // ones that differ, then reads each back (`SyncEngine.applyProfile`). Steps-only syncs never write.
        let writeProfile: SettingsProfile? = stepsOnly ? nil
            : (profile ?? loggingKnown.toPass(desiredLoggingProfile))
        let logging = loggingPrefs   // the choice can change while the sync runs
        syncIsStepsOnly = stepsOnly
        phoneDataIsWhole = false
        syncFraction = 0
        syncStageLabel = SyncStageKind.connecting.label
        syncProblem = nil
        searched = false   // from here on the sync's own result counts, not the search's
        message = nil
        syncTask = Task {
            // What the phone holds of last night right now, looked up for every whole sync just before it
            // decides. The model's own copy (`night`) can be old: the look after the last sync may not
            // have come back before iOS suspended the app, and after a relaunch in the background the
            // first look may not be back yet. When the look fails, the night is left alone (`.unknown`).
            let nightBefore: NightOnPhone = stepsOnly
                ? self.night : ((try? await store.night(now: startedAt)) ?? .unknown)
            // The copy follows the look. Opening the app decides with the copy, which its own read of
            // the summary renews first. When that read fails, the copy must not be older than this
            // look, or the app could ask for a whole sync for a night that this sync has just seen
            // needs no more reading: such a sync counts no try, so nothing else would stop the next
            // open from asking again.
            if !stepsOnly { self.night = nightBefore }
            // Last night again, by the same rule for every whole sync: only after today's full pull, until
            // a read leaves the stored night as it was; and from 04:00 to the wake time for a sync the
            // person started (`SmartWakeSync.shouldReadNight`). The night as the phone held it before this
            // sync is kept for `finish`, which must compare with what was there before, not after.
            let rereadNight = !stepsOnly && SmartWakeSync.shouldReadNight(
                policy: self.policy, log: self.log, now: startedAt, night: nightBefore, userActive: userActive
            )
            let result = await store.sync(link: link, scope: engineScope, rereadNight: rereadNight,
                                          profile: stepsOnly ? nil : writeProfile, trigger: trigger) { progress in
                Task { @MainActor in RingSyncModel.shared.show(progress) }
            }
            // Looked up once the sync has stored what it read, and before its line shows: a level it read itself counts.
            if result?.failure != nil { self.batteryAfterFailure = (try? await store.newestBattery()) ?? nil }
            self.finish(result, scope: scope, stepsOnly: stepsOnly, openedEarly: openedEarly, startedAt: startedAt,
                        nightBefore: nightBefore, rereadNight: rereadNight, logging: logging,
                        loggingAsked: profile != nil && !stepsOnly)
        }
        // A sync started in the background gets the extra time iOS allows; when it runs out, the sync
        // stops, keeps what it stored, and the ring is let go.
        backgroundTaskID = UIApplication.shared.beginBackgroundTask(withName: "Ring sync") {
            MainActor.assumeIsolated { RingSyncModel.shared.backgroundTimeRanOut() }
        }
        return true
    }

    /// The engine's scope for the policy's.
    static func syncScope(_ scope: PullScope) -> SyncScope {
        switch scope {
        case .full: return .full
        case .todayOnly: return .todayOnly
        case .todayAndYesterday: return .todayAndYesterday
        }
    }

    private func show(_ progress: SyncProgress) {
        if syncFraction != nil {
            syncFraction = progress.fractionComplete
            syncStageLabel = SyncStageKind.progressLabel(Self.stageKind(for: progress.stage),
                                                         done: progress.completedRequests,
                                                         of: progress.plannedRequests)
        }
        // The morning's full pull has stored today and last night: show them now, not when the older
        // days are in too (`PhoneRingStore.showStoredSoFar`). Only when today's steps came in whole, so
        // the steps shown and their "as of" time (this sync's start, as `finish` will record it) come from
        // the same read; the log itself is written only in `finish`.
        if progress.showsTodayEarly, let store, let startedAt = syncStartedAt {
            Task {
                guard await store.showStoredSoFar() else { return }
                self.stepsReadAt = startedAt
                await self.refreshPhoneSummary()
            }
        }
    }

    /// Maps the sync engine's current step to a calm display label for the progress bar and header.
    static func stageKind(for stage: SyncProgress.Stage) -> SyncStageKind {
        switch stage {
        case .connecting: return .connecting
        case .discovering: return .discovering
        case .disconnecting, .finished: return .updating
        case .request(let cmd):
            switch cmd {
            case .battery: return .battery
            case .activity: return .steps
            case .hrLog: return .heartRate
            case .hrv: return .hrv
            case .stress: return .stress
            case .settingsRead, .settingsWrite: return .settings
            case .setTime: return .clock
            case .v2(.sleep): return .sleep
            case .v2(.spo2): return .spo2
            case .v2(.temperature): return .temperature
            case .liveStart, .liveStop: return .updating
            }
        }
    }

    /// The background time ran out: stop the sync (it keeps what it stored) and let the ring go before
    /// the app is suspended. `cancelConnectionNow` returns only once the link has asked the system to drop
    /// the connection (or, when Bluetooth is not on, kept the request for when it is), so it happens before
    /// `endBackgroundTask`.
    private func backgroundTimeRanOut() {
        store?.running.cancel()
        syncTask?.cancel()
        link?.cancelConnectionNow()
        endBackgroundTask()
    }

    private func endBackgroundTask() {
        guard backgroundTaskID != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTaskID)
        backgroundTaskID = .invalid
    }

    /// `nightBefore` is what the phone held of last night when the sync started, and `rereadNight`
    /// whether the sync set out to read the night again (`runSync`). `openedEarly`: an early read on
    /// opening the app (`PhoneSyncLog.recording`). `logging`: the logging choice when the sync started.
    private func finish(_ result: SyncResult?, scope: PullScope, stepsOnly: Bool, openedEarly: Bool,
                        startedAt: Date, nightBefore: NightOnPhone, rereadNight: Bool,
                        logging: RingLoggingPreferences, loggingAsked: Bool) {
        // Background time of its own for the summary read below and the widget's entry it writes, begun while
        // the sync's own time is still held (the defer ends that one). It ends once the Task below is done.
        let grace = BackgroundGrace.begin("Ring summary")
        syncTask = nil
        syncFraction = nil
        syncStageLabel = nil
        syncStartedAt = nil
        defer { endBackgroundTask() }
        guard let result else {   // another sync was already running
            grace.end()
            return
        }
        let outcome: PhoneSyncLog.Outcome
        switch result.outcome {
        case .complete: outcome = .complete
        case .partial: outcome = .partial
        case .failed, .cancelled: outcome = .failed
        }
        let problem = Self.problem(for: result)?.atTheEnd(bluetooth: bluetoothProblem)
        let held = problem == .anotherRingPaired
        let full = !stepsOnly && scope == .full
        // A sync that set out to read the night and reached the ring counts as a try, whatever came of it. So
        // does an early read on opening the app, whatever it asked for (it is there for the night), so it
        // runs once a morning even when its own look at the night failed.
        let nightReply = PhoneSyncLog.NightReply(planned: full || rereadNight || openedEarly,
                                                 reachedRing: result.reachedRing, nightsRead: result.nightsRead)
        log = log.recording(outcome, full: full, startedAt: startedAt, heldBySystem: held,
                            stepsRead: result.todaysStepsRead, yesterdaysStepsRead: result.yesterdaysStepsRead,
                            stepsOnly: stepsOnly, openedEarly: openedEarly, night: nightReply,
                            nightEndBefore: nightBefore.end)
        stepsReadAt = log.stepsReadAt
        saveLog()
        // "Last synced" stays the last whole sync: a steps-only sync shows in the Activity card's "As of".
        if outcome != .failed && !stepsOnly {
            let rows = result.rows.values.reduce(0, +)
            let batteryPercent = result.battery?.percent ?? lastSync?.battery
            let batteryAt: Date? = result.battery != nil ? startedAt : (lastSync?.batteryAt ?? lastSync?.at)
            lastSync = LastSync(at: startedAt, battery: batteryPercent,
                                batteryAt: batteryPercent == nil ? nil : batteryAt, rows: rows)
            if let data = try? JSONEncoder().encode(lastSync) { defaults.set(data, forKey: Key.lastSync) }
        }
        syncProblem = problem
        // The logging settings the ring reported (after any writes the sync made).
        let loggingSent = PhoneRingStore.loggingProfile(for: logging)
        if !result.settings.isEmpty {
            var known = loggingKnown
            known.take(result.settings, for: loggingSent, wanted: desiredLoggingProfile)
            let isOn = known.confirmed == true
            // Cut short, a read says nothing new about the settings it didn't get to: their words stay as well.
            if !isOn || loggingSent.unconfirmed(by: result.settings).isEmpty {
                loggingSummary = result.settingsInWords
                defaults.set(loggingSummary, forKey: Key.loggingSummary)
            }
            loggingIsOn = isOn
            defaults.set(isOn, forKey: Key.loggingIsOn)
            defaults.set(known.unread, forKey: Key.loggingUnread)
        }
        if loggingAsked {
            if result.settings.isEmpty {
                message = RingWording.settingsNotRead(after: problem)
            } else if loggingSent.unconfirmed(by: result.settings).isEmpty {
                message = logging.appliedMessage
            } else {
                message = "The ring didn't confirm every setting. Keep the ring close to the phone and try again."
            }
        }
        Task {
            await refreshPhoneSummary()
            // Apple Health: only while the app is on screen and the phone unlocked (HealthExportModel).
            HealthExportModel.shared.trigger(.syncEnded)
            refreshPairing()
            planAutomaticSync()
            if !stepsOnly { backUpByItself(synced: outcome != .failed) }
            grace.end()
        }
        // The link tells whether iOS holds the ring only once `systemHoldDelay` has passed since this app
        // let the ring go (until then the pairing line stays as it was), and a sync that reached the ring
        // no longer waits that long before it returns: ask again once it has. It holds no background
        // time: in the background it runs when the app next runs, and coming to the front asks anyway.
        Task {
            guard let wait = link?.systemHoldDelay else { return }
            try? await Task.sleep(for: wait + .seconds(1))
            refreshPairing()
        }
    }

    /// Why a sync did not finish, in terms the person can act on. Nil when it did. The chosen ring paired
    /// to this phone is normal and never a problem; a hold the link reports means another ring is paired
    /// to this phone (it cannot see the Mac's connection); a ring the Mac holds is "not found".
    static func problem(for result: SyncResult) -> SyncProblem? {
        if result.systemHold { return .anotherRingPaired }
        guard let failure = result.failure else { return nil }
        switch failure {
        case .connect(.heldBySystem):
            return .anotherRingPaired
        case .connect(.ringNotRecognised):
            return .ringNotRecognised
        case .connect(.ringNotFound), .connect(.connectTimedOut), .connect(.connectFailed):
            return .notFound
        case .connect(.bluetoothNotAllowed):
            return .bluetoothNotAllowed
        case .connect(.bluetoothUnavailable):
            return .bluetoothOff
        case .connect(.noPinnedRing):
            return .noRingChosen
        case .incomplete, .ringDateChanged:
            return .partial
        case .alreadyRunning:
            return nil
        default:
            return .interrupted
        }
    }

    private func saveLog() {
        if let data = try? JSONEncoder().encode(log) { defaults.set(data, forKey: Key.log) }
    }

    // MARK: automatic sync

    /// Keeps the automatic parts in step with the log: the morning reminders, the Monday notifications,
    /// the next background refresh, and the pending connect (armed only while a sync is due, so a ring in
    /// range is never connected again and again).
    func planAutomaticSync() {
        guard !isDemo, !DeleteAllRun.shared.blocksWork else { return }
        ClockText.followPhone()   // a background run may write notifications before the app is next opened
        planReminders()
        planWeekReminders()
        planDreamNotices()
        planExpiryWarnings()
        scheduleBackgroundRefresh()
        armIfDue()
    }

    private func armIfDue() {
        armTimer?.cancel()
        armTimer = nil
        // Never arm what could not be used: without the database a connection would only be let go again.
        guard let link, store != nil, pinStore.load() != nil, syncTask == nil, !isFinding, !exclusiveLinkUse else { return }
        let now = Date()
        let next = policy.nextAutoSync(log, now: now)
        if next <= now {
            link.armPendingConnect()
            return
        }
        link.cancelPendingConnect()
        // While the app keeps running, arm it when the time comes. A suspended app relies on the
        // background refresh instead.
        let wait = next.timeIntervalSince(now) + 1
        armTimer = Task {
            try? await Task.sleep(for: .seconds(wait))
            guard !Task.isCancelled else { return }
            self.armIfDue()
        }
    }

    private func scheduleBackgroundRefresh() {
#if canImport(BackgroundTasks)
        guard pinStore.load() != nil else {
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: RingBackground.refreshTaskID)
            return
        }
        let request = BGAppRefreshTaskRequest(identifier: RingBackground.refreshTaskID)
        request.earliestBeginDate = policy.nextAutoSync(log, now: Date())
        try? BGTaskScheduler.shared.submit(request)
#endif
    }

    // MARK: the 08:30 reminder

    /// Turning the reminder on asks for notification permission (only then).
    func setReminders(_ on: Bool) {
        notificationProblem = nil
        guard !isDemo else {
            remindersOn = on
            return
        }
        guard on else {
            remindersOn = false
            defaults.set(false, forKey: Key.reminders)
            planReminders()
            return
        }
        Task {
            let granted = (try? await UNUserNotificationCenter.current()
                .requestAuthorization(options: [.alert, .sound])) ?? false
            guard !DeleteAllRun.shared.blocksWork else { return }
            remindersOn = granted
            defaults.set(granted, forKey: Key.reminders)
            if !granted {
                notificationProblem = SettingsLayout.notificationsOff
            }
            planReminders()
        }
    }

    /// Back in Raavu with "Notifications are off" on the Settings page: looks again without asking, and takes the
    /// line away when they are allowed now.
    private func recheckNotifications() {
        guard notificationProblem != nil else { return }
        Task {
            let status = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
            notificationProblem = SettingsLayout.notificationProblem(
                shown: notificationProblem, allowedNow: [.authorized, .provisional, .ephemeral].contains(status))
        }
    }

    /// Dated 08:30 reminders for the next 7 days, today's only while last night is not in. Renewed at
    /// every run and after every sync, so they keep coming even if the app is not opened for days.
    private func planReminders() {
        let center = UNUserNotificationCenter.current()
        let policy = self.policy
        let dates = remindersOn && pinStore.load() != nil
            ? policy.reminderDates(log, now: Date(), nightEnd: night.end) : []
        let previous = reminderPlan
        reminderPlan = Task {
            await previous?.value
            let ours = await center.pendingNotificationRequests().map(\.identifier)
                .filter { $0.hasPrefix(MorningReminder.idPrefix) }
            center.removePendingNotificationRequests(withIdentifiers: ours)
            for date in dates {
                guard !Task.isCancelled else { return }
                let content = UNMutableNotificationContent()
                content.title = MorningReminder.title
                content.body = MorningReminder.body
                content.sound = .default
                let when = policy.calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
                let request = UNNotificationRequest(identifier: policy.reminderID(date), content: content,
                                                    trigger: UNCalendarNotificationTrigger(dateMatching: when, repeats: false))
                try? await center.add(request)
            }
        }
    }

    // MARK: the Monday notification

    /// Turning the early-warning notice on asks for notification permission (only then), as the Monday
    /// notification does; with a no, the switch stays off and the section says where notifications are turned on.
    func setDriftNotice(_ on: Bool) {
        notificationProblem = nil
        guard !isDemo else {
            driftNoticeOn = on
            return
        }
        guard on else {
            driftNoticeOn = false
            defaults.set(false, forKey: Key.driftNotice)
            return
        }
        Task {
            let granted = (try? await UNUserNotificationCenter.current()
                .requestAuthorization(options: [.alert, .sound])) ?? false
            guard !DeleteAllRun.shared.blocksWork else { return }
            driftNoticeOn = granted
            defaults.set(granted, forKey: Key.driftNotice)
            if !granted {
                notificationProblem = SettingsLayout.notificationsOff
            }
        }
    }

    /// After a read of the phone's data: one notification when the nudge (`BodyDrift`) is on Today and
    /// `DriftNotice.shouldNotify` says so (switch on, a waking hour, once per run of nights). It requests immediate
    /// delivery and shows no numbers. Never in sample mode. One at a time (`DriftNotice.Sending`), and the day is
    /// saved only after iOS has taken the notice with notifications allowed, so a refused one (or one while
    /// notifications are off in Settings) is tried again at a later read.
    private func postDriftNoticeIfDue(_ snap: PhoneRingStore.Snapshot) {
        guard !isDemo, let today = WallMinute(instant: Date(), timeZone: .current) else { return }
        let day = today.ringDay.iso
        guard snap.summary?.day == day else { return }
        if DriftNotice.previousRunEnded(day: day, nights: snap.drift?.nights,
                                        lastNotifiedDay: defaults.string(forKey: Key.driftNotified)) {
            // Remember the observed break even if this run reaches the 14-night cap before a retry.
            defaults.removeObject(forKey: Key.driftNotified)
        }
        guard DriftNotice.shouldNotify(on: driftNoticeOn, day: day, nights: snap.drift?.nights,
                                       lastNotifiedDay: defaults.string(forKey: Key.driftNotified),
                                       minuteOfDay: today.minuteOfDay, wakeMinute: wakeMinute,
                                       snapshotDay: snap.summary?.day) else { return }
        guard driftSending.begin(day: day) else { return }
        let content = UNMutableNotificationContent()
        content.title = DriftNotice.title
        content.body = DriftNotice.body
        content.sound = .default
        content.categoryIdentifier = DriftNotice.category
        let request = UNNotificationRequest(identifier: DriftNotice.id(day: day), content: content, trigger: nil)
        driftTask = Task {
            let center = UNUserNotificationCenter.current()
            let status = await center.notificationSettings().authorizationStatus
            var added = false
            // Permission can return on another day, after quiet hours start, or after a new read.
            if driftNoticeOn, status == .authorized || status == .provisional, !isDemo, !Task.isCancelled,
               let now = WallMinute(instant: Date(), timeZone: .current),
               let latest = lastPhoneSnapshot, latest.summary?.day == day,
               DriftNotice.shouldNotify(on: driftNoticeOn, day: now.ringDay.iso, nights: latest.drift?.nights,
                                        lastNotifiedDay: defaults.string(forKey: Key.driftNotified),
                                        minuteOfDay: now.minuteOfDay, wakeMinute: wakeMinute, snapshotDay: day) {
                do {
                    try await center.add(request)
                    added = true
                } catch {
                    added = false
                }
            }
            if let sent = driftSending.finish(added: added), !Task.isCancelled {
                defaults.set(sent, forKey: Key.driftNotified)
            }
        }
    }

    /// Turning the Monday notification on asks for notification permission (only then), as the morning
    /// reminder does. When the answer is no, the switch stays off and the section says where notifications
    /// are turned on. After an earlier no, iOS does not ask again: the answer is no at once, with the same
    /// result.
    func setWeekReminder(_ on: Bool) {
        notificationProblem = nil
        guard !isDemo else {
            weekReminderOn = on
            return
        }
        guard on else {
            weekReminderOn = false
            defaults.set(false, forKey: Key.weekReminder)
            planWeekReminders()
            return
        }
        Task {
            let granted = (try? await UNUserNotificationCenter.current()
                .requestAuthorization(options: [.alert, .sound])) ?? false
            guard !DeleteAllRun.shared.blocksWork else { return }
            weekReminderOn = granted
            defaults.set(granted, forKey: Key.weekReminder)
            if !granted {
                notificationProblem = SettingsLayout.notificationsOff
            }
            planWeekReminders()
        }
    }

    /// Dated Monday notifications for the next 2 Mondays (`WeekReminder.dates`), while the switch is on, a
    /// ring is chosen and the phone holds ring data, leaving out the Monday of the last week the card
    /// showed. Renewed whenever `planAutomaticSync()` runs, when the card shows another week and when the
    /// switch changes. It removes only pending notifications whose identifier starts with "week-", so the
    /// morning reminders and the expiry warnings stay as they are. Each plan starts once the one before
    /// has finished, so the newest plan is the one that stays.
    private func planWeekReminders() {
        let center = UNUserNotificationCenter.current()
        let calendar = policy.calendar
        let dates = weekReminderOn && pinStore.load() != nil && phoneHasData
            ? WeekReminder.dates(now: Date(), wakeMinute: wakeMinute,
                                 seenWeekEnd: defaults.string(forKey: Key.weekSeen), calendar: calendar) : []
        let previous = weekPlan
        weekPlan = Task {
            await previous?.value
            let ours = await center.pendingNotificationRequests().map(\.identifier)
                .filter { $0.hasPrefix(WeekReminder.idPrefix) }
            center.removePendingNotificationRequests(withIdentifiers: ours)
            for date in dates {
                guard !Task.isCancelled else { return }
                let content = UNMutableNotificationContent()
                content.title = WeekReminder.title
                content.body = WeekReminder.body
                content.sound = .default
                content.categoryIdentifier = WeekReminder.category
                let when = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
                let request = UNNotificationRequest(identifier: WeekReminder.id(date, calendar: calendar), content: content,
                                                    trigger: UNCalendarNotificationTrigger(dateMatching: when, repeats: false))
                try? await center.add(request)
            }
        }
    }

    // MARK: the dream diary's notification

    /// Turning it on asks for notification permission (only then), as the Monday notification does.
    func setDreamNotice(_ on: Bool) {
        dreamNoticeRefused = false
        guard !isDemo else {
            dreamNoticeOn = on
            return
        }
        guard on else {
            dreamNoticeOn = false
            defaults.set(false, forKey: DreamDiary.noticeKey)
            planDreamNotices()
            return
        }
        Task {
            let granted = (try? await UNUserNotificationCenter.current()
                .requestAuthorization(options: [.alert, .sound])) ?? false
            guard !DeleteAllRun.shared.blocksWork else { return }
            dreamNoticeOn = granted
            defaults.set(granted, forKey: DreamDiary.noticeKey)
            dreamNoticeRefused = !granted
            planDreamNotices()
        }
    }

    /// The question at the wake-up time of the next days (`DreamNotice.dates`), while the diary and its notification
    /// are on, without the mornings that are answered. No sound, and passive: iOS lists it without lighting the
    /// screen. Renewed as the other notifications are, and after each change in the diary.
    func planDreamNotices() {
        guard !isDemo, !DeleteAllRun.shared.blocksWork else { return }
        let center = UNUserNotificationCenter.current()
        let calendar = policy.calendar
        let answered = DreamDiaryModel.answeredDays()
        let dates = dreamNoticeOn && defaults.bool(forKey: DreamDiary.enabledKey)
            ? DreamNotice.dates(now: Date(), wakeMinute: wakeMinute, done: answered, calendar: calendar) : []
        let today = DreamNotice.id(Date(), calendar: calendar)
        let previous = dreamPlan
        dreamPlan = Task {
            await previous?.value
            let ours = await center.pendingNotificationRequests().map(\.identifier)
                .filter { $0.hasPrefix(DreamNotice.idPrefix) }
            center.removePendingNotificationRequests(withIdentifiers: ours)
            if answered.contains(String(today.dropFirst(DreamNotice.idPrefix.count))) {
                center.removeDeliveredNotifications(withIdentifiers: [today])
            }
            for date in dates {
                guard !Task.isCancelled else { return }
                let content = UNMutableNotificationContent()
                content.title = DreamNotice.title
                content.body = DreamNotice.body
                content.interruptionLevel = .passive
                content.categoryIdentifier = DreamNotice.category
                let when = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
                let request = UNNotificationRequest(identifier: DreamNotice.id(date, calendar: calendar), content: content,
                                                    trigger: UNCalendarNotificationTrigger(dateMatching: when, repeats: false))
                try? await center.add(request)
            }
        }
    }

    // MARK: the app-expiry warnings

    /// When this install stops opening (free Apple ID: 7 days after install), or nil.
    private static let appExpiryDate: Date? = {
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
              let data = try? Data(contentsOf: url) else { return nil }
        return AppExpiry.expirationDate(profile: data)
    }()

    /// A notification the evening before the app stops opening, and one that morning. Asks for
    /// notification permission once if it was never asked, and only while the app is on screen (a plan
    /// made in the background leaves the question to the next open; the 08:30 reminder asks only when
    /// switched on); does nothing if the answer was no. Renewed with the reminders, so a reinstall moves
    /// them. Each plan waits for the one before, as the Monday notifications' plans do.
    private func planExpiryWarnings() {
        let calendar = policy.calendar
        let warnings = AppExpiry.warnings(expiration: Self.appExpiryDate, now: Date(), calendar: calendar)
        let center = UNUserNotificationCenter.current()
        let canPrompt = UIApplication.shared.applicationState == .active
        let previous = expiryPlan
        expiryPlan = Task {
            await previous?.value
            let ours = await center.pendingNotificationRequests().map(\.identifier)
                .filter { $0.hasPrefix(AppExpiry.warningIDPrefix) }
            center.removePendingNotificationRequests(withIdentifiers: ours)
            guard !warnings.isEmpty else { return }
            var status = await center.notificationSettings().authorizationStatus
            if status == .notDetermined && canPrompt && !Task.isCancelled {
                _ = try? await center.requestAuthorization(options: [.alert, .sound])
                status = await center.notificationSettings().authorizationStatus
            }
            guard status == .authorized || status == .provisional else { return }
            for w in warnings {
                guard !Task.isCancelled else { return }
                let content = UNMutableNotificationContent()
                content.title = w.title
                content.body = w.body
                content.sound = .default
                let when = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: w.date)
                let request = UNNotificationRequest(identifier: w.id, content: content,
                                                    trigger: UNCalendarNotificationTrigger(dateMatching: when, repeats: false))
                try? await center.add(request)
            }
        }
    }

    // MARK: the Today screen

    func refreshPhoneSummary() async {
        guard let store, !isDemo || demoDatabase else { return }
        // A read begun while a sync runs can end after it, still without the older days.
        let afterSync = syncFraction == nil
        guard let snap = try? await store.snapshot(now: Date(), lastSync: lastSync?.at, battery: lastSync?.battery) else {
            // The screens still read the data again (after a sync, the data has changed): the dashboard's
            // own read has its own retry and failure line, so Today never stays on the numbers from before.
            if afterSync, syncFraction == nil { phoneDataIsWhole = true }
            phoneDataVersion += 1
            return
        }
        // Read before a deletion began: nothing of it is kept again.
        guard !DeleteAllRun.shared.blocksWork else { return }
        phoneSummary = snap.summary
        phoneHasToday = snap.hasToday
        phoneHasData = snap.hasData || snap.summary != nil
        if !isDemo { defaults.set(phoneHasData, forKey: Key.phoneHasData) }
        night = snap.night
        // Never from the early look at today during the morning's full pull: the older days are not in
        // yet, so the drift could be judged on part of the history. The read when the sync ends decides.
        if !isSyncing { postDriftNoticeIfDue(snap) }
        if afterSync, syncFraction == nil { phoneDataIsWhole = true }
        lastPhoneSnapshot = snap
        phoneDataVersion += 1
        publishWidget()
    }

    // MARK: the home screen widget

    /// Writes the widget's entry (`WidgetPublisher`, only when something in it changed) from what the app
    /// already holds: the last summary read that worked, whether a ring is chosen, the wake time, the last
    /// syncs and when the app stops opening. Before any read worked since launch, the entry this install wrote
    /// keeps its days and night end (`WidgetSnapshot.make`). Never in sample mode.
    /// Called when Privacy mode or App lock is switched (Ring tab > Settings > Display), so the widget follows it at
    /// once (P2).
    func privacyModeChanged() { publishWidget() }

    private static var widgetHidesReadings: Bool {
        DisplayPreferences.widgetHidesReadings(
            privacyMode: UserDefaults.standard.bool(forKey: DisplayPreferences.privacyModeKey),
            appLock: UserDefaults.standard.bool(forKey: AppLockFlow.key))
    }

    /// Privacy mode or App lock is on but the widget's entry could neither be replaced nor removed
    /// (`WidgetWrite.widgetMayShowOldScores`): Settings shows a warning under the switch until a later
    /// publish confirms the hidden entry or the removal (P2).
    @Published private(set) var widgetMayShowOldScores = false

    private func publishWidget() {
        guard !isDemo else { return }
        guard !DeleteAllRun.shared.blocksWork else { return }
        let snap = lastPhoneSnapshot
        let hidden = Self.widgetHidesReadings
        let outcome = WidgetPublisher.publish(WidgetSnapshot.make(
            summary: snap?.summary, todayReadinessNights: snap?.todayReadinessNights, nightEnd: snap?.night.end,
            read: snap != nil, ringChosen: pinStore.load() != nil, wakeMinute: wakeMinute, lastSync: lastSync?.at,
            lastFullSync: log.lastFullSync, appExpires: Self.appExpiryDate, previous: WidgetPublisher.current(),
            now: Date(), calendar: .current,
            readingsHidden: hidden))
        widgetMayShowOldScores = hidden && WidgetWrite.widgetMayShowOldScores(outcome)
    }

    /// The phone's database, for the dashboard's reads (they run on the store's own actor).
    var dashboardStore: PhoneRingStore? { store }

    /// Whether last night is on the phone at `now` by the app's own rule (`AutoSyncPolicy.lastNightSynced`, as
    /// the widget and the morning reminder use it): the Daily tags card compares the night that ended today
    /// only then. A full pull in the night (after a day without one) or during a lie-in counts a night that
    /// is cut short; the card compares it as it is until a later sync reads it again. The card passes the
    /// moment its own clock reads, so its day and its nights never come from two different days.
    func lastNightIn(at now: Date) -> Bool {
        policy.lastNightSynced(log, now: now, nightEnd: night.end)
    }

    /// What Today shows: this phone's own data, or the page for nothing yet.
    var source: TodaySource { phoneHasData ? .ring : .none }

    /// Why the last sync did not finish: a card under the header of Today and of Trends, and a line in the
    /// Ring tab's settings. So a pull down that could not reach the ring says why on each of the three tabs.
    var syncProblemText: String? { RingWording.text(for: syncProblem, batteryIsLow: batteryIsLow) }

    /// Whether the line of a sync that stopped early says to charge the ring first. Worked out each time it shows: the reading ages.
    var batteryIsLow: Bool { BatteryStats.isLow(batteryAfterFailure, now: PhoneRingStore.wallNow()) }

    /// A sync runs, or a Sync now waits for a page to let the ring go.
    var isSyncing: Bool { syncFraction != nil || syncNowAsked }

    // MARK: the weekly summary

    /// Whether the summary of the week that ends on `weekEnd` may show (`WeekReview.isSettled`): a
    /// complete full pull after that day, a sync on the day after it that read the day before's steps in
    /// whole, or a week end on or after it already stored as ready. Once it is ready, its week end is
    /// stored (unless a later one already is), so a later sync that reads less cannot take it back.
    /// Sample mode counts as ready and stores nothing.
    func weekSettled(_ weekEnd: String) -> Bool {
        guard !isDemo else { return true }
        let stored = defaults.string(forKey: Key.weekSettled)
        let settled = WeekReview.isSettled(weekEnd: weekEnd, lastFullSync: log.lastFullSync,
                                           yesterdaysStepsReadAt: log.yesterdaysStepsReadAt,
                                           settledWeekEnd: stored, calendar: policy.calendar)
        if settled, !DeleteAllRun.shared.blocksWork, stored.map({ $0 < weekEnd }) ?? true {
            defaults.set(weekEnd, forKey: Key.weekSettled)
        }
        return settled
    }

    /// The card showed the summary of the week that ends on `weekEnd`: stores that week end, removes that
    /// week's Monday notification from Notification Center if it was already delivered, and plans the
    /// Monday notifications again without it. Sample mode stores nothing.
    func markWeekSeen(_ weekEnd: String) {
        guard !isDemo, !DeleteAllRun.shared.blocksWork, defaults.string(forKey: Key.weekSeen) != weekEnd else { return }
        defaults.set(weekEnd, forKey: Key.weekSeen)
        if let delivered = WeekReminder.id(weekEnd: weekEnd) {
            UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [delivered])
        }
        planWeekReminders()
    }

    // MARK: history from the Mac

    /// Imports the newest backup from the picked backups folder and shows what it added.
    func importFromMac(found: @escaping @MainActor (MacFolderFound) -> Void) {
        guard !isDemo, !isImporting, syncTask == nil, !DeleteAllRun.shared.blocksWork else { return }
        guard !Self.pretendsRings else {
            importSummary = ImportSummary(title: Self.pretendNote, lines: [])
            return
        }
        start()
        guard let store else {
            // The store did not open (a newer version's file, or it can't be read): say so, never nothing.
            importSummary = ImportSummary(title: RingWording.text(for: syncProblem) ?? RingWording.cannotOpenData, lines: [])
            return
        }
        guard let bookmark = defaults.data(forKey: SummaryModel.folderBookmarkKey) else {
            importSummary = ImportSummary(title: MacBackupCopy.noFolder, lines: [])
            return
        }
        isImporting = true
        importSummary = nil
        Task {
            // `isImporting` keeps syncs, saving and a second tap away while iOS asks.
            guard await DeviceOwner.confirm(AppLockWording.restoreReason) == .goAhead else {
                importSummary = ImportSummary(title: AppLockWording.notImported, lines: [])
                isImporting = false
                return
            }
            var imported = false
            let answer = await SummaryModel.runBlockingIO {
                MacBackupCopy.newest(bookmark: bookmark)
            }
            if let folder = answer.found { found(folder) }
            switch answer.copied {
            case .failure(let problem):
                importSummary = ImportSummary(title: problem.text, lines: [])
            case .success(let copy):
                do {
                    let report = try await store.importBackup(atPath: copy.path, now: Date())
                    importSummary = Self.summary(of: report, from: .macBackup)
                    imported = true
                } catch PhoneRingStore.StoreError.busy {
                    importSummary = ImportSummary(title: "A ring sync is running. Try again when it's done.", lines: [])
                } catch let error as HistoryImportError {
                    importSummary = ImportSummary(title: Self.text(for: error), lines: [])
                } catch {
                    importSummary = ImportSummary(title: "The import didn't work, and nothing was changed. Try again later.",
                                                  lines: [])
                }
                copy.remove()
            }
            isImporting = false
            await refreshPhoneSummary()
            if imported { HealthExportModel.shared.trigger(.importEnded) }
        }
    }

    // MARK: the phone's own backups

    enum RestoreResult {
        case done(ImportSummary)
        /// Why nothing, or not everything, was restored.
        case failed(String)
    }

    /// Restores history from the private copy of a phone backup at `path`, which `RestoreModel` made and looked into, using the
    /// same add-only, `withNoDeletes` import path as `importFromMac`. A locked copy is opened with the keys in this phone's
    /// keychain (`BackupKeychain.all()`) or the `typed` ones, a plain `.db.gz` / `.db` from before locking as it is.
    func restorePhoneBackup(atPath path: String, typed: [Data]) async -> RestoreResult {
        guard !isDemo, !DeleteAllRun.shared.blocksWork else { return .failed(PhoneBackupRestoreWording.restoreFailed) }
        guard !Self.pretendsRings else { return .failed(Self.pretendNote) }
        guard !isImporting, syncTask == nil, !backups.isSaving else { return .failed(PhoneBackupWording.problem(.busy)) }
        start()
        guard let store else { return .failed(RingWording.text(for: syncProblem) ?? RingWording.cannotOpenData) }
        isImporting = true
        restoreSummary = nil
        // `isImporting` keeps syncs, saving and a second tap away while iOS asks.
        guard await DeviceOwner.confirm(AppLockWording.restoreReason) == .goAhead else {
            isImporting = false
            return .failed(AppLockWording.notRestored)
        }
        let result: RestoreResult
        do {
            let keys = BackupKeychain.all() + typed
            backups.noteRestore()
            let report = try await store.importPhoneBackup(atPath: path, keys: keys, sealer: AESGCMBackupSealer(), now: Date())
            let summary = Self.summary(of: report, from: .phoneBackup, entries: await restoreEntries(report.files, in: store))
            restoreSummary = summary
            result = .done(summary)
        } catch PhoneRingStore.StoreError.busy {
            result = .failed(PhoneBackupWording.problem(.busy))
        } catch let error as BackupLockError {
            result = .failed(Self.restoreText(for: error))
        } catch let error as HistoryImportError {
            result = .failed(Self.restoreText(for: error))
        } catch {
            result = .failed(PhoneBackupRestoreWording.restoreFailed)
        }
        isImporting = false
        await refreshPhoneSummary()
        if case .done = result { HealthExportModel.shared.trigger(.importEnded) }
        return result
    }

    /// Adds the tags, check-ins, experiments and corrected sleep times of a backup, once its readings are in. The first three
    /// on the main thread, where the cards save theirs too, so that no tap falls between reading a file and writing it; the
    /// sleep times on the store's actor, for the same reason. Restoring the same backup again tries again what could not be
    /// saved.
    private func restoreEntries(_ files: [String: Data], in store: PhoneRingStore) async -> [SavedEntries.Restored] {
        guard !files.isEmpty else { return [] }
        var restored: [SavedEntries.Restored]
        if let folder = try? RingFolder.url() {
            restored = SavedEntries.restore(files, to: folder)
        } else {
            restored = SavedEntries.Kind.allCases.filter { files[$0.fileName] != nil }.map { .init(kind: $0, outcome: .notSaved) }
        }
        if let times = files[SleepTimes.fileName] {
            restored.append(.init(sleepTimes: await store.restoreSleepTimes(times)))
        }
        entriesChanged()
        return restored
    }

    func entriesChanged() { entriesVersion += 1 }

    static func restoreText(for error: BackupLockError) -> String {
        switch error {
        case .wrongKey: return PhoneBackupRestoreWording.noKey
        case .newerVersion: return PhoneBackupRestoreWording.newerVersion
        case .damaged, .notLocked: return PhoneBackupRestoreWording.damaged
        case .badKey: return PhoneBackupRestoreWording.restoreFailed
        }
    }

    static func restoreText(for error: HistoryImportError) -> String {
        switch error {
        case .notSQLite, .notRingDatabase: return PhoneBackupRestoreWording.notABackup
        case .damaged: return PhoneBackupRestoreWording.damaged
        case .tooLarge: return PhoneBackupRestoreWording.tooLarge
        case .cannotRead: return PhoneBackupRestoreWording.copyFailed
        case .sameDatabase: return text(for: error)
        case .newerFormat: return PhoneBackupRestoreWording.newerVersion
        }
    }

    /// Whether a sync, Choose my ring or the Mac import is running, so Back up now waits.
    var busyForBackup: Bool { syncTask != nil || isSyncing || isImporting || isFinding }

    /// The person picked a folder for this phone's backups (Ring tab > Settings > Your backups). The first backup
    /// after the folder check reads the store, whether the phone has data and whether a sync runs as they
    /// are then.
    func chooseBackupFolder(_ url: URL) {
        guard !isDemo, !DeleteAllRun.shared.blocksWork else { return }
        guard !Self.pretendsRings else {
            restoreSummary = ImportSummary(title: Self.pretendNote, lines: [])
            return
        }
        start()
        backups.chooseFolder(url) { [weak self] in
            (store: self?.store, hasData: self?.phoneHasData ?? false, busy: self?.busyForBackup ?? true,
             unavailable: self?.backupUnavailableLine)
        }
    }

    /// After a restore from an earlier install's folder, the person goes on saving there (`PhoneBackupModel.goOn`).
    func goOnSaving(in folder: PickedBackupFolder, seen marker: PhoneBackupFolder.MarkerRead,
                    after opened: PhoneBackupSearch.Opened) async -> String? {
        guard !isDemo, !DeleteAllRun.shared.blocksWork else { return nil }
        return await backups.goOn(in: folder, seen: marker, after: opened) {
            (store: store, hasData: phoneHasData, busy: busyForBackup, unavailable: backupUnavailableLine)
        }
    }

    /// Back up now (Ring tab > Settings > Your backups). Never starts a sync and never asks the ring for anything.
    func backUpNow() {
        guard !isDemo, !DeleteAllRun.shared.blocksWork else { return }
        guard !Self.pretendsRings else {
            restoreSummary = ImportSummary(title: Self.pretendNote, lines: [])
            return
        }
        start()
        backups.backUpNow(store: store, hasData: phoneHasData, busy: busyForBackup, unavailable: backupUnavailableLine)
    }

    /// A recovery code was saved, or its key brought back: a copy that it opens comes right after, once one that is being saved
    /// now is done. When that can't be, Your backups says so, and with "Back up once a day" on the next sync tries again.
    func backUpForCode() {
        Task {
            await backups.whenSaved()
            if backups.needsCopyForCode { backUpNow() }
        }
    }

    /// At the end of a sync that was to read more than the steps: once a day, only with the app on the screen
    /// (`PhoneBackupPolicy.byItself`). `synced`: whether it didn't fail.
    private func backUpByItself(synced: Bool) {
        guard !isDemo, !DeleteAllRun.shared.blocksWork, !Self.pretendsRings else { return }
        backups.backUpByItself(store: store, synced: synced, hasData: phoneHasData, busy: busyForBackup)
    }

    /// Why a backup can't run now, when the history isn't open; nil when it is.
    private var backupUnavailableLine: String? {
        store == nil ? StoreAvailability.backupBlockedLine(syncProblem) : nil
    }

    /// The size of the phone's database now, for the alert before the folder picker (0 when unknown).
    func databaseBytes() async -> Int64 {
        await store?.databaseBytes() ?? 0
    }

    static func summary(of report: HistoryImportReport, from source: HistoryImportWording.Source,
                        entries: [SavedEntries.Restored] = []) -> ImportSummary {
        if report.alreadyImported {
            return ImportSummary(title: HistoryImportWording.title(added: "0", alreadyImported: true, from: source, entries: entries),
                                 lines: entries.map(\.line))
        }
        let added = Wording.steps(report.rowsAdded) ?? "\(report.rowsAdded)"
        var lines: [String] = []
        for (table, label) in [("samples", "Readings"), ("sleep_sessions", "Nights"), ("raw_packets", "Raw ring data"),
                               ("sync_runs", "Syncs"), ("battery_log", "Battery readings")] {
            guard let c = report.tables[table], c.source > 0 else { continue }
            var line = "\(label): \(Wording.steps(c.added) ?? "0") new, \(Wording.steps(c.present) ?? "0") already here"
            if c.conflicts > 0 { line += ", \(Wording.steps(c.conflicts) ?? "0") kept as they are on this phone" }
            lines.append(line)
        }
        return ImportSummary(title: HistoryImportWording.title(added: added, alreadyImported: false, from: source),
                             lines: lines + entries.map(\.line))
    }

    static func text(for error: HistoryImportError) -> String {
        switch error {
        case .notSQLite, .notRingDatabase:
            return "That file isn't a ring backup from your Mac. Nothing was changed."
        case .damaged:
            return "The newest backup didn't pass its check. Nothing was changed. Tomorrow's backup will be tried."
        case .tooLarge:
            return PhoneBackupRestoreWording.tooLarge
        case .cannotRead:
            return MacBackupCopy.notCopied
        case .sameDatabase:
            return "That is this phone's own data. Nothing was changed."
        case .newerFormat:
            return PhoneBackupRestoreWording.newerVersion
        }
    }

    // MARK: Ring nearby: the "connected now" line and the link held by a page

    /// Ring nearby's "connected now" line (`NearbyRange.decide`): whether Raavu may use Bluetooth,
    /// whether it is on, and whether iOS holds the chosen ring now. It only asks iOS's own state and makes
    /// no connection. It never makes the link: before there is one (no ring chosen yet, or sample mode) it
    /// says "not known" (or "not allowed"), because making the link just to ask could bring up iOS's
    /// Bluetooth question, which the app asks only when the person chooses a ring.
    func nearbyRange() -> NearbyRange {
        // While a tapped ring is tried, the link looks for that one: nothing is known about the chosen ring.
        if connectingTo != nil { return .unknown }
        return NearbyRange.decide(notAllowed: PhoneLink.bluetoothNotAllowed, poweredOn: link?.bluetoothIsPoweredOn,
                                  paired: link?.pinnedRingIsPairedToThisPhone)
    }

    /// A page's run has let the ring go: the link is free again. The only place that sets
    /// `exclusiveLinkUse` back to false, called only at the end of `startNearby`, after the run's
    /// `disconnect()` has returned (the background-time handler leaves the switch alone). It does nothing
    /// when the switch is false already, so what follows can never run twice. Then the first that applies:
    /// a Sync now asked for meanwhile; with the app in front, what opening the app would do; otherwise the
    /// automatic sync planned again (the session cancelled the arm timer and the pending connect).
    private func endExclusiveUse() {
        guard exclusiveLinkUse else { return }
        exclusiveLinkUse = false
        if syncNowAsked {
            syncNowAsked = false
            if !runSync(userActive: true, trigger: .manual) { planAutomaticSync() }
        } else if UIApplication.shared.applicationState == .active {
            syncAsOnOpening(trigger: .automatic)
        } else {
            planAutomaticSync()
        }
    }

    // MARK: - Ring nearby, the meter
    //
    // Everything from here to "End of Ring nearby, the meter" runs a Ring nearby session (RingNearbyPage.swift):
    // the held-link connect and the signal reads of RingSync's `NearbyCheckRun`, shown through
    // RingDiaryCore's `NearbyMeter`. Its one helper type, `NearbyReadingNumbers`, sits in a block with the
    // same marks at the end of this file (a type of its own, outside the main actor).

    /// The running session's run, or nil while none runs.
    @Published private(set) var nearbyRun: NearbyCheckRun? = nil
    /// What the page shows during a session: the word, the bar and the events (`NearbyMeter`), fed here with
    /// each reading in order, never by the page. A new one at each session.
    @Published private(set) var nearbyMeter = NearbyMeter()
    /// When the running session started (the tap), for the page's "2:41 left" only. The run keeps its own
    /// time; this one decides nothing.
    @Published private(set) var nearbyStartedAt: Date? = nil
    /// How the last session since the page opened ended, for the page's result line and Look again. A tap
    /// that started no session leaves it as it was: the page says why from the state it shows.
    @Published private(set) var lastNearbyEnd: NearbyEnd? = nil
    /// The task that runs `nearbyRun`, kept so that a stop ends the run's waits at once.
    private var nearbyTask: Task<NearbyCheckResult, Never>?
    /// The background time asked for while a session runs, only so the let-go can finish. Kept apart from a
    /// sync's `backgroundTaskID`.
    private var nearbyBackgroundTaskID: UIBackgroundTaskIdentifier = .invalid
    /// Today's day and how many sessions started on it ("day", "count"), for the daily limit.
    private static let nearbySessionsKey = "nearby.sessions"

    /// The line under a disabled Start looking, or nil when a session may start (`NearbyWording.refusal`),
    /// for the "connected now" state the page last saw.
    func nearbyRefusal(range: NearbyRange) -> String? {
        NearbyWording.refusal(sampleMode: isDemo, syncRunning: syncTask != nil, choosingRing: isFinding,
                              sessionsLeft: nearbySessionsLeft(), range: range)
    }

    /// Runs one Ring nearby session, from the tap on Start looking or Look again: connects only through the
    /// link iOS holds with the chosen ring, reads its signal strength about once a second for up to 3 minutes
    /// and lets the ring go (RingSync's `NearbyCheckRun`). No command is sent to the ring. Nil, and nothing
    /// started, while a sync, the chooser or another page holds the link, in sample mode, with no
    /// ring chosen, when iOS does not hold the ring now, when the app is not in front, or after 10 sessions
    /// today; a tap that starts nothing changes nothing here (the page asks the "connected now" line again
    /// and says why). The screen stays awake only while the session runs.
    func startNearby() async -> NearbyEnd? {
        guard NearbyPolicy.mayStart(syncRunning: syncTask != nil, choosingRing: isFinding, linkHeld: exclusiveLinkUse),
              !isDemo, !DeleteAllRun.shared.blocksWork, pinStore.load() != nil, nearbyRange() == .inRange, nearbySessionsLeft() > 0,
              UIApplication.shared.applicationState == .active else { return nil }
        // The page holds the link from here until its run has let the ring go.
        exclusiveLinkUse = true
        countNearbySession()
        armTimer?.cancel()
        armTimer = nil
        let link = makeLink()
        link.cancelPendingConnect()
        nearbyBackgroundTaskID = UIApplication.shared.beginBackgroundTask(withName: "Ring nearby") {
            MainActor.assumeIsolated { RingSyncModel.shared.nearbyBackgroundTimeRanOut() }
        }
        UIApplication.shared.isIdleTimerDisabled = true
        nearbyMeter = NearbyMeter()
        lastNearbyEnd = nil
        nearbyStartedAt = Date()
        // The readings reach the main actor in order through one stream, each with the next number; one
        // loop here feeds the meter.
        let (readings, feed) = AsyncStream.makeStream(of: NearbyReading.self)
        let numbers = NearbyReadingNumbers()
        let run = NearbyCheckRun(link: link) { dBm, at in
            feed.yield(NearbyReading(sequence: numbers.next(), dBm: dBm, at: at))
        }
        nearbyRun = run
        let shown = Task {
            for await reading in readings { self.nearbyMeter.take(reading) }
        }
        let task = Task { await run.run() }
        nearbyTask = task
        let result = await task.value
        // The run has ended and let the ring go: the last reading is shown before the end line.
        feed.finish()
        await shown.value
        nearbyTask = nil
        nearbyRun = nil
        nearbyStartedAt = nil
        UIApplication.shared.isIdleTimerDisabled = false
        endNearbyBackgroundTask()
        let end = Self.nearbyEnd(for: result.end)
        lastNearbyEnd = end
        // The run's disconnect() has returned: the link is given back here, and only here.
        endExclusiveUse()
        return end
    }

    /// Stops the running session, if any: sets the run's stop flag and cancels the task that runs it, so the
    /// link's waits end at once. The session's own end then lets the ring go and frees the link.
    func cancelNearby() {
        nearbyRun?.cancel()
        nearbyTask?.cancel()
    }

    /// The page shows no earlier result when it opens again.
    func forgetLastNearbyEnd() {
        guard nearbyRun == nil else { return }
        lastNearbyEnd = nil
    }

    /// The background time ran out during a session: stop it and drop the connection before the app is
    /// suspended (as `backgroundTimeRanOut` does for a sync), let the screen sleep and end the background
    /// task. It leaves `exclusiveLinkUse` alone on purpose: the run has not let the ring go yet (its
    /// `disconnect()` comes after this, when the app next runs if it is suspended now). Freed here, a sync, a
    /// pending connect, the chooser or a new session could start while the run still holds the peripheral,
    /// and the run's late let-go would cancel what they started. `startNearby`'s own end frees the link once
    /// the run has returned.
    private func nearbyBackgroundTimeRanOut() {
        nearbyRun?.cancel()
        nearbyTask?.cancel()
        link?.cancelConnectionNow()
        UIApplication.shared.isIdleTimerDisabled = false
        endNearbyBackgroundTask()
    }

    private func endNearbyBackgroundTask() {
        guard nearbyBackgroundTaskID != .invalid else { return }
        UIApplication.shared.endBackgroundTask(nearbyBackgroundTaskID)
        nearbyBackgroundTaskID = .invalid
    }

    /// The run's ending in the page's terms. A connect that failed because Bluetooth is off ends with the
    /// error `waitForPoweredOn` gives for a powered-off state, `.bluetoothUnavailable("Bluetooth is off")`;
    /// any other failed connect is "couldn't reach".
    static func nearbyEnd(for end: NearbyCheckEnd) -> NearbyEnd {
        switch end {
        case .timeUp: return .timeUp
        case .notHeld: return .notHeld
        case .notReached(.bluetoothNotAllowed): return .bluetoothNotAllowed
        case .notReached(.bluetoothUnavailable("Bluetooth is off")): return .bluetoothOff
        case .notReached: return .notReached
        case .linkDropped: return .linkDropped
        case .signalUnreadable: return .signalUnreadable
        case .cancelled: return .cancelled
        case .alreadyRunning: return .alreadyRunning
        }
    }

    /// Sessions that may still start today (`NearbyPolicy.sessionsLeft`), from the day and count kept in the
    /// app's settings storage. Today is the phone's local calendar day, "2026-11-19".
    private func nearbySessionsLeft() -> Int {
        NearbyPolicy.sessionsLeft(stored: storedNearbySessions(), today: Self.nearbyToday())
    }

    /// Counts a session for today, at the tap.
    private func countNearbySession() {
        let today = Self.nearbyToday()
        let stored = storedNearbySessions()
        let count = stored?.day == today ? max(0, stored?.count ?? 0) + 1 : 1
        defaults.set(["day": today, "count": count] as [String: Any], forKey: Self.nearbySessionsKey)
    }

    private func storedNearbySessions() -> (day: String, count: Int)? {
        guard let saved = defaults.dictionary(forKey: Self.nearbySessionsKey),
              let day = saved["day"] as? String, let count = saved["count"] as? Int else { return nil }
        return (day, count)
    }

    /// The phone's local calendar day, as the app writes days elsewhere (`WallClock.isoMinute`'s first ten
    /// characters).
    private static func nearbyToday() -> String {
        String(WallClock.isoMinute(Date()).prefix(10))
    }

    // MARK: End of Ring nearby, the meter

    // MARK: sample mode

#if DEBUG && targetEnvironment(simulator)
    /// Made-up values for the screenshots job: a sample ring, a sync at 07:42, an import's counts.
    /// With RING_DIARY_DEMO_DB the phone reads that synthetic database (tools/make_screenshot_data.py)
    /// like its own, so every dashboard card has data. Without it, RING_DIARY_DEMO_SCREEN=ring shows the sample summary as the phone's own.
    /// RING_DIARY_DEMO_SCREEN=widget-file also writes the widget's example entry.
    private func loadDemo(path: String, screen: String?) {
        let calendar = Calendar.current
        // A real widget on the Simulator's Home Screen: the made-up example entry, written once into the
        // keychain. The real widget can read it only in a build signed with a team (an unsigned build's widget
        // has no keychain group); the widget pages draw every face in any build. The only write of the widget's
        // entry outside `publishWidget`.
        if screen == "widget-file" {
            WidgetPublisher.publish(WidgetSnapshot.example(now: Date(), calendar: calendar))
        }
        // The afternoon and evening pictures of Today's four moments have a later sample sync, so their
        // steps are the afternoon's and the evening's (tools/ios_screenshots.sh makes their data with the
        // same --sync times).
        let clock: (hour: Int, minute: Int) = screen == "moment-day" ? (14, 2) : screen == "moment-evening" ? (20, 18) : (7, 42)
        let at = calendar.date(bySettingHour: clock.hour, minute: clock.minute, second: 0, of: Date()) ?? Date()
        ringName = "Sample ring"
        pairedToThisPhone = true
        // The evening picture: a 06:30 wake-up for this launch only (never saved), so the sample's
        // 7 h 28 m sleep need gives "Tonight 23:00 – 06:30" and not a bedtime at midnight.
        if screen == "moment-evening" { wakeMinute = 6 * 60 + 30 }
        // 100%: the sample database's battery log at 07:42 (tools/make_screenshot_data.py,
        // LATEST_BATTERY), so the footer and Settings agree with the battery card. A 3-digit level with
        // a fast drain: the screenshots show it on one line and with no "Charge soon".
        lastSync = LastSync(at: at, battery: 100, rows: 1_234)
        // Today's steps as of the sample sync: the Activity card says "As of 07:42" and shades 07:42 to
        // the sample "now" (08:15; 10:15 for the activity-today screenshot) as not synced yet.
        stepsReadAt = at
        remindersOn = true
        importSummary = ImportSummary(title: "Added 18,240 readings from your Mac's backup.",
                                      lines: ["Readings: 17,904 new, 0 already here",
                                              "Nights: 28 new, 0 already here",
                                              "Raw ring data: 296 new, 0 already here"])
        if let db = ProcessInfo.processInfo.environment["RING_DIARY_DEMO_DB"], !db.isEmpty,
           let sample = try? PhoneRingStore.openSample(atPath: db) {
            store = sample
            demoDatabase = true
            Task { await refreshPhoneSummary() }
            return
        }
        if screen == "ring", let data = FileManager.default.contents(atPath: path),
           var sample = try? TodaySummary.decode(data) {
            let stamp = WallClock.isoMinute(at)
            sample.generatedAt = stamp
            sample.lastSync = stamp
            sample.battery = .init(percent: 100, label: "100%")
            if let note = sample.note {
                sample.note = .init(day: note.day, text: note.text, author: TodaySummary.Note.phoneAuthor, newerData: false)
            }
            phoneSummary = sample
            phoneHasToday = true
            phoneHasData = true
        }
    }

    /// RING_DIARY_DEMO_SETUP: the first setup's screens with a made-up ring, for the screenshots.
    private func loadDemoSetup(_ screen: String) {
        let sample = RingCandidate(peripheralID: UUID(), address: nil, name: "R09 sample", rssi: -50)
        setupStep = .ring
        switch screen {
        case "ready": break
        case "example": setupStep = .example
        case "restore", "restore-code", "restore-found", "restore-done": setupStep = .restore   // `RestoreModel.showDemo`
        case "tour", "tour-2", "tour-3", "tour-4", "tour-5":
            setupStep = .tour
            tourPage = (Int(screen.suffix(1)) ?? 1) - 1
        case "today-no-ring":   // the tabs, after "Open Raavu without a ring"
            setupStep = nil
            startedWithRing = true
        case "today-first-day":   // the tabs, on the day the ring was set up
            setupStep = nil
            ringName = sample.name
            demoFirstSync = .init(running: false, readInWhole: true, loggingIsOn: true, timeSent: true)
        case "looking":
            isFinding = true
        case "nothing":
            searched = true
        case "refused":
            choiceMessage = RingWording.bluetoothNotAllowed
        case "ring":
            searched = true
            candidates = [sample, RingCandidate(peripheralID: UUID(), address: nil, name: "R02 sample", rssi: -70)]
        case "connecting":
            isFinding = true
            connectingTo = sample
        case "failed":
            searched = true
            candidates = [sample]
            choiceMessage = RingWording.couldNotConnect(to: sample.name, keeping: nil)
        case "lookalikes":
            searched = true
            candidates = [sample, RingCandidate(peripheralID: UUID(), address: nil, name: sample.name, rssi: -60),
                          RingCandidate(peripheralID: UUID(), address: nil, name: nil, rssi: -70)]
        case "another":   // "Choose another ring" after a ring was saved
            ringName = sample.name
            searched = true
            candidates = [RingCandidate(peripheralID: UUID(), address: nil, name: "R02 sample", rssi: 0, pairedToThisPhone: true),
                          sample]
        case "unfinished":
            ringName = sample.name
            syncProblem = .interrupted
            demoFirstSync = .init(running: false, readInWhole: false, loggingIsOn: nil, timeSent: false)
        case "clock-pending":   // the settings are confirmed, the time is not sent
            ringName = sample.name
            syncProblem = .partial
            demoFirstSync = .init(running: false, readInWhole: false, loggingIsOn: true, timeSent: false)
        case "settings-pending":   // the time is sent, a setting is not confirmed
            ringName = sample.name
            demoFirstSync = .init(running: false, readInWhole: true, loggingIsOn: false, timeSent: true)
        case "syncing":
            ringName = sample.name
            syncFraction = 0.36
            syncStageLabel = SyncStageKind.progressLabel(.sleep, done: 12, of: 33)
            demoFirstSync = .init(running: true, readInWhole: false, loggingIsOn: true, timeSent: false)
        default:
            ringName = sample.name
            demoFirstSync = .init(running: false, readInWhole: true, loggingIsOn: true, timeSent: true)
        }
    }
#endif
}

// MARK: - Ring nearby, the meter

/// Numbers Ring nearby's readings in the order the run hands them over (1, 2, 3, ...). The run calls its
/// `onReading` from its own task, one reading at a time.
final class NearbyReadingNumbers: @unchecked Sendable {
    private let lock = NSLock()
    private var last = 0

    func next() -> Int {
        lock.lock()
        defer { lock.unlock() }
        last += 1
        return last
    }
}

// MARK: End of Ring nearby, the meter
