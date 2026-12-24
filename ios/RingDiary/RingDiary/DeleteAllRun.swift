import Foundation
import LocalAuthentication
import RingDiaryCore
import UIKit
import UserNotifications

/// Ring tab > Settings > Delete all my data (docs/PRIVACY.md), for the screens. The order of the steps and where a deletion that
/// was cut short goes on are `DeleteAllFlow`'s; what each step does is `DeleteAllWorker`'s, below.
@MainActor
final class DeleteAllRun: ObservableObject {
    static let shared = DeleteAllRun()

    @Published private(set) var state: DeleteAllState
    /// Why the last try deleted nothing, for the page.
    @Published private(set) var message: String?
    private let flow: DeleteAllFlow

    private init() {
        flow = DeleteAllFlow(folder: RingFolder.support, work: DeleteAllWorker())
        state = flow.state
        flow.changed = { [weak self] in
            guard let self else { return }
            state = flow.state
            message = flow.message
        }
    }

    var blocksWork: Bool { flow.state.blocksWork }

    func start(removeFromHealth: Bool) async {
        guard !RingSyncModel.shared.isDemo else { return }
        await flow.start(removeFromHealth: removeFromHealth)
        message = flow.message
    }

    func retry() async { await flow.retry() }
    func deleteOnPhoneOnly() async { await flow.deleteOnPhoneOnly() }
    func keepData() { flow.keepData() }
}

/// Deletes the ring folder (database, tags, check-ins, experiments, Health record), the app's temporary copies, every
/// setting, the widget's entry and all notifications. It never touches a folder the person chose, or the keys that
/// open their backups.
@MainActor
final class DeleteAllWorker: DeleteAllWork {
    var isBusy: Bool {
        RingSyncModel.shared.busyForDeletion || HealthExportModel.shared.queue.current != nil || DoctorReportModel.isWriting
    }

    func turnOffHealth() -> Bool { HealthExportModel.shared.turnOffForDeletion() }

    func removeFromHealth() async -> DeleteAllState.HealthLeft? {
        await Self.waitUntilActive()   // Health is only written while the app is on screen
        return await HealthExportModel.shared.removeForDeletion()
    }

    func closeData() async {
        DataGate.shared.set(shut: true)
        await RingSyncModel.shared.closeForDeletion()
    }

    func erase(confirmed: Date) async -> [DeleteAllData.Left] {
        DataGate.shared.set(shut: true)
        var left: [DeleteAllData.Left] = []
        // The note comes before the ledger goes: after that nobody knows what stayed in Health.
        left += DeleteAllData.removeRing(RingFolder.path, healthRecord: HealthExportRunner.ledgerFileName) {
            HealthExportRunner.noteWhatStaysInHealth(ledger: $0, confirmed: confirmed)
        }
        if !DeleteAllData.emptyTemporary(FileManager.default.temporaryDirectory, isOurs: TempCopiesOnDisk.isOurs) {
            left.append(.temporaryCopies)
        }
        if !WidgetPublisher.removeForDeletion() { left.append(.widget) }
        if await !Self.removeNotifications() { left.append(.notifications) }
        // Last: `WidgetPublisher` keeps a setting of its own. `CFPreferencesAppSynchronize` waits until the emptied
        // settings are on the disk, so they can't come back after a power cut that follows the mark's removal.
        if let domain = Bundle.main.bundleIdentifier, DeleteAllData.removeSettings(domain: domain),
           CFPreferencesAppSynchronize(domain as CFString) {
            return left
        }
        return left + [.settings]
    }

    func resume() {
        DataGate.shared.set(shut: false)
        let ring = RingSyncModel.shared
        ring.start()
        ring.planAutomaticSync()
    }

    /// iOS removes notifications after the call has returned, so this looks again until none is left, for up to 3
    /// seconds.
    private static func removeNotifications() async -> Bool {
        let center = UNUserNotificationCenter.current()
        for _ in 0..<30 {
            center.removeAllPendingNotificationRequests()
            center.removeAllDeliveredNotifications()
            let pending = await center.pendingNotificationRequests().count
            let delivered = await center.deliveredNotifications().count
            if pending == 0 && delivered == 0 { return true }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return false
    }

    /// Face ID, Touch ID or the passcode. A phone without a passcode has nothing to ask, so there the
    /// confirmation is enough; any other reason it can't ask means no.
    nonisolated func confirmed() async -> Bool {
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            return error?.code == LAError.passcodeNotSet.rawValue
        }
        return await withCheckedContinuation { done in
            context.evaluatePolicy(.deviceOwnerAuthentication,
                                   localizedReason: DeleteAllWording.unlockReason) { ok, _ in
                done.resume(returning: ok)
            }
        }
    }

    /// Up to 3 seconds for the app to be active again after the Face ID question.
    private static func waitUntilActive() async {
        for _ in 0..<30 where UIApplication.shared.applicationState != .active {
            try? await Task.sleep(for: .milliseconds(100))
        }
    }
}
