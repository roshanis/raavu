// RingProtocol: the background-logging settings and the settings profile.
// Source of truth: docs/PROTOCOL.md §5 ("Logging settings") only.
//
// Each feature has a read form (op 01) and a write form (op 02); temperature puts 03 before the op.
// There is no delete form: RingKit never builds one.

/// The logging features of §5, by command id.
public enum SettingKind: UInt8, CaseIterable, Hashable, Sendable {
    case heartRate = 0x16
    case spo2 = 0x2C
    case stress = 0x36
    case hrv = 0x38
    case temperature = 0x3A

    /// The read request payload (§5): `01`, or `03 01` for temperature.
    var readPayload: [UInt8] {
        self == .temperature ? [0x03, 0x01] : [0x01]
    }
}

/// One logging setting as the host writes it (§5).
public enum RingSetting: Hashable, Sendable {
    /// Heart-rate logging and its interval in minutes (5–60 in steps of 5, §5).
    case heartRate(enabled: Bool, intervalMinutes: Int)
    case spo2(enabled: Bool)
    case stress(enabled: Bool)
    case hrv(enabled: Bool)
    case temperature(enabled: Bool)

    /// The heart-rate intervals companion apps accept (§5).
    public static let heartRateIntervals: [Int] = Array(stride(from: 5, through: 60, by: 5))

    public var kind: SettingKind {
        switch self {
        case .heartRate: return .heartRate
        case .spo2: return .spo2
        case .stress: return .stress
        case .hrv: return .hrv
        case .temperature: return .temperature
        }
    }

    public var isEnabled: Bool {
        switch self {
        case .heartRate(let enabled, _), .spo2(let enabled), .stress(let enabled), .hrv(let enabled),
             .temperature(let enabled):
            return enabled
        }
    }

    /// Whether the setting can be written: every setting except a heart-rate interval outside
    /// `heartRateIntervals`.
    public var isWritable: Bool {
        if case .heartRate(_, let minutes) = self { return RingSetting.heartRateIntervals.contains(minutes) }
        return true
    }

    /// The write request payload (§5). Unused bytes stay 0x00.
    /// - heart rate: `02, (1 on / 2 off), minutes`
    /// - SpO2, stress, HRV: `02, (1 / 0)`
    /// - temperature: `03, 02, (1 / 0)`
    func writePayload() throws -> [UInt8] {
        switch self {
        case .heartRate(let enabled, let minutes):
            guard RingSetting.heartRateIntervals.contains(minutes) else {
                throw RingProtocolError.argumentOutOfRange("heart-rate interval must be 5-60 minutes in steps of 5")
            }
            return [0x02, enabled ? 0x01 : 0x02, UInt8(minutes)]
        case .spo2(let enabled), .stress(let enabled), .hrv(let enabled):
            return [0x02, enabled ? 0x01 : 0x00]
        case .temperature(let enabled):
            return [0x03, 0x02, enabled ? 0x01 : 0x00]
        }
    }

    /// Reads a settings read reply (§5). Nil when the packet is not a reply for `kind`, is an error
    /// reply, or carries a flag value §5 does not define.
    /// - heart rate: byte 2 is 1 (on) or 2 (off), byte 3 the interval in minutes (kept as sent, even
    ///   when it is not one of `heartRateIntervals`)
    /// - SpO2, stress, HRV: byte 2 is 1 (on) or 0 (off)
    /// - temperature: byte 1 is 0x03, byte 3 is 1 (on) or 0 (off)
    ///
    /// A write may be answered by a short acknowledgement that carries no settings (§5), so only read
    /// replies go through this initializer. Confirm a write by reading the setting back.
    public init?(readReply packet: RingPacket, kind: SettingKind) {
        guard packet.id == kind.rawValue else { return nil }
        switch kind {
        case .heartRate:
            let enabled: Bool
            switch packet.byte(2) {
            case 0x01: enabled = true
            case 0x02: enabled = false
            default: return nil
            }
            self = .heartRate(enabled: enabled, intervalMinutes: Int(packet.byte(3)))
        case .spo2, .stress, .hrv:
            guard let enabled = RingSetting.onOff(packet.byte(2)) else { return nil }
            switch kind {
            case .spo2: self = .spo2(enabled: enabled)
            case .stress: self = .stress(enabled: enabled)
            default: self = .hrv(enabled: enabled)
            }
        case .temperature:
            guard packet.byte(1) == 0x03, let enabled = RingSetting.onOff(packet.byte(3)) else { return nil }
            self = .temperature(enabled: enabled)
        }
    }

