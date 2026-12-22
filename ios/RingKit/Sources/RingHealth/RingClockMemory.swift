// RingHealth: what the phone keeps about the ring's clock between syncs (issue 191): the clock-set log
// (`ClockSetLog`), the day of the last clock set the ring took and the UTC offset its clock keeps. Pure, so the
// app's handling of each clock write (written, then settled) is tested as one sequence; the app keeps the three in
// its own UserDefaults (the log under `ClockSetLog.key`, the others under its clock keys).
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

    /// After a clock write the sync passed on: `wall` and `offset` are what it wrote, `kept` what to keep
    /// (`ClockWrite.kept`). The log's seed from the day and offset kept before the log existed
    /// (`ClockSetLog.recording`) is taken in at the first write passed on, before these change; the write itself goes
    /// in once the ring took it.
    public func applying(wall: WallSecond, offset: Int?,
                         kept: (day: String?, offsetSeconds: Int?, log: Bool)) -> RingClockMemory {
        var log = self.log
        if let entry = offset.flatMap({ ClockSet(wall: wall, secondsFromGMT: $0) }) {
            let after = ClockSetLog.recording(entry, to: log, lastSetDay: day, lastSetOffset: offsetSeconds)
            // Not taken, or no answer yet: the seed alone, if one went in.
            log = kept.log ? after : log.isEmpty ? Array(after.dropLast()) : log
        }
        return RingClockMemory(log: log, day: kept.day, offsetSeconds: kept.offsetSeconds)
    }
}
