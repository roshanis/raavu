// RingDiaryCore: what a page on Today, or the days on Trends, were read from. A sync says what it brought a moment before the page
// with it is there, so a page goes by its own: "0" must not show for steps that are read, but not on the page yet, and the
// Activity of 18:00 is not the day's last word because a sync read the steps at 21:05.
import Foundation

public struct PageData: Equatable, Sendable {
    /// Goes up with every change of the data on this phone.
    public let version: Int
    /// When today's steps had last been read from the ring.
    public let stepsReadAt: Date?

    public init(version: Int = 0, stepsReadAt: Date? = nil) {
        self.version = version
        self.stepsReadAt = stepsReadAt
    }

    /// `stepsReadAt` as a wall-clock minute ("2026-11-16T07:42"), the same clock as the dashboard's "today": what
    /// `DashboardWording.activityInProgress` judges.
    public var stepsAsOf: String? { stepsReadAt.map { WallClock.isoMinute($0) } }

    /// Whether last night may still come: a sync runs, or the page with what it brought isn't there yet. `newest`: the phone's own
    /// data version, and `whole`: it was read after the last sync's end. `failed`: the page couldn't be read, so nothing comes.
    public func waits(for newest: Int, whole: Bool, syncing: Bool, failed: Bool) -> Bool {
        syncing || (!failed && !isLast(newest, whole: whole))
    }

    /// Whether the page has all that the last sync brought.
    public func isLast(_ newest: Int, whole: Bool) -> Bool { whole && version == newest }
}
