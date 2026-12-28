import Foundation
import RingDiaryCore

/// Keeps the picked folder (as a security-scoped bookmark, no iCloud entitlement needed) and reads
/// today.json from it. Only reads: it never writes, moves or deletes anything in that folder.
@MainActor
final class SummaryModel: ObservableObject {
    enum State: Equatable {
        case idle
        case loading
        case loaded
        case problem(String)
    }

    @Published private(set) var summary: TodaySummary?
    @Published private(set) var state: State = .idle
    @Published private(set) var hasFolder = false
    @Published private(set) var folderName: String?

    /// The picked folder's bookmark. The Ring settings read it too, to import the Mac's backups.
    nonisolated static let folderBookmarkKey = "backupsFolderBookmark"
    private let bookmarkKey = SummaryModel.folderBookmarkKey
    private let folderNameKey = "backupsFolderName"
    /// Where the last good today.json was kept before it moved to `SummaryCache` (read once, then removed).
    private let oldSummaryKey = "lastSummary"
    private let defaults = UserDefaults.standard
    /// Each read gets a number; a read that finishes after a newer one started is dropped.
    private var generation = 0
    private var cancelCurrentRead: CancelBox?

    private final class CancelBox: @unchecked Sendable {
        private let lock = NSLock()
        private var cancelled = false
        var isCancelled: Bool { lock.withLock { cancelled } }
        func cancel() { lock.withLock { cancelled = true } }
    }

    /// Dedicated queue for blocking `NSFileCoordinator` and iCloud download polling so Swift Concurrency's
    /// cooperative thread pool is never stalled.
    nonisolated static let icloudIOQueue = DispatchQueue(label: "raavu.icloud-io", qos: .userInitiated,
                                                         attributes: .concurrent)

