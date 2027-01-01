// RingSync: which ring is "my ring". The ring is identified at runtime only, from its advertisement or,
// once iOS has paired it to this phone, from the system's link to it, and the choice is kept in the
// app's own storage (UserDefaults), never in the repository.
// Source of truth: docs/PROTOCOL.md §9 (advertising: service FEE7, manufacturer data under company id
// 0x1234 whose bytes are FE E7 followed by the device's address) and RingProtocol's `RingBLE`.
import Foundation
import RingProtocol

/// A ring's 6-byte device address, as its advertisement carries it.
public struct RingAddress: Hashable, Sendable, Codable {
    public let bytes: [UInt8]

    /// Nil unless exactly 6 bytes.
    public init?(bytes: [UInt8]) {
        guard bytes.count == 6 else { return nil }
        self.bytes = bytes
    }

    /// Upper-case hex pairs joined by ":". Kept in app storage; never logged and never written to a file
    /// that leaves the phone.
    public var text: String { RingHex.string(bytes, separator: ":").uppercased() }

    /// Parses `text` as written by `text` (any letter case, ":" or "-" or no separator).
    public init?(text: String) {
        let hex = text.filter { $0 != ":" && $0 != "-" }
        guard let bytes = RingHex.bytes(hex) else { return nil }
        self.init(bytes: bytes)
    }
}

/// Reads the ring's advertisement (§9).
public enum RingAdvertisement {
    /// The device address in the advertisement's manufacturer data, or nil when the data is not this
    /// ring model's. CoreBluetooth hands the manufacturer data over with the 16-bit company id first, in
    /// little-endian order, so a ring's data reads `34 12 FE E7` and then the six address bytes.
    public static func address(fromManufacturerData data: [UInt8]) -> RingAddress? {
        let prefix = RingBLE.manufacturerDataPrefix
        let start = 2 + prefix.count
        guard data.count >= start + 6 else { return nil }
        let company = UInt16(data[0]) | UInt16(data[1]) << 8
        guard company == RingBLE.manufacturerCompanyID, Array(data[2..<start]) == prefix else { return nil }
        return RingAddress(bytes: Array(data[start..<(start + 6)]))
    }

    /// The same for Foundation `Data` (CoreBluetooth's `CBAdvertisementDataManufacturerDataKey`).
    public static func address(fromManufacturerData data: Data) -> RingAddress? {
        address(fromManufacturerData: [UInt8](data))
    }
}

/// A ring for the "choose your ring" list: one seen advertising, or one iOS has paired to this phone
/// and holds connected (a ring held that way does not advertise, so a scan alone never finds it).
public struct RingCandidate: Hashable, Sendable, Identifiable {
    /// This phone's identifier for the peripheral (CoreBluetooth gives each app its own). Runtime only.
    public let peripheralID: UUID
    /// The address from the manufacturer data; nil when the advertisement had none, and for a ring that
    /// is paired to this phone (it does not advertise, so its address is not seen).
    public let address: RingAddress?
    /// The advertised name, or the name iOS knows for a paired ring.
    public let name: String?
    /// Signal strength in dBm; closer rings read higher. Zero for a paired ring (not measured).
    public let rssi: Int
    /// iOS has paired this ring to this phone and holds it connected ("Paired to this iPhone").
    public let pairedToThisPhone: Bool

    public init(peripheralID: UUID, address: RingAddress?, name: String?, rssi: Int,
                pairedToThisPhone: Bool = false) {
        self.peripheralID = peripheralID
        self.address = address
        self.name = name
        self.rssi = rssi
        self.pairedToThisPhone = pairedToThisPhone
    }

    public var id: UUID { peripheralID }

    /// The pin to keep when the owner picks this ring. A ring seen advertising is pinned by the address
    /// in its advertisement (with this phone's identifier for it); a ring paired to this phone is pinned
    /// by this phone's identifier only, since its address is not seen. Nil for an advertisement without
    /// an address that is not a paired ring: nothing could prove later that it is the same ring.
    public var pin: RingPin? {
        if let address { return RingPin(address: address, peripheralID: peripheralID) }
        if pairedToThisPhone { return RingPin(address: nil, peripheralID: peripheralID) }
        return nil
    }

    /// Whether a name is this ring model's: the rings name themselves R0… or R1… (R02, R06, R09, R10, …).
    /// `SystemHold` goes by it: a sync that missed the chosen ring counts such a device as another ring held, and
    /// waits longer before it tries again. So it stays narrow; the list goes by `canBeListed`.
    public static func looksLikeRing(name: String?) -> Bool {
        guard let name = name?.trimmingCharacters(in: .whitespacesAndNewlines) else { return false }
        return name.hasPrefix("R0") || name.hasPrefix("R1")
    }

