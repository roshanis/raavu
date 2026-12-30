import RingDiaryCore
import UserNotifications

/// The app's notification delegate, held by `RingSyncModel` and set in its `start()`. It handles a tap on a
/// notification and nothing else: a tap on the Monday notification of the weekly summary (category
/// `WeekReminder.category`) asks for the Trends tab, a tap on the early-warning notice (`DriftNotice.category`) or on
/// the charge reminder (`ChargeNotice.category`) for Today, and a tap on the dream diary's question
/// (`DreamNotice.category`) for the diary; a tap on any other notification (the morning reminder, the expiry
/// warnings) opens the app as before and changes nothing. While the app is open, only the early-warning notice is shown (it is sent right after a read, often with the app open, and is sent once per
/// run); every other notification is not shown while the app is open, as before.
final class NotificationRouter: NSObject, UNUserNotificationCenterDelegate {
    /// iOS calls this on a thread of its choosing. The completion handler is called once, when this returns,
    /// for every notification. Only the default action (the notification itself was tapped) counts as a tap;
    /// any other action is left alone.
    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        defer { completionHandler() }
        guard response.actionIdentifier == UNNotificationDefaultActionIdentifier else { return }
        switch response.notification.request.content.categoryIdentifier {
        case WeekReminder.category:
            Task { @MainActor in RingSyncModel.shared.requestedTab = .trends }
        case DriftNotice.category, ChargeNotice.category:
            // Today, where the nudge's card is; the charge reminder has no page of its own.
            Task { @MainActor in RingSyncModel.shared.requestedTab = .today }
        case DreamNotice.category:
            // The diary itself: Today asks only on today's page, and only for some hours.
            Task { @MainActor in
                RingSyncModel.shared.requestedDreams = true
                RingSyncModel.shared.requestedTab = .trends
            }
        default:
            return
        }
    }

    /// A notification that arrives while the app is open: the early-warning notice is shown as a banner, in the
    /// list and with its sound; any other is not shown, as before.
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        if notification.request.content.categoryIdentifier == DriftNotice.category {
            completionHandler([.banner, .list, .sound])
        } else {
            completionHandler([])
        }
    }
}
