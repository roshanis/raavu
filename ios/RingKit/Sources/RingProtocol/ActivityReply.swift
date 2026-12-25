// RingProtocol: what one activity reply (docs/PROTOCOL.md 6.1) holds of its day, and whether anything of it is missing.
import RingTime

/// Each data packet says its place and how many there are. A stray packet of another date doesn't count. A "no data" answer
/// is whole.
public struct ActivityReply: Equatable, Sendable {
    /// The day of the data packets. Nil when there is none.
    public var day: RingDay?
    /// Date and slot of each data packet of the day, and how many the packets say there are.
    public var slots: Set<[UInt8]> = []
    public var total = 0
    /// Date, slot, place and total of every data packet, in the order they came.
    public var sent: [[UInt8]] = []
    /// A packet had a date or a slot that can't be right.
    public var damaged = false
    public var whole = false

    public init(_ packets: [[UInt8]]) {
        var days: [[UInt8]: [[UInt8]]] = [:]
        for packet in packets where packet.count == 16 && packet[1] != 0xF0 && packet[1] != 0xFF {
            sent.append(Array(packet[1...6]))
            if RingDay(bcdYear: packet[1], month: packet[2], day: packet[3]) != nil, packet[4] < 96 {
                days[Array(packet[1...3]), default: []].append(packet)
            } else {
                damaged = true
                total = max(total, Int(packet[6]))
            }
        }
        guard let (date, packets) = days.max(by: { $0.value.count < $1.value.count }) else {
            whole = !damaged
            return
        }
        day = RingDay(bcdYear: date[0], month: date[1], day: date[2])
        slots = Set(packets.map { Array($0[1...4]) })
        total = max(total, packets.map { Int($0[6]) }.max() ?? 0)
        whole = !damaged && Set(packets.map { $0[6] }) == [UInt8(slots.count)]
            && Set(packets.map { Int($0[5]) }) == Set(0..<slots.count)
    }
}
