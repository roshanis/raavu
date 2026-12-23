// RingSync: what iOS holds connected on this phone, as far as the pinned ring is concerned, and how the
// link looks for the ring because of it. Kept apart from CoreBluetooth so the rules are tested on Linux;
// `CoreBluetoothLink` and `FakeRing` both decide with these functions.
// Source of truth: docs/PROTOCOL.md §9 (a ring held by the system stops advertising) and the iPhone
// plan's "Sync design" (the system-hold detector).
import Foundation

/// A peripheral with the UART service that the system holds connected to this phone, as the link sees it:
/// this phone's identifier for it and the name iOS knows. Asking for these reads nothing from any ring.
public struct HeldPeripheral: Equatable, Sendable {
    public let id: UUID
    public let name: String?

    public init(id: UUID, name: String?) {
        self.id = id
        self.name = name
    }
}

/// What iOS holds connected on this phone, as far as the pinned ring is concerned.
public enum SystemHold: Equatable, Sendable {
    /// No ring is held (or Bluetooth is not on).
    case none
    /// The pinned ring, by this phone's identifier: iOS has it paired to this phone. Normal; the app
    /// syncs through this link. Another ring held at the same time does not change that.
    case pinned(UUID)
    /// A ring that is not the pinned one, or any ring when the pin has no identifier for this phone:
    /// another ring is paired to this phone.
    case anotherRing

    /// Sorts what the system holds. The pinned ring is found only by the pin's identifier, never by name.
    /// Other peripherals count only when their name is this ring model's (R0…, R1…, COLMI Ring…); anything else (a
    /// keyboard, headphones) is ignored.
    public static func classify(pinID: UUID?, held: [HeldPeripheral]) -> SystemHold {
        if let pinID, held.contains(where: { $0.id == pinID }) { return .pinned(pinID) }
        return held.contains(where: { RingCandidate.looksLikeRing(name: $0.name) }) ? .anotherRing : .none
    }

    /// The system-hold detector's answer after a sync: a hold is a problem only when the sync did not
    /// reach the pinned ring and another ring is held. The pinned ring held by iOS is never a problem.
    public static func isProblem(reachedPinnedRing: Bool, now hold: SystemHold) -> Bool {
        !reachedPinnedRing && hold == .anotherRing
    }

    /// The error a connect that never reached the pinned ring ends with, given what was held when it
    /// started: another ring paired to this phone, or just not found (also what a ring the Mac holds
    /// looks like: it doesn't advertise).
    public var notFoundError: RingLinkError {
        self == .anotherRing ? .heldBySystem : .ringNotFound
    }
}

/// One search for the pinned ring: what it has seen, which device it goes to, and why it ended without a
/// connection. `CoreBluetoothLink` and `FakeRing` both decide with it. Each connect starts a new one.
public struct PinnedSearch: Equatable, Sendable {
    public let pin: RingPin
    /// The pinned ring itself advertised, so the search is over and a connection to it is being made.
    public private(set) var foundPinned = false
    /// The pinned ring's address was seen on a device this phone does not know as that ring.
    public private(set) var sawLookalike = false

    public init(pin: RingPin) { self.pin = pin }

    /// Takes one advertisement. True only when this advertisement is the pinned ring's (`RingPin.sighting`),
    /// the one device to connect to; what came before never changes the answer (`foundPinned` keeps that, for
    /// the error). A lookalike is noted and the search goes on: the pinned ring may still turn up.
    public mutating func take(address: RingAddress?, peripheralID: UUID) -> Bool {
        switch pin.sighting(address: address, peripheralID: peripheralID) {
        case .pinned:
            foundPinned = true
            return true
        case .lookalike:
            sawLookalike = true
            return false
        case .other:
            return false
        }
    }

    /// The error when the time runs out. A lookalike is the reason only if the pinned ring never turned up:
    /// once it has, the phone knows it, and a slow connection is a reason to try again, not to choose the
    /// ring again. Another ring held by iOS comes first, as without a lookalike.
    public func timeoutError(hold: SystemHold) -> RingLinkError {
        hold.notFoundError == .ringNotFound && sawLookalike && !foundPinned ? .ringNotRecognised : hold.notFoundError
    }
}

/// How `connect` looks for the pinned ring.
public enum ConnectRoute: Equatable, Sendable {
    /// iOS holds the pinned ring: connect to that peripheral, which completes at once.
    case systemLink(UUID)
    /// Scan for the pinned ring's advertisement. With this phone's identifier for the ring, also connect
    /// by that identifier at the same time, with no options. That connect completes when iOS brings its
    /// own link to the ring back (after the ring comes back into range, Bluetooth is turned back on, or
    /// the Mac lets it go): the ring stops advertising then, so the scan alone would never see it.
    case scan(alsoConnectTo: UUID?)

    /// The route for `pin`, given what the system holds when the connect starts.
    public static func plan(pin: RingPin, hold: SystemHold) -> ConnectRoute {
        if case .pinned(let id) = hold { return .systemLink(id) }
        return .scan(alsoConnectTo: pin.peripheralID)
    }
}
