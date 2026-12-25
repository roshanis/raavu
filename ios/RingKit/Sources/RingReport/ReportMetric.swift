// RingReport: the measures a report holds, how each is written, and how each is made.
// Source of truth: docs/ACCURACY.md ("What each number is", "Known weak points").

/// The measures in a report, in the order they are shown. Left out on purpose: stress (its meaning is
/// not documented), sleep stages (the ring's firmware works them out and they may be unreliable), the
/// app's scores (simple rules, not checked against anything), calories and the battery.
public enum ReportMetric: String, CaseIterable, Sendable {
    case sleep
    case restingHR
    case hrv
    case spo2
    case skinTemp
    case steps

    /// The measure's name in the report.
    public var title: String {
        switch self {
        case .sleep: return "Sleep record"
        case .restingHR: return "Resting heart rate (night)"
        case .hrv: return "Night HRV"
        case .spo2: return "Night SpO2 estimate"
        case .skinTemp: return "Night skin temperature"
        case .steps: return "Steps"
        }
    }

    /// The unit as the report writes it after a number (sleep is written in hours and minutes).
    public var unit: String {
        switch self {
        case .sleep: return ""
        case .restingHR: return "bpm"
        case .hrv: return "ms"
        case .spo2: return "%"
        case .skinTemp: return "\u{00B0}C"
        case .steps: return "steps"
        }
    }

    /// How the number is made, in one or two plain sentences (docs/ACCURACY.md).
    public var howMade: String {
        switch self {
        case .sleep:
            return "The night that ended that morning, from its start to its end, including time awake inside it: the "
                + "ring's sleep record, or the times the person corrected in the app. Only nights of 3 to 16 hours are used."
        case .restingHR:
            return "The middle of the three lowest heart rate readings the ring took during that night (with two "
                + "readings their average, with one that reading). The ring takes one reading every 5 to 30 "
                + "minutes, so this rests on a small number of readings."
        case .hrv:
            return "The average of the ring's heart rate variability values during that night, in milliseconds. "
                + "How the ring works out this value is not published."
        case .spo2:
            return "The average of the ring's hourly blood oxygen estimates during that night. The ring works "
                + "them out from light shone through the finger; they are not pulse oximeter readings."
        case .skinTemp:
            return "The average of the ring's skin temperature readings during that night, measured on the "
                + "finger. It is not body temperature."
        case .steps:
            return "The steps the ring counted from midnight to midnight. A ring on a finger also counts some "
                + "hand movement and misses walking while the hands are still."
        }
    }

    /// The smallest difference between the two halves of the report that counts as a change. A rough
    /// allowance chosen for this report, not a statistical test (in the measure's unit; sleep in minutes).
    public var allowance: Double {
        switch self {
        case .sleep: return 30
        case .restingHR: return 3
        case .hrv: return 5
        case .spo2: return 1
        case .skinTemp: return 0.3
        case .steps: return 1000
        }
    }

    /// Decimals the report shows (sleep and steps are whole numbers).
    public var decimals: Int {
        switch self {
        case .skinTemp: return 1
        default: return 0
        }
    }

    /// The words for "higher" and "lower" in the halves comparison.
    var changeWords: (up: String, down: String) {
        switch self {
        case .sleep: return ("Longer", "Shorter")
        case .steps: return ("More", "Fewer")
        default: return ("Higher", "Lower")
        }
    }
}
