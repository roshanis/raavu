// RingDiaryCore: what a page on Today was read from. A sync says what it brought a moment before the page with it is there, so a
// page goes by its own: "0" must not show for steps that are read, but not on the page yet.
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

    /// Whether last night may still come: a sync runs, or the page with what it brought isn't there yet. `newest`: the phone's own
    /// data version, and `whole`: it was read after the last sync's end. `failed`: the page couldn't be read, so nothing comes.
    public func waits(for newest: Int, whole: Bool, syncing: Bool, failed: Bool) -> Bool {
        syncing || (!failed && !isLast(newest, whole: whole))
    }

    /// Whether the page has all that the last sync brought.
    public func isLast(_ newest: Int, whole: Bool) -> Bool { whole && version == newest }
}