    nonisolated static func runBlockingIO<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            icloudIOQueue.async {
                continuation.resume(returning: work())
            }
        }
    }

    /// When this install stops opening (free Apple ID: 7 days after install), or nil.
    private(set) var appExpiryDate: Date? = {
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
              let data = try? Data(contentsOf: url) else { return nil }
        return AppExpiry.expirationDate(profile: data)
    }()

    /// Sample mode, for screenshots in the Simulator only (see the screenshots job in ci.yml).
    /// Debug Simulator builds read the sample file named by RING_DIARY_DEMO_FILE instead of a
    /// folder, and never save anything. Phone builds don't contain this code.
    private(set) var isDemo = false
    /// "end" scrolls the Today tab to the bottom, "note" to the Sleep card; "sleep-need" to Sleep debt and the last 14 nights; "drift" to the early-warning card (when the sample data has one); "scores", "night", "vitals", "activity" and "day" scroll it
    /// to that card ("activity" and "day" on yesterday, a whole day); "evening-tags" is "end" at 20:30, when a running experiment asks how much; "activity-today" scrolls to today's
    /// Activity card at 10:15 ("As of 07:42", the hours since then shaded as not synced yet); "activity-shower" is "activity" in the middle of the shower of sparkles; "chart-stages",
    /// "chart-overnight-hr", "chart-steps" (yesterday) and "chart-sleep-need" (the last 14 nights against the need) scroll to that chart's top, for the
    /// large-text shots; "trends", "trends-day", "trends-recovery", "trends-30", "trends-week", "trends-week-more", "trends-scores", and "trends-scores-low" open the Trends tab ("trends-scores-low" at the Activity row with made-up low days, "trends-scores" scrolled to the Scores card, "trends-week" with "More about last week" open, "trends-week-more" also scrolled to it, "trends-30" on 30 days and scrolled to Recovery), "battery", "ring-section" (the ring's own section), "settings", "settings-display", "settings-about", "features" (What Raavu can do), "ring-mac", "ring-backups", "ring-delete" (the Delete all my data page) and "doctor-report" the Ring tab or its Settings page, "whats-new" opens "New in Raavu" over Today
    /// "experiments" opens Experiments and habits from Today, "experiments-numbers" with "Show the numbers" open, "experiments-past"
    /// at its end with "Past experiments" open, "experiments-start" with nothing started and one tag's first look open;
    /// "mac" shows the Mac's summary; "moment-morning", "moment-day", "moment-evening" and "moment-night" show
    /// today's page at 08:15, 14:10, 20:30 and 03:00 in the order of that moment of the day (TodayMoment); "ask" opens Ask Raavu and "ask-declined" also shows a question it doesn't answer, with a made-up suggestion, "ask-numbers" asks about steps and sleep and opens the numbers; "card-readiness" and "card-hrv" open that explainer card over the
    /// top of Today (sample mode only).
    private(set) var demoScreen: String?

    init() {
#if DEBUG && targetEnvironment(simulator)
        let env = ProcessInfo.processInfo.environment
        if let path = env["RING_DIARY_DEMO_FILE"], let data = FileManager.default.contents(atPath: path),
           let s = try? TodaySummary.decode(data) {
            isDemo = true
            demoScreen = env["RING_DIARY_DEMO_SCREEN"]
            hasFolder = true
            folderName = "Colmi Ring Backups"
            summary = s
            state = .loaded
            appExpiryDate = Date().addingTimeInterval(6 * 86_400 + 3_600)
            // The status bar in the screenshots says 08:15 (tools/ios_screenshots.sh): the app's own
            // "now" says the same. Today's Activity card is shot at 10:15 (the status bar too), so the
            // hours since the sample sync at 07:42 are wide enough to see shaded as not synced yet.
            // The four moments (TodayMoment) are shot at 08:15, 14:10, 20:30 and 03:00 (03:00 is before any bedtime the sample data gives, so it is always night).
            let (hour, minute): (Int, Int) = switch demoScreen {
            case "activity-today": (10, 15)
            case "moment-day": (14, 10)
            case "moment-evening": (20, 30)
            case "evening-tags": (20, 30)
            case "moment-night": (3, 0)
            default: (8, 15)
            }
            DashboardDates.fixedNow = Calendar.current.date(bySettingHour: hour, minute: minute, second: 0, of: Date())
            return
        }
#endif
        // An app with pretend rings reads no folder, also not one that an earlier build of it kept.
        guard !RingSyncModel.pretendsRings else { return }
        hasFolder = defaults.data(forKey: bookmarkKey) != nil
        folderName = defaults.string(forKey: folderNameKey)
        SummaryCache.moveOut(of: defaults, key: oldSummaryKey)
        if let cached = SummaryCache.read(), let s = try? TodaySummary.decode(cached) {
            summary = s
        } else if let old = defaults.data(forKey: oldSummaryKey), let s = try? TodaySummary.decode(old) {
            summary = s   // the move did not finish: still shown, and tried again at the next start
        }
    }

    // MARK: picking the folder

    /// Called with the folder the person picked in the Files sheet.
    func usePickedFolder(_ url: URL) {
        guard !DeleteAllRun.shared.blocksWork else { return }
        guard !RingSyncModel.pretendsRings else {
            if !isDemo { state = .problem(RingSyncModel.pretendNote) }
            return
        }
        let ok = url.startAccessingSecurityScopedResource()
        defer { if ok { url.stopAccessingSecurityScopedResource() } }
        do {
            let bookmark = try url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
            defaults.set(bookmark, forKey: bookmarkKey)
            defaults.set(url.lastPathComponent, forKey: folderNameKey)
            hasFolder = true
            folderName = url.lastPathComponent
            reload(force: true)
        } catch {
            state = .problem("Raavu couldn't keep access to that folder. Please choose it again.")
        }
    }

    // MARK: reading today.json

    /// Read today.json again. A read already running is left alone, unless `force` (a new folder
    /// was picked): then a new read starts and the older one's result is dropped.
    func reload(force: Bool = false) {
        guard !isDemo, !RingSyncModel.pretendsRings, !DeleteAllRun.shared.blocksWork, let bookmark = defaults.data(forKey: bookmarkKey) else { return }
        if state == .loading && !force { return }
        generation += 1
        let gen = generation
        cancelCurrentRead?.cancel()
        let cancel = CancelBox()
        cancelCurrentRead = cancel
        state = .loading
        Task {
            let result = await SummaryModel.runBlockingIO {
                SummaryModel.read(bookmark: bookmark, shouldCancel: { cancel.isCancelled })
            }
            self.apply(result, generation: gen, bookmark: bookmark)
        }
    }

    private func apply(_ result: ReadResult, generation gen: Int, bookmark: Data) {
        guard gen == generation else { return }
        // Read before a deletion began: nothing of it is kept again. If there was no deletion after all, the next
        // time the app comes to the front reads it again.
        guard !DeleteAllRun.shared.blocksWork else {
            state = .idle
            return
        }
        // A refreshed bookmark replaces the saved one only if that is still the one this read used.
        if let fresh = result.freshBookmark, defaults.data(forKey: bookmarkKey) == bookmark {
            defaults.set(fresh, forKey: bookmarkKey)
        }
        if let name = result.folderName {
            folderName = name
            defaults.set(name, forKey: folderNameKey)
        }
        if let s = result.summary, let data = result.data {
            summary = s
            SummaryCache.write(data)
            state = .loaded
        } else {
            state = .problem(result.problem ?? SummaryError.unreadable("").description)
        }
    }

    struct ReadResult: Sendable {
        var data: Data?
        var summary: TodaySummary?
        var problem: String?
        var folderName: String?
        var freshBookmark: Data?
    }

    nonisolated static let lostAccess = "Raavu lost access to your backups folder. Open the Ring tab, tap Settings, then tap Choose the folder again."
    nonisolated static let stillDownloading = "Your Mac's summary is still downloading from iCloud. Pull down to try again in a minute. Check that your phone is online."
    nonisolated static let notThere = "Your Mac's summary isn't in this folder yet. It appears after the Mac's next morning sync. Check that you chose iCloud Drive > Colmi Ring Backups."

    /// Off the main thread: resolve the bookmark, make sure iCloud has the file, read it with a
    /// file coordinator so a half-synced copy is never read.
    nonisolated private static func read(bookmark: Data, shouldCancel: () -> Bool = { false }) -> ReadResult {
        var stale = false
        guard let folder = try? URL(resolvingBookmarkData: bookmark, options: [], relativeTo: nil,
                                    bookmarkDataIsStale: &stale) else {
            return ReadResult(problem: lostAccess)
        }
        let ok = folder.startAccessingSecurityScopedResource()
        defer { if ok { folder.stopAccessingSecurityScopedResource() } }
        var result = ReadResult(folderName: folder.lastPathComponent)
        if stale {
            result.freshBookmark = try? folder.bookmarkData(options: [], includingResourceValuesForKeys: nil,
                                                            relativeTo: nil)
        }
        let file = folder.appendingPathComponent(TodaySummary.fileName)

        // An iCloud file may not be on the phone yet: ask for it, then wait up to 30 s for the
        // download. A coordinated read of a file that isn't downloaded can wait for iCloud with no
        // limit, so the read below starts only once the file is here (or isn't an iCloud file).
        try? FileManager.default.startDownloadingUbiquitousItem(at: file)
        switch waitForDownload(file, seconds: 30, shouldCancel: shouldCancel) {
        case .missing:
            result.problem = notThere
            return result
        case .stillDownloading:
            result.problem = stillDownloading
            return result
        case .ready:
            break
        }
        var data: Data?
        var tooBig = false
        for attempt in 0..<3 {
            if shouldCancel() { break }
            var coordError: NSError?
            NSFileCoordinator().coordinate(readingItemAt: file, options: [], error: &coordError) { url in
                switch CappedRead.read(url) {
                case .data(let bytes): data = bytes
                case .tooBig: tooBig = true
                case .unreadable: data = nil
                }
            }
            if data != nil || tooBig { break }
            if attempt < 2 { Thread.sleep(forTimeInterval: 1) }
        }
        if tooBig {
            // Far bigger than any summary the Mac writes: not read.
            result.problem = SummaryError.unreadable("").description
            return result
        }
        guard let bytes = data else {
            result.problem = notThere
            return result
        }
        do {
            result.summary = try TodaySummary.decode(bytes)
            result.data = bytes
        } catch let e as SummaryError {
            result.problem = e.description
        } catch {
            result.problem = SummaryError.unreadable("").description
        }
        return result
    }

    enum Download { case ready, stillDownloading, missing }

    /// Polls iCloud's download status once a second, clearing cached URL resource values each iteration so
    /// status transitions to `.current` are observed promptly on background threads without a RunLoop.
    /// A file that isn't in iCloud (or a folder that isn't synced) counts as ready if it exists.
    nonisolated static func waitForDownload(_ file: URL, seconds: Int,
                                            shouldCancel: () -> Bool = { false }) -> Download {
        let keys: Set<URLResourceKey> = [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey]
        let placeholder = file.deletingLastPathComponent()
            .appendingPathComponent(".\(file.lastPathComponent).icloud").path
        for second in 0...seconds {
            if shouldCancel() { return .stillDownloading }
            var url = file
            url.removeAllCachedResourceValues()
            let hasPlaceholder = FileManager.default.fileExists(atPath: placeholder)
            if let v = try? url.resourceValues(forKeys: keys) {
                if v.isUbiquitousItem != true || v.ubiquitousItemDownloadingStatus == .current {
                    return .ready
                }
            } else if second >= 5 && !FileManager.default.fileExists(atPath: file.path) && !hasPlaceholder {
                // Not even a placeholder after 5 s: iCloud doesn't know this file.
                return .missing
            }
            if second < seconds { Thread.sleep(forTimeInterval: 1) }
        }
        let exists = FileManager.default.fileExists(atPath: file.path)
            || FileManager.default.fileExists(atPath: placeholder)
        return exists ? .stillDownloading : .missing
    }
}

