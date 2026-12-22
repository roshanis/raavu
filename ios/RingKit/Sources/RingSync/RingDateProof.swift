// RingSync: which date the ring is on, when the zone its clock keeps is not known for sure (issue 191).
// Source of truth: docs/PROTOCOL.md §4 (days_ago counts back from the ring's current date) and §6.1 (each
// activity slot carries its date).
//
// The ring gives HRV, stress, sleep, SpO2 and temperature only as "days ago". An activity reply for n days ago
// shows the ring's date at that moment; that the phone's date is the same shows nothing about the next moment,
// because the ring's midnight can come at another time than the phone's. So each reply is dated on its own:
//   - between two activity replies that show the same date, the ring's date was that one; or
//   - no zone's midnight can lie between the reply and an activity reply. Zones are whole quarter hours
//     apart, so a ring set by a phone passes midnight only near a quarter hour of the phone's clock.
// Once two activity replies showed different dates, nothing more is dated in that sync.
import RingTime

/// The dates one sync's activity replies showed.
struct RingDateProof {
    /// How far the ring's clock may have drifted from the phone that set it, in seconds.
    static let driftSeconds: Int64 = 120

    /// One activity reply: the ring's date it showed, and the phone's time before its request and at its last packet.
    struct Evidence: Equatable {
        var day: RingDay
        var from: PhoneTime
        var to: PhoneTime
    }

    private(set) var last: Evidence?
    /// Two replies showed different dates: the ring's midnight passed during the pull.
    private(set) var moved = false

    /// Takes one more activity reply. Returns whether the one before it showed the same date, so every reply
    /// between the two is dated by it.
    mutating func add(_ evidence: Evidence) -> Bool {
        let before = last
        last = evidence
        guard let before else { return false }
        if before.day != evidence.day { moved = true }
        return !moved
    }

    /// One reply's saved slots carried several dates: they show none, and nothing more is dated in this sync.
    mutating func conflict() { moved = true }

    /// The ring's date from `from` to `to`, by the last activity reply alone.
    func day(from: PhoneTime, to: PhoneTime) -> RingDay? {
        guard !moved, let last, Self.noMidnight(between: last.from, and: to), Self.noMidnight(between: last.from, and: from) else { return nil }
        return last.day
    }

    /// Whether no zone's midnight can lie between two moments. Compared in UTC, where a change of the phone's
    /// zone does not show; every zone is a whole number of quarter hours from UTC. False when an offset is
    /// missing or not a real one.
    static func noMidnight(between a: PhoneTime, and b: PhoneTime) -> Bool {
        guard let x = utc(a), let y = utc(b) else { return false }
        return quarter(min(x, y) - driftSeconds) == quarter(max(x, y) + driftSeconds)
    }

    /// How far to move the phone's clock at `now`, in minutes, so it shows `day`: `assumed` when that does,
    /// else the smallest whole number of quarter hours (enough to date by; the ring's true zone can be further
    /// off). Nil when no zone (UTC-12 to UTC+14) shows that date at `now`: the ring's clock is not one a phone set.
    static func ringMinutes(at now: PhoneTime, on day: RingDay, assumed: Int) -> Int? {
        let wall = now.wall.minute
        func real(_ minutes: Int) -> Bool {
            guard let phone = now.offsetSeconds else { return true }
            return realOffsets.contains(phone) && zones.contains(phone + minutes * 60)
        }
        if real(assumed), wall.adding(minutes: assumed)?.ringDay == day { return assumed }
        let start = (day.daysSince1970 - wall.ringDay.daysSince1970) * 1440 - wall.minuteOfDay
        // The day runs from `start` to `end` minutes from now.
        let end = start + 1439
        let minutes = start > 0 ? (start + 14) / 15 * 15 : end < 0 ? -((-end + 14) / 15 * 15) : 0
        guard abs(minutes) <= RingClockZone.maxDifferenceSeconds / 60 else { return nil }
        return real(minutes) ? minutes : nil
    }

    /// How far the ring's clock can be ahead of the phone's, in minutes: a ring at UTC+14.
    static func mostRingMinutes(at now: PhoneTime) -> Int {
        guard let phone = now.offsetSeconds, zones.contains(phone) else { return RingClockZone.maxDifferenceSeconds / 60 }
        return (zones.upperBound - phone) / 900 * 15
    }

    /// The zones there are, in seconds from UTC.
    static let zones = -12 * 3600...14 * 3600
    private static let realOffsets = -RingClockZone.maxOffsetSeconds...RingClockZone.maxOffsetSeconds

    private static func utc(_ time: PhoneTime) -> Int64? {
        guard let offset = time.offsetSeconds, realOffsets.contains(offset) else { return nil }
        return time.wall.secondsSince1970 - Int64(offset)
    }

    private static func quarter(_ seconds: Int64) -> Int64 {
        seconds >= 0 ? seconds / 900 : -((-seconds + 899) / 900)
    }
}
