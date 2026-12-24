// BatteryRing: which stored battery readings are the current ring's.
import Foundation

/// Which ring this phone has now, for the battery card. Each reading is stored with a number (`RingDatabase.batterySource`):
/// 1 for a phone's first ring, and after a change of ring the second in which that ring's first sync started, so two phones
/// don't give the same number and a restored backup can't pass for this phone's ring.
public struct BatteryRing: Equatable, Sendable {
    /// No number is higher. Leaves room above any second of the calendar the app can store.
    static let highest = 999_999_999_999

    /// This phone's own number, kept in the app's settings. Nil until a change of ring or a first battery reading: until
    /// then the phone has none of its own, and the highest number a restored backup brought counts.
    public var number: Int?
    /// Another ring was chosen and no sync has started since. It has no reading yet, whatever is stored.
    public var changed: Bool

    public init(number: Int? = nil, changed: Bool = false) {
        self.number = number
        self.changed = changed
    }

    /// The number to store a sync's readings with; `stored` is `RingDatabase.latestBatteryRing`. After a change of ring it
    /// is a new one, higher than every other.
    public mutating func startSync(at now: Int, stored: Int) -> Int {
        guard changed else { return number ?? stored }
        let new = min(max(now, stored + 1, (number ?? 1) + 1), Self.highest)
        self = BatteryRing(number: new)
        return new
    }

    /// After a sync that stored a battery reading with `ring`: from now on that is this phone's number.
    public mutating func stored(_ ring: Int) {
        if number == nil { number = ring }
    }
}
