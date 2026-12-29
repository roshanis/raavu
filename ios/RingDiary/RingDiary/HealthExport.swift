import Foundation
import RingDiaryCore
import RingHealth
import UIKit

/// Sending the ring's sleep and steps to Apple Health (docs/IPHONE.md, "Apple Health"): the switch, the note
/// about steps, Apple's permission sheet, when a run starts, the last run's report and "Remove what Raavu
/// sent to Health". The card is HealthSection.
///
/// A run starts only while Raavu is on screen and the phone is unlocked (`HealthExportPolicy.mayRun`,
/// asked with `UIApplication.shared.applicationState` and `isProtectedDataAvailable`). The app asks iOS for
/// no background time for it, and the writer refuses to call Health once the app has left the screen or the
/// phone has locked, and checks the main and per-kind switches before each save and delete
/// (`ForegroundOnlyWriter`). Nothing here reads Health: the Apple Watch's workouts are read in
/// HealthKitWorkouts.swift.
///
/// One job at a time (`HealthWorkQueue`): while a run or a removal is in progress, no other starts. The
/// triggers that came meanwhile are kept; when the run has ended and its report is stored, they are asked
/// again and start at most one more run. A removal asked for during a run starts when the run has ended.
@MainActor
final class HealthExportModel: ObservableObject {
    static let shared = HealthExportModel()

    /// Keys in the app's settings storage. `health.version-high` is `DefaultsHighWater.key`.
    enum Key {
        static let healthSwitch = "health.switch"
        static let lastReport = "health.last-report"
        static let exportSleep = "health.export-sleep"
        static let exportSteps = "health.export-steps"
    }

    /// Whether this device has Apple Health. Without it the card shows only that, and nothing runs.
    let available: Bool
    @Published private(set) var healthSwitch: HealthSwitch
    /// Independent per-kind export switches (both default on when Apple Health is enabled).
    @Published private(set) var exportSleep: Bool
    @Published private(set) var exportSteps: Bool
    @Published private(set) var lastRun: HealthLastRun?
    @Published private(set) var sleepShare: HealthShare = .notAsked
    @Published private(set) var stepsShare: HealthShare = .notAsked
    @Published private(set) var queue = HealthWorkQueue()
    /// How the last removal ended, shown until the switch is turned on again.
    @Published private(set) var removal: HealthRemoval? = nil
    /// The last day ("2026-12-21") that sending leaves alone since Delete all my data.
    @Published private(set) var leftAlone: String?
    /// The note about steps, before Apple's sheet until Continue was tapped once. Afterwards the card keeps
    /// the same text behind "About steps in Health".
    @Published var showingStepsNote = false
    /// Continue was tapped on the note: Apple's sheet follows once the note has closed.
    private var askAfterNote = false

    private let defaults = UserDefaults.standard
    private let writer: HealthKitWriter?
    private var runner: HealthExportRunner?

    private init() {
        // Sample mode shows the card as a phone does. An app with pretend rings has no way to write either way.
        available = HealthKitWriter.isAvailable && (!RingSyncModel.pretendsRings || RingSyncModel.demoFile != nil)
        writer = available && !RingSyncModel.pretendsRings ? HealthKitWriter() : nil
        healthSwitch = HealthSwitch.stored(UserDefaults.standard.data(forKey: Key.healthSwitch))
        exportSleep = (UserDefaults.standard.object(forKey: Key.exportSleep) as? Bool) ?? true
        exportSteps = (UserDefaults.standard.object(forKey: Key.exportSteps) as? Bool) ?? true
        lastRun = HealthLastRun.stored(UserDefaults.standard.data(forKey: Key.lastReport))
        refreshStatuses()
    }

    /// What the card shows now.
    func card(now: Date = Date()) -> HealthCard {
        HealthCard.make(available: available, healthSwitch: healthSwitch, sleep: sleepShare, steps: stepsShare,
                        lastRun: lastRun, work: queue.current, removal: removal, leftAlone: leftAlone, now: now,
                        calendar: .current)
    }

    /// Reads again whether Health allows each kind (the person can change it in the Health app at any time).
    func refreshStatuses() {
        guard let writer else { return }
        sleepShare = Self.share(writer.status(.sleep))
        stepsShare = Self.share(writer.status(.steps))
        leftAlone = RingSyncModel.demoFile == nil ? HealthExportRunner.leftAloneThrough() : nil
    }

