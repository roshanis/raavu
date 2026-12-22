// Issue 206. Only the activity reply carries a calendar date for "n days ago".
// Keep the date it demonstrates separate from the offset suggested by a clock set.
import Foundation
import RingKit

extension PhoneTime {
    func projected(in offset: Int?) -> WallSecond {
        let shift = RingClockZone.differenceSeconds(ring: offset, phone: offsetSeconds)
        return WallSecond(secondsSince1970: wall.secondsSince1970 + Int64(shift)) ?? wall
    }

    /// An offset consistent with this date, in order of preference. A date can disprove
    /// an offset. It cannot tell us a new time zone to remember between syncs.
    func projection(for day: RingDay, hint: Int?) -> Int? {
        guard let phone = offsetSeconds, RingClockZone.valid(phone) else { return nil }
        if let hint, RingClockZone.valid(hint), projected(in: hint).minute.ringDay == day { return hint }
        if wall.minute.ringDay == day { return phone }
        return stride(from: RingClockZone.offsets.lowerBound, through: RingClockZone.offsets.upperBound, by: 900)
            .filter { projected(in: $0).minute.ringDay == day }
            .min { abs($0 - phone) < abs($1 - phone) }
    }

    /// The only boundaries where another civil zone could have rolled over since
    /// the last dated slot. Used to wait for the next activity reply before publishing.
    var quarter: Int64 { (wall.secondsSince1970 - Int64(offsetSeconds ?? 0)) / 900 }
}

extension RingClockZone {
    static func valid(_ seconds: Int) -> Bool { offsets.contains(seconds) && seconds % 900 == 0 }
}

/// Only framing and timestamps at the link. Read the contents after recording the batch.
struct TimedReply {
    let command: RingCommand
    let sent: PhoneTime
    let packets: [[UInt8]]
    let times: [PhoneTime]
    let step: Int

    var receipt: PhoneTime { times.first ?? sent }
    var lastData: PhoneTime {
        switch command {
        case .hrv, .stress:
            guard let i = packets.lastIndex(where: { $0.count > 1 && $0[1] != 0xff }) else { return receipt }
            return times[i]
        default: return times.last ?? receipt
        }
    }

    /// A suffix whose date might differ stays raw. Ingest reassembles only complete
    /// frames from the safe prefix, including when the next frame began in the same chunk.
    func safeCount(offset: Int?) -> Int {
        let day = sent.projected(in: offset).minute.ringDay
        guard let cut = times.firstIndex(where: { $0.projected(in: offset).minute.ringDay != day }) else {
            return packets.count
        }
        switch command {
        case .hrv, .stress:
            // A UART FF ends the series without supplying any slots.
            return packets[cut...].allSatisfy { $0.count > 1 && $0[1] == 0xff } ? packets.count : cut
        default: return cut
        }
    }
}

struct PullDates {
    var lastEvidence: PhoneTime?
    var observed: RingDay?
    var conflict = false
    var invalidated = false
    var pending: [TimedReply] = []
    var asked: Set<RingDay> = []

    /// Only after raw storage. Decoding, plausibility and the future check are
    /// the same as for ingestion. Reject dates no civil offset could produce.
    static func activityDays(_ rows: [StepRow], ago: Int, receipt: PhoneTime, hint: Int?) -> Set<RingDay> {
        Set(RingIngestor.plausibleSteps(rows).compactMap { slot in
            guard let day = slot.start.ringDay.adding(days: ago) else { return nil }
            let zone = receipt.projection(for: day, hint: hint)
            let at = receipt.projected(in: zone).minute
            guard at.ringDay == day,
                  !RingIngestor.notFuture([slot], at: at, when: { $0.start }).isEmpty else { return nil }
            return day
        })
    }

    /// If both dates are possible, ask first for days common to the two weeks.
    /// Reserve the edge dates until activity settles which week to ask for.
    func nextHeartDay(today: RingDay, phone: RingDay, full: Bool) -> RingDay? {
        guard full else { return observed == nil ? phone : today }
        let left = Self.week(today).filter { !asked.contains($0) }
        if observed == nil, phone != today {
            let other = Self.week(phone)
            if let common = left.first(where: other.contains) { return common }
            // Neither week was demonstrated. Preserve the phone's coverage.
            return other.first { !asked.contains($0) }
        }
        return left.first
    }

    static func week(_ day: RingDay) -> [RingDay] {
        (0...6).compactMap { day.adding(days: -$0) }
    }
}

/// The Bluetooth link executes the last check on its serial queue after the
/// readiness wait. The engine reads this value only after write returns.
final class SendStamp: @unchecked Sendable {
    private let lock = NSLock()
    private var time: PhoneTime?
    func mark(_ value: PhoneTime) { lock.lock(); time = value; lock.unlock() }
    var value: PhoneTime? { lock.lock(); defer { lock.unlock() }; return time }
}
