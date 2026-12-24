// RingProtocol: the closed set of requests the app may send, and their bytes.
// Source of truth: docs/PROTOCOL.md §4 (set time), §5 (status and settings), §6 (history over UART),
// §7 (history over V2) and §8 (live readings).
//
// There is no public way to get bytes to write: `RingCommand.encoded()` and `EncodedCommand` are
// `package`, so only RingKit's own modules (RingGuard's `PacketGuard.prepare`) can call the encoder.
// The app gets writable bytes only as a `GuardedWrite`, after the guard has checked them.
import Foundation
import RingTime

/// The language byte that follows the time in a set-time request (§4).
public enum ClockLanguage: UInt8, CaseIterable, Hashable, Sendable {
    case chinese = 0
    case english = 1
}

/// The two live readings (§8), by their kind byte.
public enum LiveKind: UInt8, CaseIterable, Hashable, Sendable {
    case heartRate = 0x01
    case spo2 = 0x03
}

/// Every request RingKit can encode.
public enum RingCommand: Hashable, Sendable {
    /// 0x03, no payload (§5).
    case battery
    /// 0x43, payload `days_ago, 0F, 00, 5F, 01` (§6.1). `daysAgo` 0...6.
    case activity(daysAgo: Int)
    /// 0x15, payload the u32 LE timegm of `day`'s 00:00 in ring wall-clock time (§6.2).
    case hrLog(day: RingDay)
    /// 0x39, payload `daysAgo` as u32 LE (§6.3). `daysAgo` 0...6.
    case hrv(daysAgo: Int)
    /// 0x37, no payload; always today (§6.3).
    case stress
    /// A settings read (§5).
    case settingsRead(SettingKind)
    /// A settings write (§5). Writes only; there is no delete.
    case settingsWrite(RingSetting)
    /// 0x01: the wall-clock time as six BCD bytes, then the language byte (§4). Years 2000...2099.
    case setTime(WallSecond, language: ClockLanguage)
    /// A V2 request (§7).
    case v2(BigDataType)
    /// 0x69: start a live reading (§8): `69 01 01` heart rate, `69 03 25` SpO2.
    case liveStart(LiveKind)
    /// 0x6A: stop a live reading (§8): `6A 01 00 00` heart rate, `6A 03 00 00` SpO2. Always sent
    /// after a start.
    case liveStop(LiveKind)

    /// The `days_ago` values the activity and HRV requests accept. The ring keeps about 7 days (§4).
    public static let daysAgoRange: ClosedRange<Int> = 0...6

    /// The UART command id, or nil for a V2 request.
    public var uartID: UInt8? {
        switch self {
        case .battery: return RingCommandID.battery
        case .activity: return RingCommandID.activity
        case .hrLog: return RingCommandID.heartRateLog
        case .hrv: return RingCommandID.hrv
        case .stress: return RingCommandID.stress
        case .settingsRead(let kind): return kind.rawValue
        case .settingsWrite(let setting): return setting.kind.rawValue
        case .setTime: return RingCommandID.setTime
        case .v2: return nil
        case .liveStart: return RingCommandID.liveStart
        case .liveStop: return RingCommandID.liveStop
        }
    }

    /// The characteristic the request is written to.
    public var characteristic: RingCharacteristic {
        if case .v2 = self { return .v2Write }
        return .uartWrite
    }

    /// The bytes to write. Throws `RingProtocolError.argumentOutOfRange` for an argument PROTOCOL.md
    /// does not allow (a `daysAgo` outside 0...6, a day before 1970 or after 2106, a time outside
    /// 2000...2099, a heart-rate interval outside 5–60 in steps of 5).
    ///
    /// `package`, not `public`: outside RingKit the only way to bytes is `PacketGuard.prepare`, which
    /// adds the mode, clock and history checks the encoder cannot know about.
    package func encoded() throws -> EncodedCommand {
        if case .v2(let type) = self {
            let frame = try BigDataFrame(typeByte: type.rawValue, payload: type.requestPayload)
            return EncodedCommand(command: self, characteristic: .v2Write, bytes: frame.bytes)
        }
        guard let id = uartID else {
            throw RingProtocolError.argumentOutOfRange("no UART id")
        }
        let payload = try uartPayload()
        let packet = try RingPacket(id: id, payload: payload)
        return EncodedCommand(command: self, characteristic: .uartWrite, bytes: packet.bytes)
    }

    /// Bytes 1–14 of a UART request, before padding.
    func uartPayload() throws -> [UInt8] {
        switch self {
        case .battery, .stress, .v2:
            return []
        case .activity(let daysAgo):
            try RingCommand.checkDaysAgo(daysAgo)
            return [UInt8(daysAgo), 0x0F, 0x00, 0x5F, 0x01]
        case .hrLog(let day):
            let seconds = day.timegm
            guard seconds >= 0, seconds <= Int64(UInt32.max) else {
                throw RingProtocolError.argumentOutOfRange("heart-rate log day must be 1970-01-01...2106-02-06")
            }
            return LittleEndian.bytes(UInt32(seconds))
        case .hrv(let daysAgo):
            try RingCommand.checkDaysAgo(daysAgo)
            return LittleEndian.bytes(UInt32(daysAgo))
        case .settingsRead(let kind):
            return kind.readPayload
        case .settingsWrite(let setting):
            return try setting.writePayload()
        case .setTime(let time, let language):
            guard let bcd = time.bcdBytes else {
                throw RingProtocolError.argumentOutOfRange("set-time year must be 2000...2099")
            }
            return bcd + [language.rawValue]
        case .liveStart(let kind):
            switch kind {
            case .heartRate: return [0x01, 0x01]
            case .spo2: return [0x03, 0x25]
            }
        case .liveStop(let kind):
            return [kind.rawValue, 0x00, 0x00]
        }
    }

    private static func checkDaysAgo(_ daysAgo: Int) throws {
        guard daysAgoRange.contains(daysAgo) else {
            throw RingProtocolError.argumentOutOfRange("days_ago must be 0...6")
        }
    }
}

/// The bytes of one request and where they go. Only `RingCommand.encoded()` makes these, and the
/// type is `package`: app code never sees unguarded bytes.
package struct EncodedCommand: Hashable, Sendable, CustomStringConvertible {
    /// The request these bytes encode.
    package let command: RingCommand
    /// `.uartWrite` (16 bytes) or `.v2Write` (a whole V2 frame).
    package let characteristic: RingCharacteristic
    package let bytes: [UInt8]

    init(command: RingCommand, characteristic: RingCharacteristic, bytes: [UInt8]) {
        self.command = command
        self.characteristic = characteristic
        self.bytes = bytes
    }

    package var data: Data { Data(bytes) }
    package var hex: String { RingHex.string(bytes) }
    package var description: String { "\(characteristic.rawValue) \(hex)" }
}
