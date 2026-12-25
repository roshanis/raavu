// RingGuard: the verdict on one packet. The checks of ring_guard.py's `_verdict` in the same order,
// then the tightened exact payload shapes, the mode and the context (history pulled, host clock).
// Source of truth: ring_guard.py and the iPhone plan's "The guard"; packet layouts from docs/PROTOCOL.md.
// The guard golden (Tests/RingGuardTests/Golden/guard-python.json) checks that every packet Python
// refuses is refused here too.
import Foundation
import RingTime

/// The last check on every packet before it may be written. Pure: no I/O, no clock reads, never traps.
public enum PacketGuard {
    // MARK: - Command ids (docs/PROTOCOL.md; names as in ring_guard.py)

    public static let setTime: UInt8 = 0x01
    public static let battery: UInt8 = 0x03
    public static let hrLog: UInt8 = 0x15
    public static let hrSetting: UInt8 = 0x16
    public static let spo2Setting: UInt8 = 0x2C
    public static let stressSetting: UInt8 = 0x36
    public static let stressHistory: UInt8 = 0x37
    public static let hrvSetting: UInt8 = 0x38
    public static let hrvHistory: UInt8 = 0x39
    public static let temperatureSetting: UInt8 = 0x3A
    public static let activityHistory: UInt8 = 0x43
    public static let liveStart: UInt8 = 0x69
    public static let liveStop: UInt8 = 0x6A

    /// The UART command ids that may ever be written, each still subject to the shape, mode and context
    /// checks. Every other id is refused in every context.
    public static let allowedCommands: Set<UInt8> = [
        setTime, battery, hrLog, hrSetting, spo2Setting, stressSetting, stressHistory, hrvSetting,
        hrvHistory, temperatureSetting, activityHistory, liveStart, liveStop,
    ]

    /// Refused with a specific reason before the allow-list check. The first six are ring_guard.py's
    /// list; 0x04, 0x0F, 0xA1 and 0x1E are the phone's additions (ring_guard.py allows 0x1E today).
    public static let forbiddenCommands: [UInt8: String] = [
        0x08: "power off", 0xFF: "factory reset", 0xC9: "unknown/firmware", 0xCA: "unknown/firmware",
        0x7F: "unknown", 0x80: "error-flag id",
        0x04: "never sent by the phone", 0x0F: "never sent by the phone", 0xA1: "never sent by the phone",
        0x1E: "realtime keep-alive, never sent by the phone",
    ]

    /// The settings commands whose operation is byte 1 (docs/PROTOCOL.md §5).
    static let settingsOpAtByte1: Set<UInt8> = [hrSetting, spo2Setting, stressSetting, hrvSetting]
    static let opRead: UInt8 = 0x01
    static let opWrite: UInt8 = 0x02
    static let opDelete: UInt8 = 0x03
    /// Heart-rate logging interval: 5 to 60 minutes in steps of 5 (docs/PROTOCOL.md §5).
    static let hrIntervals: Set<UInt8> = Set(stride(from: 5, through: 60, by: 5).map { UInt8($0) })

    /// The three V2 history requests (docs/PROTOCOL.md §7), byte for byte.
    public static let v2Frames: [[UInt8]] = [
        [0xBC, 0x2A, 0x01, 0x00, 0xFF, 0x00, 0xFF],   // SpO2 history
        [0xBC, 0x27, 0x01, 0x00, 0xFF, 0x00, 0xFF],   // sleep history
        [0xBC, 0x25, 0x01, 0x00, 0x3E, 0x81, 0x02],   // temperature history
    ]

    /// The oldest heart-rate log day that may be asked for: 7 days before the host's today
    /// (the last 8 days, today included).
    public static let hrLogMaxDaysAgo = 7
    /// The ring clock may be set at most this many seconds away from the host's clock.
    public static let clockToleranceSeconds: Int64 = 120

    // MARK: - Entry points

    /// The verdict on writing `bytes` to the characteristic with full UUID `characteristic`.
    public static func verdict(_ bytes: [UInt8], characteristic: String, context: GuardContext) -> GuardVerdict {
        guard let target = GuardCharacteristic(uuidString: characteristic) else {
            return .refuse(GuardRefusal(.characteristic,
                                        "only the UART write (6E400002) and the V2 write (DE5BF72A) may be written"))
        }
        return verdict(bytes, on: target, context: context)
    }

    public static func verdict(_ data: Data, characteristic: String, context: GuardContext) -> GuardVerdict {
        verdict([UInt8](data), characteristic: characteristic, context: context)
    }

    public static func verdict(_ data: Data, on target: GuardCharacteristic, context: GuardContext) -> GuardVerdict {
        verdict([UInt8](data), on: target, context: context)
    }

    /// The verdict on writing `bytes` to `target`.
    public static func verdict(_ bytes: [UInt8], on target: GuardCharacteristic, context: GuardContext) -> GuardVerdict {
        let mode = context.effectiveMode
        switch target {
        case .v2Write:
            guard v2Frames.contains(bytes) else {
                return .refuse(GuardRefusal(.notOnAllowList, "V2 request not on the allow-list"))
            }
            guard mode >= .readOnly else {
                return .refuse(GuardRefusal(.mode, "V2 history requests are not allowed in \(mode) mode"))
            }
            return .allow
        case .uartWrite:
            if let refusal = uartRefusal(bytes, context: context) { return .refuse(refusal) }
            return .allow
        }
    }

