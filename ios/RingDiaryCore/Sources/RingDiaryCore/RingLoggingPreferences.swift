import Foundation

// RingLoggingPreferences: user-configurable background sensor logging settings for stock Colmi rings,
// constrained strictly to the documented & PacketGuard-approved protocol values (docs/PROTOCOL.md §5):
// - Heart rate interval: 5, 10, 15, or 30 minutes (default 30 min = standard battery life).
// - Blood oxygen (SpO2): on or off (default on).
// - Daytime stress: on or off (default on).
// HRV and skin temperature remain enabled because overnight Readiness relies on them.
// Default `.standard` reproduces the exact legacy profile byte-for-byte.

public struct RingLoggingPreferences: Codable, Equatable, Sendable {
    /// Supported heart-rate logging intervals in minutes (subset of protocol §5 5..60 step 5).
    public static let hrIntervalChoices: [Int] = [5, 10, 15, 30]
    public static let defaultHRInterval = 30

    public static let standard = RingLoggingPreferences(
        hrIntervalMinutes: defaultHRInterval,
        spo2Enabled: true,
        stressEnabled: true
    )

    public var hrIntervalMinutes: Int
    public var spo2Enabled: Bool
    public var stressEnabled: Bool

    public init(hrIntervalMinutes: Int = defaultHRInterval, spo2Enabled: Bool = true, stressEnabled: Bool = true) {
        self.hrIntervalMinutes = Self.hrIntervalChoices.contains(hrIntervalMinutes)
            ? hrIntervalMinutes
            : Self.defaultHRInterval
        self.spo2Enabled = spo2Enabled
        self.stressEnabled = stressEnabled
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let rawInterval = try c.decodeIfPresent(Int.self, forKey: .hrIntervalMinutes) ?? Self.defaultHRInterval
        self.hrIntervalMinutes = Self.hrIntervalChoices.contains(rawInterval) ? rawInterval : Self.defaultHRInterval
        self.spo2Enabled = try c.decodeIfPresent(Bool.self, forKey: .spo2Enabled) ?? true
        self.stressEnabled = try c.decodeIfPresent(Bool.self, forKey: .stressEnabled) ?? true
    }

    public static func intervalShortLabel(_ minutes: Int) -> String {
        switch minutes {
        case 5: return "5 min (Detailed)"
        case 10: return "10 min (Sharper)"
        case 15: return "15 min (Balanced)"
        default: return "30 min (Standard)"
        }
    }

    public static func intervalDescription(_ minutes: Int) -> String {
        switch minutes {
        case 5: return "Every 5 min lets Raavu estimate your minutes with a raised heart rate and gives finer overnight heart rate curves, with shorter battery life."
        case 10: return "Every 10 min lets Raavu estimate your minutes with a raised heart rate and gives sharper overnight heart rate curves, with moderate extra battery use."
        case 15: return "Every 15 min balances detail and battery life."
        default: return "Every 30 min is the standard profile with the longest battery life."
        }
    }

    /// Plain-language summary matching `RingSyncModel.loggingWords`.
    public var summaryLine: String {
        let spo2 = spo2Enabled ? "on" : "off"
        let stress = stressEnabled ? "on" : "off"
        return "Heart rate every \(hrIntervalMinutes) min · SpO2 \(spo2) · Stress \(stress) · HRV on · Temperature on"
    }

    /// Confirmation prompt shown before writing settings to the ring.
    public var confirmationMessage: String {
        var extras: [String] = []
        if spo2Enabled { extras.append("SpO2") }
        if stressEnabled { extras.append("stress") }
        extras.append("HRV")
        extras.append("temperature")
        let sensorList = Self.joinList(extras)
        let batteryNote: String
        if hrIntervalMinutes <= 10 {
            batteryNote = "More frequent heart rate logging uses noticeably more ring battery."
        } else if !spo2Enabled || !stressEnabled {
            batteryNote = "Turning off unused sensors can extend ring battery life."
        } else {
            batteryNote = "It uses some more battery."
        }
        return "Your ring will record heart rate every \(hrIntervalMinutes) minutes, plus \(sensorList). \(batteryNote)"
    }

    /// Confirmation message shown once the ring reads back and confirms every setting.
    public var appliedMessage: String {
        var extras: [String] = []
        if spo2Enabled { extras.append("SpO2") }
        if stressEnabled { extras.append("stress") }
        extras.append("HRV")
        extras.append("temperature")
        let sensorList = Self.joinList(extras)
        return "Overnight logging is on: heart rate every \(hrIntervalMinutes) minutes, plus \(sensorList). Tonight's readings will show after the first sync tomorrow morning."
    }

    private static func joinList(_ items: [String]) -> String {
        switch items.count {
        case 0: return ""
        case 1: return items[0]
        case 2: return "\(items[0]) and \(items[1])"
        default: return items.dropLast().joined(separator: ", ") + " and " + items.last!
        }
    }
}
