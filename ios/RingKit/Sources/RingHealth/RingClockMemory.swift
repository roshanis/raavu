// RingHealth: what the phone keeps about the ring's clock between syncs (issue 191): the clock-set log
// (`ClockSetLog`), the day of the last clock set the ring took, the UTC offset it had, and whether the ring's clock
// is known to keep that offset. Pure, so the app's handling of each clock write (written, then settled) is tested as
// one sequence; the app keeps them in its own UserDefaults (the log under `ClockSetLog.key`, the others under its
// clock keys).
import RingTime

public struct RingClockMemory: Equatable, Sendable {
    /// The clock-set log's texts, oldest first.
    public var log: [String]
    /// "YYYY-MM-DD" of the last clock set the ring took.
    public var day: String?
    /// The phone's UTC offset at that clock set.
    public var offsetSeconds: Int?
    /// The ring's clock may keep another zone than `offsetSeconds`: another ring was chosen, or a clock set with
    /// another offset got no clear answer. A full or today-only sync then sets the clock again.
    public var zoneOpen: Bool

    /// The last set was for another ring. Its log still places earlier readings.
    public var anotherRing: Bool

    public init(log: [String] = [], day: String? = nil, offsetSeconds: Int? = nil,
                zoneOpen: Bool = false, anotherRing: Bool = false) {
        self.log = log
        self.day = day
        self.offsetSeconds = offsetSeconds
        self.zoneOpen = zoneOpen || anotherRing
        self.anotherRing = anotherRing
    }

    /// The UTC offset the ring's clock keeps; nil when it is not known.
    public var ringOffsetSeconds: Int? { zoneOpen ? nil : offsetSeconds }

    /// What to keep after a clock write, from what was kept before that write (not from what an earlier callback of the
    /// same write left): `wall` and `offset` are what it wrote, `kept` is `ClockWrite.kept`. A set the ring took goes
    /// in the log as `ClockSetLog.recording` puts it, with its day and offset. One it rejected changes nothing, and
    /// one with no answer leaves the zone open even for a same-zone retry.
    public func applying(wall: WallSecond, offset: Int?, kept: (took: Bool, sure: Bool)) -> RingClockMemory {
        var out = self
        if !kept.sure { out.zoneOpen = true }
        guard kept.took else { return out }
        out.anotherRing = false
        if kept.sure { out.zoneOpen = offset == nil }
        if let entry = offset.flatMap({ ClockSet(wall: wall, secondsFromGMT: $0) }) {
            out.log = ClockSetLog.recording(entry, to: log, lastSetDay: day, lastSetOffset: offsetSeconds)
        }
        out.day = wall.minute.ringDay.iso
        out.offsetSeconds = offset
        return out
    }
}
