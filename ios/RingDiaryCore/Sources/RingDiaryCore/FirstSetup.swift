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

    /// Whether the second screen shows the rings to choose from, not the saved ring: before one is saved, and after
    /// "Choose another ring" until one is tapped and answers.
    public static func isChoosing(ringSaved: Bool, finding: Bool, searched: Bool) -> Bool {
        !ringSaved || finding || searched
    }

    public static let later = "Do this later"
    /// Under a saved ring, for a tap on the wrong one.
    public static let chooseAnother = "Choose another ring"
    /// Before the search: what the ring saved now has sent stays, which is right for a new ring and wrong for somebody
    /// else's.
    public static let chooseAnotherTitle = "Choose another ring?"
    public static let chooseAnotherNote =
        "What Raavu has read from the ring saved now stays on this iPhone and counts as yours. If that ring is yours too, that's fine. "
        + "If it's someone else's, delete it first: tap Cancel, finish this setup, then open Ring tab > Settings > Delete all my data. "
        + "Raavu then starts from the beginning, and you can choose your own ring."
    /// Above the list while a ring paired to this iPhone stands first in it, ahead of nearer ones.
    public static let pairedFirst = "A ring that is already paired to this iPhone comes first, also when another one is closer. Check that it's the ring you want to set up."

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

    /// What is known about the first sync: its two changes on the ring, and whether it read all the ring has.
    /// The three facts are kept on the phone, each on its own, so they read the same after Continue and after
    /// the app was closed. A later sync takes one back only when it reads a setting with another value.
    public struct FirstSync: Equatable, Sendable {
        /// A sync runs that can finish what is missing, or one tried again later. A steps-only read (opening the app)
        /// can't.
        public let isRunning: Bool
        /// A full sync got to its end (`PhoneSyncLog.lastFullSync`). Without one, history can be missing, or only
        /// the last request failed after all of it had arrived.
        public let readInWhole: Bool
        /// Whether the ring confirmed every setting asked for; nil when no answer was saved.
        public let loggingIsOn: Bool?
        /// Whether a sync noted that it sent the time. When it didn't, the time may still have gone out: the
        /// connection can drop right after it.
        public let timeSent: Bool

        public init(running: Bool, stepsOnly: Bool = false, readInWhole: Bool, loggingIsOn: Bool?, timeSent: Bool) {
            isRunning = running && !stepsOnly
            self.readInWhole = readInWhole
            self.loggingIsOn = loggingIsOn
            self.timeSent = timeSent
        }

        public var isDone: Bool { readInWhole && loggingIsOn == true && timeSent }
        /// Whether the screen offers "Sync again".
        public var offersSync: Bool { !isRunning && !isDone }

        /// What is known, a line each. While the sync runs, only what is done already.
        public var result: [String] {
            var lines: [String] = []
            switch loggingIsOn {
            case true?: lines.append("The ring confirmed its settings. It records overnight.")
            case false? where !isRunning:
                lines.append("The ring didn't confirm every setting, so it may not record everything overnight. Raavu tries again at the next sync that reads the settings.")
            case nil where !isRunning:
                lines.append("Raavu couldn't confirm the ring's settings yet, so the ring may not record overnight. Raavu tries again at the next sync that reads them.")
            default: break
            }
            // Sent, not confirmed: the ring doesn't have to answer the time.
            if timeSent {
                lines.append("Raavu sent the time to your ring.")
            } else if !isRunning {
                lines.append("The clock update is still pending. Raavu tries again at the next sync that reads more than steps.")
            }
            if !readInWhole && !isRunning { lines.append("Raavu hasn't finished a full sync yet.") }
            return lines
        }

        /// The last screen's first paragraph: tonight. It says the same about the settings as `result`.
        public var tonight: String {
            guard loggingIsOn == true else {
                return "Your ring may not record the whole night until it has confirmed its settings."
            }
            let records = "It records by itself. The app doesn't have to be open."
            return timeSent ? records : records + " Until the clock update is done, a night can show at the wrong time."
        }
    }

    public static func ringSaved(_ name: String?) -> String { "Ring saved: \(RingWording.candidateName(name))" }
    /// Instead of the next line, once a full sync has finished and another one runs, whatever is still open.
    public static let laterSyncRunning = "Raavu is syncing with your ring."
    public static let syncRunning = "The first sync is still running. Keep Raavu open and the ring close to the phone."
    public static let canContinue = "You can continue. The sync goes on while Raavu is open."
    public static let syncAgain = "Sync again"

    /// A sync that ended without a good answer to every request (none, or an error): which one, and whether it was
    /// history, isn't known here.
    public static let partial = "Raavu couldn't complete every request to the ring. What arrived is saved."

    /// A sync problem as setup says it. Two of them send the person to Choose my ring, which is on the Ring
    /// tab: the second screen has a button of its own for it, and the last one says how to get there.
    public static func problemText(_ problem: SyncProblem?, step: Step) -> String? {
        guard let text = RingWording.text(for: problem) else { return nil }
        switch problem {
        case .anotherRingPaired? where step == .ring:
            return RingWording.anotherRingPaired(then: "tap \(chooseAnother) and choose it again.")
        case .ringNotRecognised? where step == .ring:
            return RingWording.ringNotRecognised(then: "tap \(chooseAnother) and pick yours.")
        case .anotherRingPaired?, .ringNotRecognised?:
            return text + " To get there from here, tap \(done). Then open the Ring tab and tap Choose my ring again."
        case .partial?:
            return partial
        default:
            return text
        }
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
                 detail: sync.tonight),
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
    /// A new R09 names itself "COLMI Ring 2"; whether other models do too isn't known.
    public static let brandName = "An R09 can have this name. Only the R09 has been tested."
    public static func modelNote(_ name: String?) -> String? {
        let name = (name ?? "").trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if name.isEmpty { return unknownModel }
        if name == "COLMI RING" || name.hasPrefix("COLMI RING ") { return brandName }
        return name.hasPrefix("R09") || name.hasPrefix("COLMI R09") ? nil : otherModel
    }

    /// Above the list when a ring in it can't be tapped yet: nothing private is shown to tell them apart.
    public static let sameNamesNote =
        "Some of these rings look the same here. Take yours away from the others (the next room may not be enough) and look again. Tap yours when it is the only one with that name."
    /// Under a ring that can't be tapped yet (`mustBeAlone`).
    public static let looksTheSame = "Looks the same as another ring here, so it can't be chosen yet"
    /// Whether a ring named `name` waits until no other ring in `unknown` reads the same. `unknown` holds the names
    /// of the listed rings that aren't known to be the one chosen before, `name` among them: nothing marks the right
    /// one, and a wrong tap would read another person's history and change their ring. The ring known to be the
    /// chosen one is marked, so it never waits.
    public static func mustBeAlone(_ name: String?, among unknown: [String?]) -> Bool {
        unknown.filter { label($0) == label(name) }.count > 1
    }
    private static func label(_ name: String?) -> String { RingWording.candidateName(name).lowercased() }
}
