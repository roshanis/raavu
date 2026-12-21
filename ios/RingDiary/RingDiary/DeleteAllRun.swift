import Foundation
import LocalAuthentication
import RingDiaryCore
import UIKit
import UserNotifications

/// Ring tab > Settings > Delete all my data (docs/PRIVACY.md). It asks for Face ID or the passcode, removes the Apple
/// Health entries first when asked to, then writes the mark (`DeleteAllMark`) and deletes the ring folder
/// (database, tags, check-ins, experiments, Health record), the temporary copies, every setting, the widget's
/// entry and all notifications. It never touches a folder the person chose, or the keys that open their backups.
///
/// The models that had the data open live as long as the app runs, so afterwards only its own screen shows,
/// nothing syncs, and the next start goes over everything once more before anything is opened.
@MainActor
final class DeleteAllRun: ObservableObject {
    static let shared = DeleteAllRun()

    @Published private(set) var state: DeleteAllState
    /// Why the last try deleted nothing, for the page.
    @Published private(set) var message: String?
    private let mark: DeleteAllMark?
    /// This run of the app may have opened its data: true unless it started with the mark set.
    private let opened: Bool

    private init() {
        let support = try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                   appropriateFor: nil, create: true)
        mark = support.map { DeleteAllMark(in: $0) }
        let atStart = DeleteAllState.atStart(markSet: mark?.isSet ?? false)
        opened = atStart == .none
        state = atStart
    }

    var blocksWork: Bool { state.blocksWork }

    /// "Delete everything" in the confirmation. Nothing is deleted unless every step before the mark worked.
    func start(removeFromHealth: Bool) async {
        let ring = RingSyncModel.shared, health = HealthExportModel.shared
        guard state == .none, !ring.isDemo else { return }
        message = nil
        guard !ring.busyForDeletion, health.queue.current == nil else {
            message = DeleteAllWording.busy
            return
        }
        // From here no sync, search or Health run can start, also not when the app comes back from Face ID.
        state = .working
        guard await Self.confirmed() else { return stop(DeleteAllWording.notConfirmed) }
        if removeFromHealth {
            await Self.waitUntilActive()   // Health is only written while the app is on screen
            guard await health.removeForDeletion() else { return stop(DeleteAllWording.healthFailed) }
        }
        guard let mark, mark.set() else { return stop(DeleteAllWording.couldNotStart) }
        ring.closeForDeletion()
        deleteEverything()
    }

    /// The mark was set when the app started, or something was left over: go over everything (again).
    func finish() {
        guard state.hidesApp, state != .closeRaavu else { return }
        deleteEverything()
        if state == .none { RingSyncModel.shared.start() }
    }

    private func stop(_ why: String) {
        message = why
        state = .none
    }

    private func deleteEverything() {
        var left: [DeleteAllData.Left] = []
        if let folder = try? RingFolder.url() {
            if !DeleteAllData.removeFolder(folder) { left.append(.ringData) }
        } else {
            left.append(.ringData)
        }
        if !DeleteAllData.emptyTemporary(FileManager.default.temporaryDirectory, isOurs: TempCopiesOnDisk.isOurs) {
            left.append(.temporaryCopies)
        }
        if !WidgetPublisher.removeForDeletion() { left.append(.widget) }
        let center = UNUserNotificationCenter.current()
        center.removeAllPendingNotificationRequests()
        center.removeAllDeliveredNotifications()
        // Last: `WidgetPublisher` keeps a setting of its own.
        if let domain = Bundle.main.bundleIdentifier {
            if !DeleteAllData.removeSettings(domain: domain) { left.append(.settings) }
        } else {
            left.append(.settings)
        }
        state = .after(left: left, opened: opened) { mark?.clear() ?? false }
    }

    /// Face ID, Touch ID or the passcode. A phone without a passcode has nothing to ask, so there the
    /// confirmation is enough; any other reason it can't ask means no.
    private nonisolated static func confirmed() async -> Bool {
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
