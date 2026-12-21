// RingKit: how far the ring's date is from the phone's during one sync (chaos loop round 4, finding 6).
//
// The ring dates its HRV, stress, sleep, SpO2 and temperature replies only as "days ago" from its own
// today, and the phone counts them back from its own date (`RingLabel(command:requestedAt:)`). The two
// dates differ on the first sync after the phone moves to another time zone (or its clock is put right),
// before that sync sets the ring's clock: those replies were then saved a day off, a night on the wrong
// date included. The activity reply for days_ago 0 is the first history reply of every sync and carries
// the ring's own date in each slot, so the engine reads the ring's today from it and counts those replies
// back from the ring's date instead.
import Foundation
import RingDecode
import RingProtocol
import RingTime

public enum RingDayOffset {
    /// The ring's today minus the phone's, in days, from the slots of an activity reply for days_ago 0;
    /// nil when the reply has no dated slot near the phone's day. Time zones are at most 26 hours apart,
    /// so only a slot dated the phone's day or one day either side counts; a slot dated anywhere else
    /// (a firmware glitch, such as a 2099 date) never moves the dates. When the slots carry more than one
    /// of those days, the one with the most slots wins, and on a tie the one nearest the phone's day.
    public static func days(activityPackets: [[UInt8]], phoneDay: RingDay) -> Int? {
        var slots: [Int: Int] = [:]
        for slot in RingDecoder.steps(activityPackets.map { Data($0) }) {
            let offset = slot.start.ringDay.daysSince1970 - phoneDay.daysSince1970
            if abs(offset) <= 1 { slots[offset, default: 0] += 1 }
        }
        return slots.max { a, b in
            a.value != b.value ? a.value < b.value : abs(a.key) > abs(b.key) || (abs(a.key) == abs(b.key) && a.key < b.key)
        }?.key
    }

    /// Whether the reply to `command` is dated only as days back from the ring's today, so it follows the
    /// ring's date. Activity and the heart-rate log carry their own dates.
    public static func followsRingDay(_ command: RingCommand) -> Bool {
        switch command {
        case .hrv, .stress, .v2: return true
        default: return false
        }
    }
}