    /// Throws the refusal unless the packet may be written.
    public static func check(_ bytes: [UInt8], on target: GuardCharacteristic, context: GuardContext) throws {
        if let refusal = verdict(bytes, on: target, context: context).refusal { throw refusal }
    }

    // MARK: - UART

    static func uartRefusal(_ p: [UInt8], context: GuardContext) -> GuardRefusal? {
        // ring_guard.py `_verdict`, in its order.
        guard p.count == 16 else { return GuardRefusal(.length, "UART packets must be exactly 16 bytes") }
        guard p[15] == checksum(p) else { return GuardRefusal(.checksum, "bad checksum") }
        let cmd = p[0]
        if let why = forbiddenCommands[cmd] {
            return GuardRefusal(.forbiddenCommand, "command 0x\(hex(cmd)) (\(why)) is forbidden")
        }
        guard allowedCommands.contains(cmd) else {
            return GuardRefusal(.notOnAllowList, "command 0x\(hex(cmd)) is not on the allow-list")
        }
        if settingsOpAtByte1.contains(cmd) && p[1] == opDelete {
            return GuardRefusal(.settingsDelete, "settings delete (0x\(hex(cmd)) 03) is forbidden")
        }
        if cmd == temperatureSetting && p[2] == opDelete {
            return GuardRefusal(.settingsDelete, "settings delete (0x3a 03 03) is forbidden")
        }
        // Exact payload shapes: ring_guard.py's for settings, the plan's tightenings for the rest.
        if let refusal = shapeRefusal(cmd, p) { return refusal }
        if let refusal = modeRefusal(cmd, p, mode: context.effectiveMode) { return refusal }
        return contextRefusal(cmd, p, context: context)
    }

    /// The sum of bytes 0-14, low 8 bits (docs/PROTOCOL.md §2).
    public static func checksum(_ p: [UInt8]) -> UInt8 {
        var sum = 0
        for b in p.prefix(15) { sum += Int(b) }
        return UInt8(sum & 0xFF)
    }

    static func isSettings(_ cmd: UInt8) -> Bool { settingsOpAtByte1.contains(cmd) || cmd == temperatureSetting }

    /// Whether `p` is a settings write (operation 02).
    static func isSettingsWrite(_ cmd: UInt8, _ p: [UInt8]) -> Bool {
        if settingsOpAtByte1.contains(cmd) { return p[1] == opWrite }
        if cmd == temperatureSetting { return p[2] == opWrite }
        return false
    }

    /// Whether bytes `from`...14 are all 00 (docs/PROTOCOL.md §2: unused payload bytes are 00).
    static func zero(_ p: [UInt8], from: Int) -> Bool { !p[from..<15].contains { $0 != 0 } }

    static func shape(_ cmd: UInt8, _ text: String) -> GuardRefusal {
        GuardRefusal(.payloadShape, "command 0x\(hex(cmd)): \(text)")
    }

    static func shapeRefusal(_ cmd: UInt8, _ p: [UInt8]) -> GuardRefusal? {
        switch cmd {
        case battery, stressHistory:
            // No payload (docs/PROTOCOL.md §5 battery, §6.3 stress).
            if zero(p, from: 1) { return nil }
            return shape(cmd, "the payload must be empty")
        case activityHistory:
            // days_ago, 0F, 00, 5F, 01 (docs/PROTOCOL.md §6.1), days_ago 0...6.
            guard p[1] <= 6 else { return shape(cmd, "day \(p[1]) is not 0-6") }
            guard p[2] == 0x0F, p[3] == 0x00, p[4] == 0x5F, p[5] == 0x01, zero(p, from: 6) else {
                return shape(cmd, "not the recorded activity request")
            }
            return nil
        case hrvHistory:
            // days_ago as u32 LE (docs/PROTOCOL.md §6.3), 0...6.
            guard p[1] <= 6, zero(p, from: 2) else { return shape(cmd, "days_ago must be a u32 from 0 to 6") }
            return nil
        case hrLog:
            // A u32 LE timestamp of a midnight, wall clock read as UTC (docs/PROTOCOL.md §6.2).
            guard zero(p, from: 5) else { return shape(cmd, "only bytes 1-4 may be set") }
            guard u32(p, at: 1) % 86_400 == 0 else { return shape(cmd, "the timestamp is not a midnight") }
            return nil
        case setTime:
            // Six BCD bytes (year - 2000 ... second), then the language byte 1 or 0 (docs/PROTOCOL.md §4).
            guard WallSecond(bcd: Array(p[1...6])) != nil else {
                return shape(cmd, "the time is not a valid BCD date and time")
            }
            guard p[7] <= 1 else { return shape(cmd, "language byte \(p[7]) is not 0 or 1") }
            guard zero(p, from: 8) else { return shape(cmd, "a byte after the language byte is not 00") }
            return nil
        case liveStart:
            // 69 01 01 (heart rate) or 69 03 25 (SpO2) (docs/PROTOCOL.md §8).
            let kindOK = (p[1] == 0x01 && p[2] == 0x01) || (p[1] == 0x03 && p[2] == 0x25)
            if kindOK && zero(p, from: 3) { return nil }
            return shape(cmd, "only 69 01 01 (heart rate) and 69 03 25 (SpO2) may be sent")
        case liveStop:
            // 6A 01 00 00 or 6A 03 00 00 (docs/PROTOCOL.md §8).
            if (p[1] == 0x01 || p[1] == 0x03) && zero(p, from: 2) { return nil }
            return shape(cmd, "only 6A 01 00 00 and 6A 03 00 00 may be sent")
        default:
            return isSettings(cmd) ? settingsRefusal(cmd, p) : nil
        }
    }