    /// Whether Choose my ring lists a device iOS holds connected, which has no advertisement to check: the names
    /// above, also with the brand first, and "COLMI Ring" alone or with more words. A new R09 names itself
    /// "COLMI Ring 2". Being listed connects nothing: the person taps, and the services are checked first.
    public static func canBeListed(name: String?) -> Bool {
        if looksLikeRing(name: name) { return true }
        // The brand in any letter case, as `FirstSetup.modelNote` reads it.
        guard let name = name?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() else { return false }
        return name == "COLMI RING" || ["COLMI RING ", "COLMI R0", "COLMI R1"].contains { name.hasPrefix($0) }
    }

    /// A name iOS gives as blank is no name: what the ring advertised then counts.
    private static func given(_ name: String?) -> String? {
        name?.contains { !$0.isWhitespace } == true ? name : nil
    }

    /// The rings iOS holds connected to this phone, for Choose my ring: the pinned ring whatever its name, those
    /// `canBeListed` by name, and those whose ring advertisement (`advertising`) was seen in the same search. Without
    /// the last, a ring iOS took over during the search under another name would be listed as not paired. They carry no address: iOS doesn't give it.
    public static func paired(held: [HeldPeripheral], advertising: [RingCandidate], pinID: UUID?) -> [RingCandidate] {
        held.compactMap { ring in
            let seen = advertising.first { $0.peripheralID == ring.id }
            let name = given(ring.name) ?? seen?.name
            guard ring.id == pinID || seen != nil || canBeListed(name: name) else { return nil }
            return RingCandidate(peripheralID: ring.id, address: nil, name: name, rssi: 0, pairedToThisPhone: true)
        }
    }

    /// The list Choose my ring shows: the rings paired to this phone first (by name), then the rings seen
    /// advertising, nearest first. A ring in both lists is shown once, as paired, keeping the address its
    /// advertisement carried.
    public static func merged(advertising: [RingCandidate], paired: [RingCandidate]) -> [RingCandidate] {
        var seen = Set<UUID>()
        var out: [RingCandidate] = []
        for ring in paired.sorted(by: { ($0.name ?? "", $0.peripheralID.uuidString) < ($1.name ?? "", $1.peripheralID.uuidString) })
        where !seen.contains(ring.peripheralID) {
            seen.insert(ring.peripheralID)
            let advertised = advertising.first { $0.peripheralID == ring.peripheralID }
            out.append(RingCandidate(peripheralID: ring.peripheralID, address: advertised?.address ?? ring.address,
                                     name: given(ring.name) ?? advertised?.name, rssi: advertised?.rssi ?? ring.rssi,
                                     pairedToThisPhone: true))
        }
        // CoreBluetooth reports 127 (or non-negative values) when scan RSSI is unavailable: sort those
        // after genuine negative dBm readings so unknown-signal rings never rank ahead of nearby ones.
        let sortRSSI: (Int) -> Int = { $0 < 0 ? $0 : Int.min }
        for ring in advertising.sorted(by: { sortRSSI($0.rssi) > sortRSSI($1.rssi) }) where !seen.contains(ring.peripheralID) {
            seen.insert(ring.peripheralID)
            out.append(ring)
        }
        return out
    }

    /// `list` with the rings that can be `pin`'s (`isRing`) after the others, and the one that surely is (`isSurely`) last, for a person who asked for another ring: a wrongly chosen ring is
    /// paired by then, and would stand first again.
    public static func chosenLast(_ list: [RingCandidate], pin: RingPin?) -> [RingCandidate] {
        guard let pin else { return list }
        let place = { (ring: RingCandidate) -> Int in
            if ring.pin.map(pin.isSurely) ?? false { return 2 }
            return pin.isRing(address: ring.address, peripheralID: ring.peripheralID) ? 1 : 0
        }
        return (0...2).flatMap { group in list.filter { place($0) == group } }
    }
}

/// What picking a ring from the list does (`RingPin.choice(_:current:)`).
public enum RingChoice: Equatable, Sendable {
    /// Keep this pin.
    case pin(RingPin)
    /// A ring that cannot be shown to be the ring chosen before: keep this pin only
    /// once the person confirms it is the ring they wear.
    case confirm(RingPin)
    /// The ring cannot be pinned (an advertisement without an address that is not a paired ring).
    case cannotPin
}

