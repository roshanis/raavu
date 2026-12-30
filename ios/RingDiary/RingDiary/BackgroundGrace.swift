import UIKit

/// A short stretch of background time of its own, so work that must finish after a sync (reading the phone's
/// summary and writing the widget's entry), or a backup that is being saved, is not cut off when the sync's own
/// background time ends or the person leaves the app. It is
/// separate from the sync's task (`RingSyncModel.backgroundTaskID`), so neither ever ends the other's.
/// When iOS ends the time first, its expiry handler only ends this task: it cancels nothing. Ending it twice
/// does nothing. On the main actor, where iOS calls the expiry handler and where the sync's code runs.
@MainActor
final class BackgroundGrace {
    private var id: UIBackgroundTaskIdentifier = .invalid

    private init() {}

    /// Asks iOS for background time named `name` (shown in its logs) and returns the handle that ends it.
    static func begin(_ name: String) -> BackgroundGrace {
        let grace = BackgroundGrace()
        grace.id = UIApplication.shared.beginBackgroundTask(withName: name) {
            MainActor.assumeIsolated { grace.end() }
        }
        return grace
    }

    /// Ends the background time, once.
    func end() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
    }
}