/// The last good today.json, shown at once on the next start: `Library/Application Support/Ring/today.json`,
/// next to ring.db and with the same protection (readable once the phone is first unlocked after a restart).
/// It used to be kept in the app's settings (UserDefaults); `moveOut` moves it here once.
enum SummaryCache {
    static func url() -> URL? {
        try? RingFolder.file(TodaySummary.fileName)
    }

    /// The cached bytes, or nil (none yet, unreadable, or over `CappedRead.limit`).
    static func read() -> Data? {
        guard let url = url() else { return nil }
        return CappedRead.data(url)
    }

    /// Replaces the cached copy; whether it was written.
    @discardableResult
    static func write(_ data: Data) -> Bool {
        guard let url = url() else { return false }
        return (try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])) != nil
    }

    /// Moves a copy kept in the app's settings under `key` into the file (`CacheMove`): the setting goes only once
    /// the file holds a summary that decodes, so an empty or damaged file never costs the last good summary.
    static func moveOut(of defaults: UserDefaults, key: String) {
        let isGood: (Data) -> Bool = { (try? TodaySummary.decode($0)) != nil }
        switch CacheMove.decide(old: defaults.data(forKey: key), current: read(), isGood: isGood) {
        case .nothing:
            return
        case .removeOld, .dropOld:
            defaults.removeObject(forKey: key)
        case .writeOldThenRemove:
            // The setting stays when the file could not be written, or does not read back good (D4: a summary
            // over the 1 MB read limit would be written, then refused), so the next start tries again.
            if let old = defaults.data(forKey: key), write(old),
               CacheMove.mayRemoveAfterWrite(readBack: read(), isGood: isGood) {
                defaults.removeObject(forKey: key)
            }
        }
    }
}
