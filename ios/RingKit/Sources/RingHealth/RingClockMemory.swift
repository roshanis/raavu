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
    /// changes them first (or is rejected) cannot lose it. It goes in from the start of that day (or from the second
    /// before the write), because the time of that set was not kept. The write goes in the log as one the ring may
    /// have taken when it is passed on unanswered, and its answer replaces that entry (the ring took it) or takes
    /// it out (rejected). Entries still unanswered take no older ones out of a full log.
    /// `ringDay` (`ClockWrite.ringDay`, nil when the zone before was known): when nothing in this memory places the
    /// ring's times, the days up to it are marked (`ClockSetLog.unknownText`).
    public func applying(wall: WallSecond, offset: Int?,
                         kept: (day: String?, offsetSeconds: Int?, confirmed: Bool, log: Bool, maybe: Bool),
                         ringDay: RingDay? = nil) -> RingClockMemory {
        var log = self.log
        if log.isEmpty, let seed = ClockSetLog.seed(lastSetDay: day, lastSetOffset: offsetSeconds) {
            let written = offset.flatMap { ClockSet(wall: wall, secondsFromGMT: $0) }
            let midnight = seed.wall.secondsSince1970 - 12 * 3600
            let second = min(midnight, written.map { $0.moment - 1 + Int64(seed.secondsFromGMT) } ?? midnight)
            if let start = WallSecond(secondsSince1970: second), let old = ClockSet(wall: start, secondsFromGMT: seed.secondsFromGMT) {
                log = ClockSetLog.appending(old, to: [])
            }
        }
        if let ringDay, offsetSeconds == nil || !Self.places(log) {
            let mark = ClockSetLog.unknownText(through: ringDay)
            if !log.contains(mark) { log.append(mark) }
        }
        if let offset, let write = ClockSet(wall: wall, secondsFromGMT: offset) {
            let unsure = ClockSetLog.unsureText(write)
            log.removeAll { $0 == unsure }
            if kept.log { log = ClockSetLog.appending(write, to: log) }
            if kept.maybe { log = Array((log + [unsure]).suffix(2 * ClockSetLog.keep)) }
        }
        return RingClockMemory(log: log, day: kept.offsetSeconds == nil ? nil : kept.day,
                               offsetSeconds: kept.offsetSeconds, confirmed: kept.confirmed)
    }

    /// The days on the ring's clock whose readings cannot be placed in real time, for `RingClockMap`: up to each
    /// mark's date, and every day while no zone is known (none kept, or only one the ring never took since). What was
    /// sent to Apple Health before stays there.
    public var unknownDays: [ClosedRange<RingDay>] {
        guard let first = RingDay(iso: "1970-01-01"), let end = RingDay(iso: "9999-12-31") else { return [] }
        let seeded = log.isEmpty && ClockSetLog.seed(lastSetDay: day, lastSetOffset: offsetSeconds) != nil
        if offsetSeconds == nil || !(seeded || Self.places(log)) { return [first...end] }
        return ClockSetLog.parseUnknown(log).filter { $0 >= first }.map { first...$0 }
    }

    /// Whether the log's last entry, those never answered left out, is a set the ring took.
    private static func places(_ log: [String]) -> Bool {
        log.last { !$0.hasSuffix("?") }.map { ClockSetLog.parseUnknown([$0]).isEmpty } ?? false
    }
}
