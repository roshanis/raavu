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
    /// Said before the ring is tapped, above `RingWording.firstSyncChanges`: also for a ring that records already.
    public static let changesTitle = "When you tap your ring, Raavu connects to it and changes two things on it:"
    public static let pairing = RingWording.firstConnection + " If iOS asks to pair the ring, tap Pair."

    // MARK: the first sync

    /// How far the first sync got with its two changes. It goes only by what is kept on the phone, so it reads
    /// the same after Continue and after the app was closed.
    public enum FirstSync: Equatable, Sendable {
        case running
        /// Something has not been done yet: the ring's settings were not read, or its time was not sent.
        case pending
        /// The ring answered, and at least one setting is not as asked.
        case unconfirmed
        case done

        /// Whether the screen offers "Sync again".
        public var offersSync: Bool { self == .pending || self == .unconfirmed }
    }

    /// `loggingIsOn` nil: the settings were never read from this ring.
    public static func firstSync(running: Bool, loggingIsOn: Bool?, timeSent: Bool) -> FirstSync {
        if running { return .running }
        switch loggingIsOn {
        case false?: return .unconfirmed
        case true? where timeSent: return .done
        case true?, nil: return .pending
        }
    }

    public static func ringSaved(_ name: String?) -> String { "Ring saved: \(RingWording.candidateName(name))" }
    public static let syncRunning = "The first sync is still running. Keep Raavu open and the ring close to the phone."
    public static let canContinue = "You can continue. The sync goes on while Raavu is open."
    public static let syncAgain = "Sync again"

    /// Only what is known: the ring confirms its settings, but it doesn't have to answer when the time is sent.
    public static func result(loggingIsOn: Bool?, timeSent: Bool) -> [String] {
        let settings: String
        switch loggingIsOn {
        case true?: settings = "The ring confirmed its settings. It records overnight."
        case false?:
            settings = "The ring didn't confirm every setting, so it may not record everything overnight. Raavu tries again at the next sync that reads the settings."
        case nil:
            settings = "The ring's settings haven't been read yet, so it may not record overnight. Raavu tries again at the next sync that reads them."
        }
        return [settings, timeSent ? "Raavu sent the time to your ring."
                                   : "The time hasn't been sent to your ring yet. Raavu sends it once it has read all the ring has stored."]
    }

    public static let nextTitle = "What happens next"
    public struct Line: Equatable, Sendable, Identifiable {
        public let title: String
        public let detail: String
        public var id: String { title }
    }
    public static func nextLines(_ sync: FirstSync) -> [Line] {
        [
            Line(title: "Wear your ring tonight",
                 detail: sync == .done ? "It records by itself. The app doesn't have to be open."
                                       : "It records by itself once the first sync is done. Until then a night may be missing."),
            Line(title: "Open Raavu in the morning",
                 detail: "Keep the ring close to the phone. Your Sleep score shows once the night has been read."),
            Line(title: "Give it a few nights",
                 detail: "Readiness is a rough estimate for the first 3 nights. Your own usual range takes about 4 weeks."),
            Line(title: "Keep a backup",
                 detail: "Deleting the app removes the readings stored on this iPhone. An iPhone backup or a copy you made can still hold them. To keep your own copy, choose a backup folder in Ring tab > Settings > Your backups."),
        ]
    }
    public static let done = "Start using Raavu"

    /// Under a listed ring that isn't known to be an R09.
    public static let otherModel = "Not tested with Raavu yet"
    public static let unknownModel = "Model not known. Only the R09 has been tested."
    public static func modelNote(_ name: String?) -> String? {
        let name = (name ?? "").trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if name.isEmpty { return unknownModel }
        return name.hasPrefix("R09") ? nil : otherModel
    }

    /// Above the list when two rings in it read the same: nothing private is shown to tell them apart.
    public static let sameNamesNote =
        "Some of these rings look the same here. Take the others to another room, look again, and tap yours when it is the only one."
    public static func sameNames(_ names: [String?]) -> Bool {
        Set(names.map { RingWording.candidateName($0) }).count < names.count
    }
}
