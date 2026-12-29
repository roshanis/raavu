// RingDiaryCore: the made-up morning a person without a ring can look at. Fixed numbers, the same for everyone: nothing is
// read from the phone, and nothing of it is saved, sent or shown anywhere else.
import Foundation

public enum ExampleMorning {
    public static let title = "An example morning"
    /// Said before the first number, and again on the night's card: in large text the first one has scrolled away by then.
    public static let label = "These numbers are made up."
    public static let open = "See an example morning"

    public static let readiness = 86
    public static let sleep = 78
    /// In the morning the day's activity has just begun.
    public static let activity = 9
    public static let usualReadiness = 82

    public static var comparedWithYou: String {
        "Compared with you: \(readiness - usualReadiness) above your usual"
    }

    public struct Row: Equatable, Sendable, Identifiable {
        public let name: String
        public let value: String
        public let usual: String
        public var id: String { name }
        /// The row for VoiceOver, which can land on it without passing the label.
        public var spoken: String { "Example: \(name), \(value). \(usual)." }
    }
    public static let nightTitle = "Last night"
    public static let night = [
        Row(name: "Time asleep", value: "7 h 20 min", usual: "Usually 7 h 5 min"),
        Row(name: "Resting heart rate", value: "56 bpm", usual: "Usually 57 bpm"),
        Row(name: "HRV", value: "48 ms", usual: "Usually 45 ms"),
    ]
    public static let note = "You slept a little longer than usual, and your resting heart rate is about the same."
    /// What "your usual" is, for someone who sees it for the first time.
    public static let usual = "Your usual comes from your own nights, never from other people's."
}
