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

    /// Is the start of this specific day reachable since the earlier send?
    /// A different device may have set the ring to a third civil offset.
    func spansMidnight(of day: RingDay, since start: PhoneTime, hint: Int?, otherZones: Bool) -> Bool {
        let margin = RingClockZone.driftSeconds
        func spans(_ offset: Int?) -> Bool {
            let first = start.projected(in: offset).secondsSince1970 - margin
            let last = projected(in: offset).secondsSince1970 + margin
            return first < day.timegm && day.timegm <= last
        }
        if spans(hint) || spans(offsetSeconds) { return true }
        return otherZones && stride(from: RingClockZone.offsets.lowerBound,
                                    through: RingClockZone.offsets.upperBound, by: 900).contains { spans($0) }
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

    /// Two different HRV requests can land on one phone date if the
    /// phone crosses midnight without any dated activity from the ring.
    /// Publishing just the earlier one can replace the right day's rows.
    func conflictingPhoneDay(in pending: [TimedReply], hint: Int?) -> Bool {
        guard case .hrv(let ago) = command,
              let day = sent.wall.minute.ringDay.adding(days: -ago) else { return false }
        return pending.contains { other in
            guard case .hrv(let n) = other.command, n > ago,
                  other.sent.wall.minute.ringDay.adding(days: -n) == day,
                  other.sent.projected(in: hint).minute.ringDay != other.sent.wall.minute.ringDay else { return false }
            let data = other.packets.filter { $0.count > 1 && $0[1] != 0xff }
            return !data.isEmpty && data != packets.filter { $0.count > 1 && $0[1] != 0xff }
        }
    }

    /// The documented R09 window, in wire order (2, 1, 0). Use only
    /// complete, checksum-checked day frames. Never infer a rollover
    /// from an empty, partial, duplicated or flat window.
    private var temperatureDays: [[UInt8]]? {
        guard command == .v2(.temperature) else { return nil }
        var frames = BigDataReassembler()
        var days: [[UInt8]] = []
        for chunk in packets {
            for event in frames.append(chunk) {
                guard case .frame(let frame) = event, frame.type == .temperature,
                      frame.payload.count == 50, Int(frame.payload[0]) == 2 - days.count else { return nil }
                days.append(Array(frame.payload.dropFirst()))
            }
        }
        guard !frames.isMidFrame, days.count == 3, Set(days).count == 3 else { return nil }
        return days
    }

    /// Sleep or SpO2 by days ago (docs/PROTOCOL.md 7), from one whole frame.
    private var dayBlocks: [Int: [UInt8]]? {
        guard case .v2(let type) = command, type == .sleep || type == .spo2 else { return nil }
        var frames = BigDataReassembler(), found: [[UInt8]] = []
        for chunk in packets {
            for event in frames.append(chunk) {
                guard case .frame(let frame) = event, frame.type == type else { return nil }
                found.append([UInt8](frame.payload))
            }
        }
        guard !frames.isMidFrame, found.count == 1, let payload = found.first else { return nil }
        var days: [Int: [UInt8]] = [:]
        var at = type == .sleep ? 1 : 0
        while at < payload.count {
            guard at + 1 < payload.count else { return nil }
            let length = type == .sleep ? Int(payload[at + 1]) + 2 : 49
            guard at + length <= payload.count else { return nil }
            days[Int(payload[at]), default: []] += payload[(at + 1)..<(at + length)]
            at += length
        }
        return days
    }

    private var isHRV: Bool {
        if case .hrv = command { return true }
        return false
    }

    /// Without the header and the end.
    private var data: [[UInt8]] {
        guard command == .stress || isHRV else { return packets }
        return packets.filter { $0.count == 16 && $0[1] != 0 && $0[1] != 0xFF }
    }

    /// The 48 half hours of a whole HRV or stress reply (docs/PROTOCOL.md 6.3).
    private var halfHours: [UInt8]? {
        guard data.map({ $0[1] }) == [1, 2, 3, 4] else { return nil }
        return Array(data.flatMap { $0[1] == 1 ? $0[3...14] : $0[2...14] }.prefix(48))
    }

    /// Does the same request, sent again after the ring's midnight, show that this reply was made before it?
    /// Only what the ring can no longer give afterwards needs this.
    func rolledForward(to later: TimedReply) -> Bool {
        switch command {
        case .stress:
            // The new day is only minutes old: readings from 01:00 on that are gone now were the old day's.
            guard let before = halfHours, before.dropFirst(2).contains(where: { $0 != 0 }) else { return false }
            return later.data.isEmpty || later.halfHours?.dropFirst(2).allSatisfy { $0 == 0 } == true
        case .hrv(let ago):
            // "Six days ago" is a day later now. The same readings again would mean that the first reply was too.
            guard ago == 6, let before = halfHours, let after = later.halfHours else { return false }
            return before != after && Set(before).count > 1 && Set(after).count > 1
        case .v2(.temperature): return temperatureRolledForward(to: later)
        default:
            // Each day is now a day older, byte for byte. Only the oldest may be gone, and only today be new.
            guard let before = dayBlocks, let after = later.dayBlocks, before != after,
                  let oldest = before.keys.max() else { return false }
            let kept = before.filter { after[$0.key + 1] == $0.value && Set($0.value).count > 1 }
            return !kept.isEmpty && Set(after.keys).isSubset(of: Set(before.keys.map { $0 + 1 } + [0])) &&
                before.allSatisfy { after[$0.key + 1] == $0.value || ($0.key == oldest && after[$0.key + 1] == nil) }
        }
    }

    /// The ring's two overlapping blocks must have moved back exactly
    /// one slot, byte for byte, with distinct readings across both days.
    private func temperatureRolledForward(to later: TimedReply) -> Bool {
        guard let before = temperatureDays, let after = later.temperatureDays,
              before[1] == after[0], before[2] == after[1] else { return false }
        return before.suffix(2).allSatisfy { Set($0.dropFirst().filter { $0 != 0 }).count > 1 }
    }

    /// The same answer after midnight: this one can be the new day's already.
    func sameAnswer(as later: TimedReply) -> Bool { !data.isEmpty && data == later.data }

    /// Midnight fell inside this reply, and the next sync can't get all of it again.
    func splitForGood(offset: Int?) -> Bool {
        switch command {
        case .stress, .v2, .hrv(daysAgo: 6): return safeCount(offset: offset) < packets.count
        default: return false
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

/// The ring's date with its zone unknown, the day after it, and when activity last showed it.
struct SettledDate: Sendable {
    let day: RingDay
    let next: RingDay
    let evidence: PhoneTime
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
    /// After an activity request that did not finish: the ring's date by each later reply, by its days ago.
    var unproven: [Int: RingDay] = [:]
    /// The first of the two dates `confirmFirstDate` compares, once it may settle the date.
    var firstAgain: RingDay?
    var reread: [TimedReply] = []
    /// The steps in `reread` that a midnight between two dated replies cut in two.
    var split: Set<Int> = []
    var recovering = false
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
        return now.spansMidnight(of: day, since: lastEvidence, hint: hint,
                                 otherZones: dateOnly || day == now.wall.minute.ringDay)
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

    struct ActivitySlots: Equatable {
        /// Date and slot of each data packet of the day, and how many the packets say there are.
        var slots: Set<[UInt8]> = []
        var total = 0
        /// Date, slot, place and total of every data packet, in the order they came.
        var sent: [[UInt8]] = []
        /// A packet had a date or a slot that can't be right.
        var damaged = false
        var whole = false
    }

    /// What an activity reply holds of its day. Each data packet says its place and how many there are
    /// (docs/PROTOCOL.md 6.1). A stray packet of another date doesn't count. A "no data" answer is whole.
    static func activitySlots(_ packets: [[UInt8]]) -> ActivitySlots {
        var out = ActivitySlots(), days: [[UInt8]: [[UInt8]]] = [:]
        for packet in packets where packet.count == 16 && packet[1] != 0xF0 && packet[1] != 0xFF {
            out.sent.append(Array(packet[1...6]))
            if RingDay(bcdYear: packet[1], month: packet[2], day: packet[3]) != nil, packet[4] < 96 {
                days[Array(packet[1...3]), default: []].append(packet)
            } else {
                out.damaged = true
                out.total = max(out.total, Int(packet[6]))
            }
        }
        guard let day = days.values.max(by: { $0.count < $1.count }) else {
            out.whole = !out.damaged
            return out
        }
        out.slots = Set(day.map { Array($0[1...4]) })
        out.total = max(out.total, day.map { Int($0[6]) }.max() ?? 0)
        out.whole = !out.damaged && Set(day.map { $0[6] }) == [UInt8(out.slots.count)]
            && Set(day.map { Int($0[5]) }) == Set(0..<out.slots.count)
        return out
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
