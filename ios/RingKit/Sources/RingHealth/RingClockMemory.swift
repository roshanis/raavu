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

    public init(log: [String] = [], day: String? = nil, offsetSeconds: Int? = nil, zoneOpen: Bool = false) {
        self.log = log
        self.day = day
        self.offsetSeconds = offsetSeconds
        self.zoneOpen = zoneOpen
    }

    /// The UTC offset the ring's clock keeps; nil when it is not known.
    public var ringOffsetSeconds: Int? { zoneOpen ? nil : offsetSeconds }

    /// What to keep after a clock write, from what was kept before that write (not from what an earlier callback of the
    /// same write left): `wall` and `offset` are what it wrote, `kept` is `ClockWrite.kept`. A set the ring took goes
    /// in the log as `ClockSetLog.recording` puts it, with its day and offset. One it rejected changes nothing, and
    /// one with no answer only opens the zone, unless it wrote the offset the ring's clock keeps already.
    public func applying(wall: WallSecond, offset: Int?, kept: (took: Bool, sure: Bool)) -> RingClockMemory {
        var out = self
        if !kept.sure { out.zoneOpen = ringOffsetSeconds == nil || ringOffsetSeconds != offset }
        guard kept.took else { return out }
        if kept.sure { out.zoneOpen = false }
        if let entry = offset.flatMap({ ClockSet(wall: wall, secondsFromGMT: $0) }) {
            out.log = ClockSetLog.recording(entry, to: log, lastSetDay: day, lastSetOffset: offsetSeconds)
        }
        out.day = wall.minute.ringDay.iso
        out.offsetSeconds = offset
        return out
    }
}