    private static func share(_ status: HealthShareStatus) -> HealthShare {
        switch status {
        case .allowed: return .allowed
        case .refused: return .refused
        case .notAsked: return .notAsked
        }
    }

    // MARK: the switch

    /// Thread-safe read of the per-kind export preference for `ForegroundOnlyWriter`.
    nonisolated static func isKindEnabled(_ kind: HealthKind) -> Bool {
        let d = UserDefaults.standard
        switch kind {
        case .sleep: return (d.object(forKey: Key.exportSleep) as? Bool) ?? true
        case .steps: return (d.object(forKey: Key.exportSteps) as? Bool) ?? true
        }
    }

    /// Toggles whether Sleep records are included when Apple Health export is on.
    func setExportSleep(_ on: Bool) {
        guard on != exportSleep else { return }
        exportSleep = on
        defaults.set(on, forKey: Key.exportSleep)
        if on && healthSwitch.on { trigger(.switchedOn) }
    }

    /// Toggles whether Step records are included when Apple Health export is on.
    func setExportSteps(_ on: Bool) {
        guard on != exportSteps else { return }
        exportSteps = on
        defaults.set(on, forKey: Key.exportSteps)
        if on && healthSwitch.on { trigger(.switchedOn) }
    }

    /// The switch was flipped on the card.
    func setSwitch(_ on: Bool) {
        guard available else { return }
        if on {
            removal = nil
            if healthSwitch.turnOnRequested() {
                showingStepsNote = true
            } else {
                saveSwitch()
                askThenRun()
            }
        } else {
            healthSwitch.turnedOff()
            saveSwitch()
        }
    }

    /// Continue on the note: the switch is on, then Apple's sheet, once the note has finished closing
    /// (`stepsNoteDismissed`), so the two sheets never overlap.
    func stepsNoteContinued() {
        healthSwitch.stepsNoteContinued()
        saveSwitch()
        askAfterNote = true
        showingStepsNote = false
    }

    /// The note's sheet has finished closing (its onDismiss): after Continue, Apple's sheet now.
    func stepsNoteDismissed() {
        guard askAfterNote else { return }
        askAfterNote = false
        askThenRun()
    }

    /// Cancel on the note: the switch stays off, and the note shows again next time.
    func stepsNoteCancelled() {
        showingStepsNote = false
        healthSwitch.stepsNoteCancelled()
        saveSwitch()
    }

    /// Delete all my data, before it touches Health and before it lets the person keep the data: sending is off, and
    /// that is on the disk when this returns true. Also where Health isn't available now.
    func turnOffForDeletion() -> Bool {
        healthSwitch.turnedOff()
        saveSwitch()
        return CFPreferencesAppSynchronize(kCFPreferencesCurrentApplication)
    }

    private func saveSwitch() {
        if let data = try? JSONEncoder().encode(healthSwitch) { defaults.set(data, forKey: Key.healthSwitch) }
    }

    /// Apple's sheet (it shows only while the person has not answered for both kinds), then a run. If the
    /// request itself throws (for example without the HealthKit entitlement), both kinds stay not asked:
    /// the switch goes back off and nothing runs (debug builds print the error, for check M2). The note was
    /// already seen, so the next switch-on goes straight to Apple's sheet.
    private func askThenRun() {
        guard let writer, !DeleteAllRun.shared.blocksWork else { return }
        Task {
            do {
                try await writer.requestPermission()
            } catch {
                #if DEBUG
                print("Health permission request failed: \(error)")
                #endif
                guard !DeleteAllRun.shared.blocksWork else { return }   // answered during a deletion: saves nothing
                healthSwitch.turnedOff()
                saveSwitch()
                return
            }
            refreshStatuses()
            trigger(.switchedOn)
        }
    }

    // MARK: runs

    /// Something happened that may start a run: the app came to the front, a sync or an import from the Mac
    /// ended, or the switch was turned on. `HealthExportPolicy.mayRun` decides; while a job is in progress
    /// the trigger is kept for later (`HealthWorkQueue`).
    func trigger(_ trigger: HealthTrigger) {
        guard available, !DeleteAllRun.shared.blocksWork else { return }
        refreshStatuses()
        if queue.trigger(trigger, mayRun: mayRun) { startRun() }
    }

