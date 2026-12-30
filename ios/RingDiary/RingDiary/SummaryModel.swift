import Foundation
import RingDiaryCore

/// The app's expiry date, sample mode, and waiting for files in iCloud off the main thread (for Your backups).
@MainActor
final class SummaryModel: ObservableObject {
    private let defaults = UserDefaults.standard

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
    /// to that card ("activity" and "day" on yesterday, a whole day); "workouts" scrolls to two made-up Apple Watch workouts on yesterday's Activity card (with the switch on); "evening-tags" is "end" at 20:30, when a running experiment asks how much; "activity-today" scrolls to today's
    /// Activity card at 10:15 ("As of 07:42", the hours since then shaded as not synced yet); "activity-birds" is "activity" with the starlings over the step bar; "why-readiness" opens "Why this score?"; "chart-stages",
    /// "chart-overnight-hr", "chart-steps" (yesterday) and "chart-sleep-need" (the last 14 nights against the need) scroll to that chart's top, for the
    /// large-text shots; "trends", "trends-day", "trends-recovery", "trends-30", "trends-week", "trends-week-more", "trends-scores", and "trends-scores-low" open the Trends tab ("trends-scores-low" at the Activity row with made-up low days, "trends-scores" scrolled to the Scores card, "trends-week" with "More about last week" open, "trends-week-more" also scrolled to it, "trends-30" on 30 days and scrolled to Recovery), "battery", "ring-section" (the ring's own section), "ring-wearing" (How to wear your ring), "settings", "settings-display", "settings-help", "settings-about", "features" (What Raavu can do), "ring-backups", "ring-delete" (the Delete all my data page) and "doctor-report" the Ring tab or its Settings page, "whats-new" opens "New in Raavu" over Today
    /// "experiments" opens Experiments and habits from Today, "experiments-numbers" with "Show the numbers" open, "experiments-past"
    /// at its end with "Past experiments" open, "experiments-start" with nothing started and one tag's first look open;
    /// "moment-morning", "moment-day", "moment-evening" and "moment-night" show
    /// today's page at 08:15, 14:10, 20:30 and 03:00 in the order of that moment of the day (TodayMoment); "ask" opens Ask Raavu and "ask-declined" also shows a question it doesn't answer, with a made-up suggestion, "ask-numbers" asks about steps and sleep and opens the numbers; "card-readiness" and "card-hrv" open that explainer card over the
    /// top of Today (sample mode only).
    private(set) var demoScreen: String?

    init() {
#if DEBUG && targetEnvironment(simulator)
        let env = ProcessInfo.processInfo.environment
        if let path = env["RING_DIARY_DEMO_FILE"], let data = FileManager.default.contents(atPath: path),
           (try? TodaySummary.decode(data)) != nil {
            isDemo = true
            demoScreen = env["RING_DIARY_DEMO_SCREEN"]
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
        guard !RingSyncModel.pretendsRings else { return }
        forgetTheMac()
    }

    /// What earlier versions kept from a Mac goes: the app's own copy of the Mac's last summary (until 0.7.3) and its
    /// access to the folder with the Mac's backups (until 0.7.6). Nothing in that folder is touched.
    private func forgetTheMac() {
        for key in ["lastSummary", "backupsFolderBookmark", "backupsFolderName"] { defaults.removeObject(forKey: key) }
        OldSummaryCopy.remove(from: RingFolder.path)
    }

    // MARK: files in iCloud

    enum Download { case ready, stillDownloading, missing }

    /// Polls iCloud's download status once a second, clearing cached URL resource values each iteration so
    /// status transitions to `.current` are observed promptly on background threads without a RunLoop.
    /// A file that isn't in iCloud (or a folder that isn't synced) counts as ready if it exists.
    nonisolated static func waitForDownload(_ file: URL, seconds: Int) -> Download {
        let keys: Set<URLResourceKey> = [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey]
        let placeholder = file.deletingLastPathComponent()
            .appendingPathComponent(".\(file.lastPathComponent).icloud").path
        for second in 0...seconds {
            var url = file
            url.removeAllCachedResourceValues()
            let hasPlaceholder = FileManager.default.fileExists(atPath: placeholder)
            let isThere = FileManager.default.fileExists(atPath: file.path)
            let values = try? url.resourceValues(forKeys: keys)
            if let values, values.isUbiquitousItem == true {
                if values.ubiquitousItemDownloadingStatus == .current { return .ready }
            } else if values != nil && isThere {
                return .ready
            } else if second >= 5 && !isThere && !hasPlaceholder {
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
