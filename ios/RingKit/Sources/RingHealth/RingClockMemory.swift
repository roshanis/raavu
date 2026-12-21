// RingHealth: what the phone keeps about the ring's clock between syncs (issue 191): the clock-set log
// (`ClockSetLog`), the day of the last clock set the ring took, and the UTC offset its clock is taken to
// keep. Pure, so the app's handling of each clock write (written, then settled) is tested as one sequence;
// the app keeps the three in its own UserDefaults (the log under `ClockSetLog.key`, the day and offset
// under its two clock keys).
import RingTime

public struct RingClockMemory: Equatable, Sendable {
    /// The clock-set log's texts, oldest first.
    public var log: [String]
    /// "YYYY-MM-DD" of the last clock set the ring took; nil: the next full sync sets the clock again.
    public var day: String?
    /// The UTC offset the ring's clock is taken to keep; nil when none is known.
    public var offsetSeconds: Int?

    public init(log: [String] = [], day: String? = nil, offsetSeconds: Int? = nil) {
        self.log = log
        self.day = day
        self.offsetSeconds = offsetSeconds
    }

    /// With no offset kept, the phone's now: the ring's clock is taken to keep the phone's zone when it is
    /// first seen, and that stays the zone it keeps until a clock write changes it, so a sync that fails,
    /// or a clock set the ring rejects, does not lose it.
    public func assuming(phoneOffset: Int?) -> RingClockMemory {
        guard offsetSeconds == nil, let phoneOffset, abs(phoneOffset) <= ClockSet.maxOffset else { return self }
        var memory = self
        memory.offsetSeconds = phoneOffset
        return memory
    }

    /// After a clock write the sync passed on: `wall` and `offset` are what it wrote, `kept` what to keep
    /// (`ClockWrite.kept`: the day, the offset, and whether it goes in the log). The log's seed from the
    /// day and offset kept before the log existed (`ClockSetLog.seed`) is taken in at the first write,
    /// while they are still the old ones, so a write that changes them first (or is rejected) cannot lose
    /// it. Then a set the ring took is logged with its day and offset; any other write keeps the offset
    /// `kept` gives and clears the day, so the next full sync sets the clock again.
    public func applying(wall: WallSecond, offset: Int?,
                         kept: (day: String?, offsetSeconds: Int?, log: Bool)) -> RingClockMemory {
        var memory = self
        if memory.log.isEmpty, let seed = ClockSetLog.seed(lastSetDay: day, lastSetOffset: offsetSeconds) {
            // Only when the seed came first in real time (as `ClockSetLog.recording`).
            let written = offset.flatMap { ClockSet(wall: wall, secondsFromGMT: $0) }
            if written.map({ seed.moment < $0.moment }) ?? true {
                memory.log = ClockSetLog.appending(seed, to: [])
            }
        }
        if kept.log, let keptOffset = kept.offsetSeconds {
            if let entry = ClockSet(wall: wall, secondsFromGMT: keptOffset) {
                memory.log = ClockSetLog.appending(entry, to: memory.log)
            }
            memory.day = kept.day
            memory.offsetSeconds = keptOffset
            return memory
        }
        memory.day = nil
        memory.offsetSeconds = kept.offsetSeconds
        return memory
    }
}