    private static func onOff(_ byte: UInt8) -> Bool? {
        switch byte {
        case 0x01: return true
        case 0x00: return false
        default: return nil
        }
    }
}

/// The settings the app keeps on the ring: at most one setting per feature.
///
/// RingProtocol only encodes and compares profiles. Which values the app writes is chosen by the app
/// (and checked by the guard), not here.
public struct SettingsProfile: Hashable, Sendable {
    /// The settings, one per feature, in `SettingKind.allCases` order.
    public let settings: [RingSetting]

    /// Fails with `argumentOutOfRange` for two settings of the same feature or a setting that cannot
    /// be written (a heart-rate interval outside 5–60 in steps of 5).
    public init(_ settings: [RingSetting]) throws {
        var byKind: [SettingKind: RingSetting] = [:]
        for setting in settings {
            guard setting.isWritable else {
                throw RingProtocolError.argumentOutOfRange("heart-rate interval must be 5-60 minutes in steps of 5")
            }
            guard byKind[setting.kind] == nil else {
                throw RingProtocolError.argumentOutOfRange("more than one setting for one feature")
            }
            byKind[setting.kind] = setting
        }
        self.settings = SettingKind.allCases.compactMap { byKind[$0] }
    }

    /// The profile's setting for `kind`, if it has one.
    public func setting(for kind: SettingKind) -> RingSetting? {
        settings.first { $0.kind == kind }
    }

    /// One write per setting, in profile order.
    public var writeCommands: [RingCommand] { settings.map { .settingsWrite($0) } }

    /// One read per setting, in profile order, to confirm the writes.
    public var readCommands: [RingCommand] { settings.map { .settingsRead($0.kind) } }

    /// The profile's settings that `readings` (decoded read replies) do not show exactly:
    /// missing from the read-back or different. Empty means the ring matches the profile.
    public func unconfirmed(by readings: [RingSetting]) -> [RingSetting] {
        settings.filter { !readings.contains($0) }
    }
}

/// What the phone keeps of the ring's settings between syncs: two answers to two questions, so that one can't stand
/// in for the other.
public struct SettingsKnown: Equatable, Sendable {
    /// Whether the ring confirmed the whole profile, for the screens; nil before any reading. A later sync cut short
    /// takes nothing back; a setting read with another value does.
    public private(set) var confirmed: Bool?
    /// The newest reading didn't get to every setting, so one of those may have changed on the ring.
    public private(set) var unread: Bool

    public init(confirmed: Bool? = nil, unread: Bool = false) {
        self.confirmed = confirmed
        self.unread = unread
    }

    /// Takes what a sync read. A sync that read no setting says nothing. `profile` is what was wanted when the sync
    /// began, since that is what it sent. A choice made since then (`wanted`) isn't confirmed, whatever was read.
    public mutating func take(_ readings: [RingSetting], for profile: SettingsProfile, wanted: SettingsProfile? = nil) {
        guard !readings.isEmpty else { return }
        let open = profile.unconfirmed(by: readings)
        let missing = open.filter { setting in !readings.contains { $0.kind == setting.kind } }
        unread = !missing.isEmpty
        confirmed = (open.isEmpty || confirmed == true && missing.count == open.count) && (wanted ?? profile) == profile
    }

    /// The profile the next whole sync gets: until the ring confirmed it, and also after a reading cut short, so a
    /// setting that changed is put right by the sync that finds it. The engine writes only what it reads as different.
    public func toPass(_ profile: SettingsProfile) -> SettingsProfile? {
        confirmed == true && !unread ? nil : profile
    }
}