    /// ring_guard.py `_settings_verdict`: one of the exact read and write packets docs/PROTOCOL.md §5 records.
    static func settingsRefusal(_ cmd: UInt8, _ p: [UInt8]) -> GuardRefusal? {
        var opAt = 1
        if cmd == temperatureSetting {
            guard p[1] == 0x03 else {
                return GuardRefusal(.payloadShape, "temperature setting: byte 1 is 0x\(hex(p[1])), not 03")
            }
            opAt = 2
        }
        let used: Int
        if p[opAt] == opRead {
            used = opAt + 1
        } else if p[opAt] != opWrite {
            return GuardRefusal(.payloadShape,
                                "setting 0x\(hex(cmd)): operation 0x\(hex(p[opAt])) is not 01 (read) or 02 (write)")
        } else if cmd == hrSetting {
            guard p[2] == 0x01 || p[2] == 0x02 else {
                return GuardRefusal(.payloadShape,
                                    "heart-rate setting write: on/off byte 0x\(hex(p[2])) is not 01 (on) or 02 (off)")
            }
            guard hrIntervals.contains(p[3]) else {
                return GuardRefusal(.payloadShape,
                                    "heart-rate setting write: interval \(p[3]) is not one of 5, 10, ... 60 minutes")
            }
            used = 4
        } else {
            guard p[opAt + 1] == 0x00 || p[opAt + 1] == 0x01 else {
                let which = cmd == temperatureSetting ? "temperature setting" : "setting 0x\(hex(cmd))"
                return GuardRefusal(.payloadShape,
                                    "\(which) write: on/off byte 0x\(hex(p[opAt + 1])) is not 00 (off) or 01 (on)")
            }
            used = opAt + 2
        }
        guard zero(p, from: used) else {
            return GuardRefusal(.payloadShape, "setting 0x\(hex(cmd)): a byte after the recorded packet is not 00")
        }
        return nil
    }

    // MARK: - Modes and context

    static func modeRefusal(_ cmd: UInt8, _ p: [UInt8], mode: GuardMode) -> GuardRefusal? {
        let allowed: Bool
        switch mode {
        case .probe:
            allowed = cmd == battery
        case .readOnly:
            allowed = cmd != setTime && cmd != liveStart && !isSettingsWrite(cmd, p)
        case .owner:
            allowed = cmd != liveStart
        case .live:
            allowed = true
        }
        if allowed { return nil }
        let what = isSettingsWrite(cmd, p) ? "settings write 0x\(hex(cmd)) 02" : "command 0x\(hex(cmd))"
        return GuardRefusal(.mode, "\(what) is not allowed in \(mode) mode")
    }

    static func contextRefusal(_ cmd: UInt8, _ p: [UInt8], context: GuardContext) -> GuardRefusal? {
        switch cmd {
        case setTime:
            guard context.historyPulled else {
                return GuardRefusal(.needsHistoryFirst, "the clock is set only after the history is pulled")
            }
            guard let ring = WallSecond(bcd: Array(p[1...6])) else {
                return shape(cmd, "the time is not a valid BCD date and time")
            }
            let gap = ring.secondsSince1970 - context.hostNow.secondsSince1970
            guard abs(gap) <= clockToleranceSeconds else {
                return GuardRefusal(.clockOutOfRange, "the time is more than 2 minutes from the host's clock")
            }
            return nil
        case hrLog:
            let day = Int(u32(p, at: 1) / 86_400)
            let daysAgo = context.hostNow.minute.ringDay.daysSince1970 - day
            guard daysAgo >= 0, daysAgo <= hrLogMaxDaysAgo else {
                return GuardRefusal(.dayOutOfRange, "the day is not within the last 8 days")
            }
            return nil
        default:
            return nil
        }
    }

    // MARK: - Helpers

    static func u32(_ p: [UInt8], at i: Int) -> UInt32 {
        UInt32(p[i]) | UInt32(p[i + 1]) << 8 | UInt32(p[i + 2]) << 16 | UInt32(p[i + 3]) << 24
    }

    static let hexDigits = Array("0123456789abcdef")

    /// Two lower-case hex digits, as ring_guard.py writes ids.
    static func hex(_ b: UInt8) -> String { String([hexDigits[Int(b >> 4)], hexDigits[Int(b & 0x0F)]]) }
}