/// Which listed rings are the pinned ring (`RingPin.match(in:)`).
public enum RingPinMatch: Equatable, Sendable {
    /// None of them.
    case notFound
    /// Exactly this one.
    case one(RingCandidate)
    /// Two or more: the app does not guess, and shows them all by name.
    case several([RingCandidate])
}

/// What a sync's search saw (`RingPin.sighting(address:peripheralID:)`).
public enum RingSighting: Equatable, Sendable {
    /// The chosen ring, as this phone knows it: connect.
    case pinned
    /// The chosen ring's address on a device this phone does not know as that ring: never connected to.
    /// It can be a device copying the address, or the chosen ring after iOS gave it a new identifier (a
    /// new phone). The person chooses the ring again, by hand.
    case lookalike
    /// Another ring.
    case other
}

/// The owner's ring. A ring chosen while it advertised is kept by its address, which every scan checks,
/// and this phone's identifier for it. A ring chosen while iOS held it paired to this phone is kept by
/// this phone's identifier only (its address is not seen then); the address is added once the ring is
/// seen advertising.
public struct RingPin: Hashable, Sendable, Codable {
    /// The address from the ring's advertisement; nil for a ring chosen while paired to this phone.
    public var address: RingAddress?
    /// This phone's identifier for the ring.
    public var peripheralID: UUID?

    public init(address: RingAddress?, peripheralID: UUID? = nil) {
        self.address = address
        self.peripheralID = peripheralID
    }

    private enum CodingKeys: String, CodingKey {
        case address, peripheralID
    }

    /// Reads pins saved by earlier versions (always with an address) and pins of a paired ring (with an
    /// identifier only). A pin with neither names no ring and does not decode.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        address = try container.decodeIfPresent(RingAddress.self, forKey: .address)
        peripheralID = try container.decodeIfPresent(UUID.self, forKey: .peripheralID)
        if address == nil && peripheralID == nil {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath,
                                                    debugDescription: "a pin needs an address or an identifier"))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(address, forKey: .address)
        try container.encodeIfPresent(peripheralID, forKey: .peripheralID)
    }

    /// Whether an advertisement's manufacturer data belongs to this ring. Always false for a pin without
    /// an address: an advertisement is then matched by this phone's identifier (`isRing`).
    public func matches(manufacturerData data: [UInt8]) -> Bool {
        guard let address else { return false }
        return RingAdvertisement.address(fromManufacturerData: data) == address
    }

    /// Whether a ring with this address (nil when not seen) and this phone's identifier is the pinned
    /// ring: by address when both the pin and the ring have one, otherwise by this phone's identifier.
    public func isRing(address seen: RingAddress?, peripheralID id: UUID) -> Bool {
        if let address, let seen { return address == seen }
        guard let peripheralID else { return false }
        return peripheralID == id
    }

    /// What an advertisement seen during a sync's search is, for this pin (promise R3). `.pinned`, the only
    /// one the search connects to, needs this phone's identifier for the chosen ring and, when the pin has
    /// an address, that address too. The address alone is not enough: any device can put it in its
    /// advertisement. iOS gives such a device an identifier of its own, so it is a `.lookalike`.
    public func sighting(address seen: RingAddress?, peripheralID id: UUID) -> RingSighting {
        guard let seen else { return .other }   // not this ring model's advertisement
        if let address, address != seen { return .other }
        if peripheralID == id { return .pinned }
        return address == nil ? .other : .lookalike
    }

    /// Whether `other` can be shown to be the same physical ring as `self`: matching address when both
    /// pins carry one, otherwise matching `peripheralID`. Used to decide whether choosing a ring switches
    /// to a different physical device (resetting device-specific sync state) or re-selects the same one.
    public func isSameRing(as other: RingPin) -> Bool {
        if let a = address, let b = other.address { return a == b }
        if let a = peripheralID, let b = other.peripheralID { return a == b }
        return false
    }

    /// Whether `other` is surely this ring for this phone: the same identifier, and no two known addresses that differ.
    /// Stricter than `isSameRing`: any device can advertise an address, so an equal one alone shows nothing (as in
    /// `sighting`). Decides whether choosing a ring asks first, how its row is marked and whether the saved
    /// time zone is this ring's (`RingZoneBinding`). The sync state goes by
    /// `isSameRing`: starting over makes the next sync read all days again, which after a flight can move more of
    /// them to a wrong date (raavu issue 206).
    public func isSurely(_ other: RingPin) -> Bool {
        if let a = address, let b = other.address, a != b { return false }
        guard let a = peripheralID, let b = other.peripheralID else { return false }
        return a == b
    }

    /// What picking `candidate` from the list does, given the pin kept now.
    ///
    /// - Choosing the ring that is already pinned, now paired to this phone (no address seen), keeps the
    ///   address known from its advertisement, so the ring is still recognised if it advertises again.
    /// - Any ring that can't be shown to be the pinned one (`isSurely`) may be someone else's, and two rings can
    ///   have the same name. The app asks first (`.confirm`) and marks the row. It doesn't depend on the row being
    ///   paired: iOS can take a ring over between the search and the tap.
    public static func choice(_ candidate: RingCandidate, current: RingPin?) -> RingChoice {
        guard var pin = candidate.pin else { return .cannotPin }
        if let current {
            guard current.isSurely(pin) else { return .confirm(pin) }
            if pin.address == nil { pin.address = current.address }
        }
        return .pin(pin)
    }

    /// `choice`, asking before the first ring too: with no ring chosen before, nothing shows whose ring `candidate` is,
    /// and somebody else's can be in the list, also when the person's own isn't.
    public static func firstAsking(_ candidate: RingCandidate, current: RingPin?) -> RingChoice {
        let choice = choice(candidate, current: current)
        if current == nil, case .pin(let pin) = choice { return .confirm(pin) }
        return choice
    }

    /// Whether picking `candidate` needs the person to confirm first (`choice` gives `.confirm`): Choose my
    /// ring says that such a ring may not be the one chosen before.
    public static func needsConfirmation(_ candidate: RingCandidate, current: RingPin?) -> Bool {
        if case .confirm = choice(candidate, current: current) { return true }
        return false
    }

    /// Which of `candidates` are this ring. Two or more is never resolved by guessing.
    public func match(in candidates: [RingCandidate]) -> RingPinMatch {
        let found = candidates.filter { isRing(address: $0.address, peripheralID: $0.peripheralID) }
        switch found.count {
        case 0: return .notFound
        case 1: return .one(found[0])
        default: return .several(found)
        }
    }
}

