// RingHealth: what the phone keeps about the ring's clock between syncs (issue 191): the clock-set log
// (`ClockSetLog`), the day of the last clock set the ring took, the UTC offset its clock is taken to keep,
// and whether that is known. Pure, so the app's handling of each clock write (written, then settled) is tested as one sequence;
// the app keeps the four in its own UserDefaults (the log under `ClockSetLog.key`, the others under its
// clock keys).
import RingTime

public struct RingClockMemory: Equatable, Sendable {
    /// The clock-set log's texts, oldest first.
    public var log: [String]
    /// "YYYY-MM-DD" of the last clock set the ring took; nil: the next full sync sets the clock again.
    public var day: String?
    /// The UTC offset the ring's clock is taken to keep; nil when none is known.
    public var offsetSeconds: Int?
    /// Whether the ring is known to keep that offset (it took the clock set). One only taken over from the
    /// phone, or written with no answer, is not: the next sync dates by the ring's own date.
    public var confirmed: Bool

    /// `confirmed` nil: from an app that kept only the day and offset, where a kept day means the ring took it.
    public init(log: [String] = [], day: String? = nil, offsetSeconds: Int? = nil, confirmed: Bool? = nil) {
        self.log = log
        self.day = day
        self.offsetSeconds = offsetSeconds
        self.confirmed = offsetSeconds != nil && (confirmed ?? (day != nil))
    }

    /// After a clock write the sync passed on: `wall` and `offset` are what it wrote, `kept` what to keep
    /// (`ClockWrite.kept`). The log's seed from the day and offset kept before the log existed
    /// (`ClockSetLog.seed`) is taken in at the first write, while they are still the old ones, so a write that
    /// changes them first (or is rejected) cannot lose it. A seed that would come after the write (noon of the day
    /// of a morning write) is not true of the hours between; when the zones differ, the old one goes in at the
    /// second before the write instead, so what came before it is not read in the new zone. The write goes in the log as one the ring may
    /// have taken when it is passed on unanswered, and its answer replaces that entry (the ring took it) or
    /// takes it out (rejected). While it has no answer the log may hold one entry more than it keeps, so a
    /// write that is then rejected takes no older entry with it.
    public func applying(wall: WallSecond, offset: Int?,
                         kept: (day: String?, offsetSeconds: Int?, confirmed: Bool, log: Bool, maybe: Bool))
        -> RingClockMemory {
        var log = self.log
        if log.isEmpty, let seed = ClockSetLog.seed(lastSetDay: day, lastSetOffset: offsetSeconds) {
            let written = offset.flatMap { ClockSet(wall: wall, secondsFromGMT: $0) }
            if written.map({ seed.moment < $0.moment }) ?? true {
                log = ClockSetLog.appending(seed, to: [])
            } else if let written, written.secondsFromGMT != seed.secondsFromGMT,
                      let before = WallSecond(secondsSince1970: written.moment - 1 + Int64(seed.secondsFromGMT)),
                      let old = ClockSet(wall: before, secondsFromGMT: seed.secondsFromGMT) {
                log = ClockSetLog.appending(old, to: [])
            }
        }
        if let offset, let write = ClockSet(wall: wall, secondsFromGMT: offset) {
            let unsure = ClockSetLog.unsureText(write)
            log.removeAll { $0 == unsure }
            if kept.log { log = ClockSetLog.appending(write, to: log) }
            if kept.maybe { log = Array(log.suffix(ClockSetLog.keep)) + [unsure] }
        }
        return RingClockMemory(log: log, day: kept.offsetSeconds == nil ? nil : kept.day,
                               offsetSeconds: kept.offsetSeconds, confirmed: kept.confirmed)
    }
}
