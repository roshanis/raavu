// Issue 206. Only the activity reply carries a calendar date for "n days ago".
// Keep the date it demonstrates separate from the offset suggested by a clock set.
import Foundation
import RingKit

extension PhoneTime {
    func projected(in offset: Int?) -> WallSecond {
        let shift = RingClockZone.differenceSeconds(ring: offset, phone: offsetSeconds)
        return WallSecond(secondsSince1970: wall.secondsSince1970 + Int64(shift)) ?? wall
    }

    /// Encode a demonstrated day at this single instant for the receipt-time
    /// cutoff, replay label or heart-rate guard. Never advance this value to
    /// another instant. A date does not establish a time of day.
    func labelTime(for day: RingDay, hint: Int?) -> WallSecond? {
        if let hint, RingClockZone.valid(hint), projected(in: hint).minute.ringDay == day {
            return projected(in: hint)
        }
        if wall.minute.ringDay == day { return wall }
        guard let phone = offsetSeconds, RingClockZone.valid(phone) else { return nil }
        let zones = RingClockZone.offsets
        let direction = day > wall.minute.ringDay ? 1 : -1
        let edge = direction > 0 ? zones.upperBound : zones.lowerBound
        for offset in stride(from: phone, through: edge, by: direction * 900) {
            let time = projected(in: offset)
            if time.minute.ringDay == day { return time }
        }
        // A fast UTC+14 or slow UTC-12 ring can be on a day no civil
        // zone has reached. Only if drift explains it, encode one more
        // quarter in the receipt label. Never save that as a clock zone.
        let limit = projected(in: edge).secondsSince1970
        let margin = Int64(direction) * RingClockZone.driftSeconds
        guard WallSecond(secondsSince1970: limit + margin)?.minute.ringDay == day,
              abs(edge + direction * 900 - phone) <= RingLabel.maxRingMinutes * 60 else { return nil }
        return WallSecond(secondsSince1970: limit + Int64(direction * 900))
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
    var evidenceAgo: Int?
    var observed: RingDay?
    /// After a contradiction the only reliable clock information is a date.
    /// Relative data needs matching observations on both sides.
    var dateOnly = false
    /// A single 43 may belong to the previous request. Check an unexpected
    /// switch once, before choosing another heart-rate day.
    var candidate: RingDay?
    var reread: [RingCommand] = []
    var conflict = false
    var invalidated = false
    var pending: [TimedReply] = []
    var asked: Set<RingDay> = []

    /// A previous activity response can arrive in the next request's slot.
    /// Only a repeated one-day advance that fits a real midnight can win.
    /// Prefer the saved zone and phone. A ring set by another device can
    /// also catch up to the phone's date in a third zone. Do not use that
    /// exception to move beyond both clocks on a duplicated late reply.
    func couldAdvance(to day: RingDay, at now: PhoneTime, hint: Int?) -> Bool {
        guard let previous = observed, day == previous.adding(days: 1), let lastEvidence else { return false }
        let margin = RingClockZone.driftSeconds
        func spans(_ offset: Int?) -> Bool {
            let first = lastEvidence.projected(in: offset).secondsSince1970 - margin
            let last = now.projected(in: offset).secondsSince1970 + margin
            return first < day.timegm && day.timegm <= last
        }
        if !dateOnly {
            if spans(hint) || spans(now.offsetSeconds) { return true }
            guard day == now.wall.minute.ringDay else { return false }
        }
        return stride(from: RingClockZone.offsets.lowerBound, through: RingClockZone.offsets.upperBound,
                      by: 900).contains { spans($0) }
    }

    /// Only after raw storage. Decoding, plausibility and the future check are
    /// the same as for ingestion. Reject dates no civil offset could produce.
    static func activityDays(_ rows: [StepRow], ago: Int, receipt: PhoneTime, hint: Int?) -> Set<RingDay> {
        Set(RingIngestor.plausibleSteps(rows).compactMap { slot in
            guard let day = slot.start.ringDay.adding(days: ago) else { return nil }
            guard let at = receipt.labelTime(for: day, hint: hint)?.minute,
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