/// Where the pin is kept on the phone.
public protocol RingPinStore {
    func load() -> RingPin?
    func save(_ pin: RingPin?)
}

/// The pin in the app's UserDefaults, as JSON under one key.
public struct UserDefaultsPinStore: RingPinStore {
    public static let defaultKey = "ringsync.pinned-ring"

    private let defaults: UserDefaults
    private let key: String

    public init(defaults: UserDefaults = .standard, key: String = UserDefaultsPinStore.defaultKey) {
        self.defaults = defaults
        self.key = key
    }

    public func load() -> RingPin? {
        guard let data = defaults.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(RingPin.self, from: data)
    }

    public func save(_ pin: RingPin?) {
        guard let pin, let data = try? JSONEncoder().encode(pin) else {
            defaults.removeObject(forKey: key)
            return
        }
        defaults.set(data, forKey: key)
    }
}

/// A pin kept in memory (tests and previews).
public final class MemoryPinStore: RingPinStore, @unchecked Sendable {
    private let lock = NSLock()
    private var pin: RingPin?

    public init(_ pin: RingPin? = nil) {
        self.pin = pin
    }

    public func load() -> RingPin? {
        lock.lock()
        defer { lock.unlock() }
        return pin
    }

    public func save(_ pin: RingPin?) {
        lock.lock()
        defer { lock.unlock() }
        self.pin = pin
    }
}

/// Local to the phone. An old clock log places Health samples, but only a
/// completed set for this pin can also supply a date hint to the next sync.
public enum RingZoneBinding {
    private static let key = "ringsync.clock-set-pin"
    private static let openKey = "ringsync.clock-zone-open"

    public static func isOpen(for pin: RingPin?, defaults: UserDefaults = .standard) -> Bool {
        guard defaults.object(forKey: openKey) as? Bool == false,
              let pin, let bound = UserDefaultsPinStore(defaults: defaults, key: key).load() else { return true }
        // A ring chosen without an address gets it when it is first seen advertising, and stays the same ring.
        // An equal address alone is not enough: any device can advertise it.
        return pin != bound && !bound.isSurely(pin)
    }

    public static func save(open: Bool, for pin: RingPin?, defaults: UserDefaults = .standard) {
        let store = UserDefaultsPinStore(defaults: defaults, key: key)
        if open || pin == nil {
            defaults.set(true, forKey: openKey)
            store.save(nil)
        } else {
            store.save(pin)
            defaults.set(false, forKey: openKey)
        }
    }
}
