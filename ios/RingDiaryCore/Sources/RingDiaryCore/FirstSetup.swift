// RingDiaryCore: the first setup's three screens (Welcome, your ring, what happens next): when they show,
// what the second one offers, and their words.
import Foundation

public enum FirstSetup {
    /// Where a person is once they tapped "Set up with my ring". Kept in the app's settings, so a setup that is
    /// interrupted goes on where it was. No step is stored before that tap and after the last screen.
    public enum Step: String, Sendable, Equatable {
        case ring, next
    }

    /// Whether the app shows setup instead of its tabs. `inUse`: the phone has a ring, ring data or a Mac
    /// folder, or finished setup before. A database from a newer version always opens the tabs, which say so.
    public static func isShown(step: Step?, inUse: Bool, newerDatabase: Bool) -> Bool {
        if newerDatabase { return false }
        return step != nil || !inUse
    }

    /// The one main button on the second screen.
    public enum RingAction: Equatable, Sendable {
        case look, lookAgain, goOn

        public var title: String {
            switch self {
            case .look: return "Look for my ring"
            case .lookAgain: return "Look again"
            case .goOn: return "Continue"
            }
        }
    }

    /// With a ring saved the person can go on, also while its first sync runs; the sync goes on too.
    public static func action(ringSaved: Bool, searched: Bool) -> RingAction {
        if ringSaved { return .goOn }
        return searched ? .lookAgain : .look
    }

    public static let later = "Do this later"

    // MARK: words

    public static let promise = "Raavu reads your ring over Bluetooth and works out your scores on this phone."
    public static let supported = "Raavu is made for the Colmi R09. Other rings haven't been tested yet."
    public static let steps = [
        "Wear your ring and keep it close to this phone.",
        "Make sure no other phone or computer is connected to it.",
        "Tap Set up with my ring. If iOS asks, allow Bluetooth.",
    ]

    public static let ringTitle = "Choose your ring"
    /// Said before the ring is tapped: the first sync changes these two things on the ring.
    public static let changes = [
        "Overnight logging is turned on. New rings often come with it off, and then there is nothing to read in the morning.",
        "The ring's clock is set to this iPhone's time.",
    ]
    public static let changesTitle = "When you tap your ring, Raavu connects and changes two things on it:"
    public static let pairing = "The first connection can take about 40 seconds. If iOS asks to pair the ring, tap Pair."

    /// After the first sync, only what is known to have happened. `loggingIsOn` nil: not read yet.
    public static func result(loggingIsOn: Bool?, clockSet: Bool) -> String {
        let logging: String
        switch loggingIsOn {
        case true?: logging = "Overnight logging is on."
        case false?: logging = "The ring didn't confirm overnight logging yet. Raavu tries again at the next sync."
        case nil: logging = "Raavu hasn't read the ring's logging settings yet. It does at the next sync."
        }
        return logging + (clockSet ? " The ring's clock is set." : "")
    }

    public static let nextTitle = "What happens next"
    public struct Line: Equatable, Sendable, Identifiable {
        public let title: String
        public let detail: String
        public var id: String { title }
    }
    public static let nextLines = [
        Line(title: "Wear your ring tonight",
             detail: "It records by itself. The app doesn't have to be open."),
        Line(title: "Open Raavu in the morning",
             detail: "Keep the ring close to the phone. Your Sleep score shows once the night has been read."),
        Line(title: "Give it a few nights",
             detail: "Readiness is a rough estimate for the first 3 nights. Your own usual range takes about 4 weeks."),
        Line(title: "Keep a backup",
             detail: "Your readings stay on this iPhone, and deleting the app deletes them. Choose a backup folder in Ring tab > Settings > Your backups."),
    ]
    public static let done = "Start using Raavu"

    /// Under a listed ring whose name says it is another model.
    public static let otherModel = "Not tested with Raavu yet"
    public static func isOtherModel(_ name: String?) -> Bool {
        guard let name = name?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased(), !name.isEmpty else { return false }
        return !name.hasPrefix("R09")
    }
}
