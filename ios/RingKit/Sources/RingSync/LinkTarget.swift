// RingSync: which peripheral the Bluetooth link is for, kept free of any Bluetooth framework so the rule is
// tested on every platform. iOS can report a connection late: the pending connect to the ring chosen before may
// finish after the person has tapped another ring. That must never count as the tapped ring's answer.
import Foundation

public struct LinkTarget: Equatable, Sendable {
    /// What a finished connection means to the link.
    public enum Answer: Equatable, Sendable {
        /// The ring a search waits for.
        case reached
        /// The pending connect came through: the ring is in range.
        case cameIntoRange
        /// Another ring, or a connection nobody waits for: let it go.
        case notWanted
    }

    /// The only peripheral whose connection counts. Nil before there is one.
    public private(set) var id: UUID?

    public init() {}

    /// The link now works with this peripheral.
    public mutating func adopt(_ id: UUID) { self.id = id }

    /// A search for `pin` starts. True when the peripheral held so far is not the pinned ring: it stops
    /// counting here, and the link lets it go. A pin without an identifier can't be matched, so it goes too.
    public mutating func startSearch(for pin: RingPin) -> Bool {
        guard let id, id != pin.peripheralID else { return false }
        self.id = nil
        return true
    }

    /// iOS reports a connection to `id`.
    public func connected(_ id: UUID, searching: Bool, pending: Bool) -> Answer {
        guard id == self.id else { return .notWanted }
        if searching { return .reached }
        return pending ? .cameIntoRange : .notWanted
    }
}
