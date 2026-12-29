import Foundation
import RingDiaryCore

/// The phone's dashboard on the Today screen: which day is chosen, and what the cards show for it.
/// Every read runs on PhoneRingStore's actor, off the main thread, and the store keeps what it worked
/// out per day until the next sync or import, so moving between days stays fast.
@MainActor
final class DashboardModel: ObservableObject {
    /// The day list, trends and battery card; nil until the first read.
    @Published private(set) var index: DashboardIndex?
    /// The phone's data that `index` was read from.
    @Published private(set) var indexData = PageData()
    /// The chosen day, "2026-11-16".
    @Published private(set) var selected: String?
    /// The cards for the chosen day; nil while it is read.
    @Published private(set) var page: DayPage?
    /// The phone's data that `page` was read from.
    @Published private(set) var pageData = PageData()
    /// The newest that a read was asked for.
    private var data = PageData()
    /// A sync is running, so the ring data can't be read just now (the app reads again when it ends).
    @Published private(set) var busy = false
    /// The read failed for another reason (not a sync): the screen says so calmly and offers a retry.
    @Published private(set) var failed = false
    /// Last week's summary (the "Last week" card on Trends); nil until it was read, and when none of
    /// the 35 days it covers has data.
    @Published private(set) var week: WeekReview?
    /// Observed score revisions by ISO day ("2026-11-18") when a later sync revised Sleep or Readiness.
    @Published private(set) var revisions: [String: ScoreRevision] = [:]

    private var revisionContents: ScoreRevisionFile.Contents?

    /// A day a tap on the home screen widget asked for: the next read of the list chooses it, then forgets it.
    /// A day the person picks drops it (`WidgetDayRequest`, RingDiaryCore).
    private var request = WidgetDayRequest()

    private var loadTask: Task<Void, Never>?
    private var pageTask: Task<Void, Never>?
    private var weekTask: Task<Void, Never>?

    var days: [String] { index?.days ?? [] }
    var today: String? { index?.today }

    /// Reads the day list again (after a sync, an import, or when the screen opens). A day a tap on the widget
    /// asked for (and the person has not moved away from) is chosen first; otherwise the chosen day stays chosen while it is still
    /// in the list, and the newest day (today) is chosen when it is not.
    func reload(store: PhoneRingStore?, data newest: PageData? = nil) {
        if let newest { data = newest }
        guard let store else { return }
        loadTask?.cancel()
        let asked = data
        loadTask = Task {
            do {
                let fresh = try await store.dashboardIndex(now: Date())
                guard !Task.isCancelled else { return }
                busy = false
                failed = false
                let day = request.reread(selected: selected, shownToday: index?.today, freshToday: fresh.today,
                                         in: fresh.days)
                index = fresh
                indexData = asked
                show(day, store: store, force: true)
            } catch PhoneRingStore.StoreError.busy {
                guard !Task.isCancelled else { return }
                busy = true   // a sync is running: the app reloads when it ends
            } catch {
                guard !Task.isCancelled else { return }
                failed = true
            }
        }
    }

    /// Reads last week's summary again (Trends asks, while the app is open). When the read fails, the
    /// last value stays: while a sync runs the store refuses (`busy`), and Trends asks again after it.
    func loadWeek(store: PhoneRingStore?) {
        guard let store else { return }
        weekTask?.cancel()
        weekTask = Task {
            do {
                let fresh = try await store.weekReview(now: Date())
                guard !Task.isCancelled else { return }
                week = fresh
            } catch {
                // A sync is running (`busy`) or the read failed: keep what the card shows.
            }
        }
    }

    /// A tap on the home screen widget: Today on `day` (the day the tile showed; nil for today). With the day
    /// list read, at once, and the day is kept for the read that follows the tap; before it (a tap that
    /// launched the app), when it is read.
    func open(day: String?, store: PhoneRingStore?) {
        show(request.tapped(day, today: index?.today, in: days), store: store)
    }

    /// Moves `step` days (-1 earlier, +1 later) through the days that have data.
    func move(_ step: Int, store: PhoneRingStore?) {
        guard let next = DayNavigation.move(from: selected, by: step, in: days) else { return }
        choose(next, store: store)
    }

    /// A day the person picked (the day arrows, a swipe, the date picker): a widget tap's request is dropped.
    func choose(_ day: String?, store: PhoneRingStore?) {
        request.picked()
        show(day, store: store)
    }

    private func show(_ day: String?, store: PhoneRingStore?, force: Bool = false) {
        guard let day, let store else { return }
        guard force || day != selected else { return }
        selected = day
        failed = false
        pageTask?.cancel()
        let data = data
        pageTask = Task {
            do {
                let p = try await store.dayPage(day)
                guard !Task.isCancelled, selected == day else { return }
                page = p
                pageData = data
                busy = false
                failed = false
                if let p { recordRevision(for: p) }
                // Read the day before too, so a swipe back shows it at once.
                if let before = DayNavigation.move(from: day, by: -1, in: days) {
                    _ = try? await store.dayPage(before)
                }
            } catch PhoneRingStore.StoreError.busy {
                guard !Task.isCancelled else { return }
                busy = true   // the sync's end reloads the index, which chooses this day again
            } catch {
                guard !Task.isCancelled else { return }
                failed = true
            }
        }
    }

    /// The chosen page, only while it belongs to the chosen day (so a stale page never shows under
    /// another day's title).
    var shownPage: DayPage? {
        guard let page, page.iso == selected else { return nil }
        return page
    }

    /// Which install of the app worked a score out: the app binary's date, since every build carries the
    /// same CFBundleVersion. A revision is only noticed within one install (`ScoreRevisionSnapshot.build`).
    private static let installedBuild: String? = {
        guard let url = Bundle.main.executableURL,
              let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        else { return nil }
        return String(Int(date.timeIntervalSince1970))
    }()

    private static func revisionFileURL() throws -> URL { try RingFolder.file(ScoreRevisionFile.name) }

    private func recordRevision(for page: DayPage) {
        guard !RingSyncModel.shared.isDemo, !DeleteAllRun.shared.blocksWork else { return }
        // A page read while a sync runs may be the morning's early look at today (`todayStored`): the
        // older days are still coming in, so its scores are not the sync's last word. The page read when
        // the sync ends is the one that counts.
        guard !RingSyncModel.shared.isSyncing else { return }
        if revisionContents == nil {
            if let url = try? Self.revisionFileURL() {
                revisionContents = ScoreRevisionFile.read(url)
            } else {
                revisionContents = .unreadable
            }
            if let log = revisionContents?.shownLog {
                revisions = Dictionary(uniqueKeysWithValues: log.revisions.map { ($0.day, $0) })
            }
        }
        guard let was = revisionContents, var log = was.shownLog else { return }
        let snap = ScoreRevisionSnapshot(
            day: page.iso,
            sleepScore: page.sleep.score,
            readinessScore: page.readiness.score,
            asleepMinutes: page.night?.asleep,
            remMinutes: page.night?.totals["rem"],
            deepMinutes: page.night?.totals["deep"],
            inBedMinutes: page.night.map { Int($0.end.timeIntervalSince($0.start) / 60) },
            recordedAt: String(WallClock.isoMinute(Date()).suffix(5)),
            build: Self.installedBuild,
            correction: page.corrections
        )
        let result = log.record(snap)
        guard result.changed else { return }
        if let url = try? Self.revisionFileURL(),
           (try? ScoreRevisionFile.save(log, to: url, was: was)) != nil {
            revisionContents = .log(log)
        }
        revisions = Dictionary(uniqueKeysWithValues: log.revisions.map { ($0.day, $0) })
    }
}