    /// The rules, with what holds now. The phone's ring store counts as busy while a sync runs or while it
    /// is not open.
    private func mayRun(_ trigger: HealthTrigger) -> Bool {
        let app = UIApplication.shared
        let ring = RingSyncModel.shared
        return HealthExportPolicy.mayRun(trigger, switchOn: healthSwitch.on, healthAvailable: available,
                                         appActive: app.applicationState == .active,
                                         protectedDataAvailable: app.isProtectedDataAvailable,
                                         anyTypeAllowed: (sleepShare == .allowed && exportSleep)
                                             || (stepsShare == .allowed && exportSteps),
                                         storeBusy: ring.isSyncing || ring.dashboardStore == nil,
                                         lastRunAt: lastRun?.startedAt, lastRunFailed: lastRun?.failed ?? false,
                                         now: Date())
    }

    /// True while the app is on screen and the phone unlocked: the writer's check before the removal's
    /// deletes, and part of `mayWrite`.
    private static func inForeground() -> Bool {
        let app = UIApplication.shared
        return app.applicationState == .active && app.isProtectedDataAvailable
    }

    /// The writer's check before each save and delete of a run: on screen, unlocked, and the switch still
    /// on, so turning it off stops the run at its next group.
    private func mayWrite() -> Bool {
        Self.inForeground() && healthSwitch.on
    }

    private func makeRunner() -> HealthExportRunner? {
        if let runner { return runner }
        guard let writer, let url = try? HealthExportRunner.ledgerURL(sample: RingSyncModel.demoFile != nil) else {
            return nil
        }
        let gated = ForegroundOnlyWriter(base: writer,
                                         mayCall: { await MainActor.run { HealthExportModel.inForeground() } },
                                         mayWrite: { await MainActor.run { HealthExportModel.shared.mayWrite() } },
                                         isKindEnabled: { HealthExportModel.isKindEnabled($0) })
        let made = HealthExportRunner(writer: gated, ledgerURL: url)
        runner = made
        return made
    }

    /// Starts the run the queue just counted as in progress. The report is stored before the queue hears
    /// that the run ended, so the kept triggers are judged with this run as the last one.
    private func startRun() {
        guard let runner = makeRunner(), let store = RingSyncModel.shared.dashboardStore else {
            workEnded()
            return
        }
        Task {
            if case .ran(let report)? = await runner.run(store: store, now: Date()) {
                saveReport(report)
            }
            refreshStatuses()   // the run may have repaired the note with the day
            workEnded()
        }
    }

    private func saveReport(_ report: HealthExportReport) {
        guard let data = try? JSONEncoder().encode(report) else { return }
        defaults.set(data, forKey: Key.lastReport)
        lastRun = HealthLastRun.stored(data)
    }

    /// The job in progress ended: start what waits, if anything.
    private func workEnded() {
        switch queue.workEnded(mayRun: mayRun) {
        case .run?: startRun()
        case .remove?: startRemove()
        case nil: break
        }
    }

    // MARK: removing

    /// "Remove" in the confirmation: the switch goes off at once, then everything this app sent is deleted
    /// from Health, as soon as no run is in progress.
    func remove() {
        guard available, !DeleteAllRun.shared.blocksWork else { return }
        healthSwitch.removed()
        saveSwitch()
        removal = nil
        if queue.removeRequested() { startRemove() }
    }

    /// Delete all my data with "Also remove from Apple Health": the same removal, awaited. Nil when nothing Raavu sent
    /// is left there as far as it can tell. Nothing is removed when another job is in progress.
    func removeForDeletion() async -> DeleteAllState.HealthLeft? {
        let notStarted = HealthRemoval(removed: 0, failed: true)
        guard available, queue.current == nil else { return .removal(notStarted) }
        healthSwitch.removed()
        saveSwitch()
        removal = nil
        guard queue.removeRequested() else { return .removal(notStarted) }
        let result = await removeNow(keepingLastRun: true)
        return result.nothingLeft ? nil : .removal(result)
    }

    private func startRemove() {
        Task { await removeNow() }
    }

    /// `keepingLastRun`: a deletion can still end with Keep my data, and then nothing seen in Raavu may be gone.
    @discardableResult
    private func removeNow(keepingLastRun: Bool = false) async -> HealthRemoval {
        let result = await makeRunner()?.remove(now: Date()) ?? HealthRemoval(removed: 0, failed: true)
        // After a removal, the last run's time says nothing any more.
        if !result.failed && !result.olderMayRemain && !keepingLastRun {
            defaults.removeObject(forKey: Key.lastReport)
            lastRun = nil
        }
        removal = result
        refreshStatuses()
        workEnded()
        return result
    }
}
