// RingDiaryCore: the first setup. It asks whether the person has a ring. With one: get it ready, look for it, tap it, pair
// it, and its first sync. Without one: an example morning. Both end with the feature tour. Here is when each screen shows,
// what it offers, and its words.
import Foundation

public enum FirstSetup {
    /// Where a person is once they answered "Do you have a ring?". Kept in the app's settings, so a setup that is
    /// interrupted goes on where it was. No step is stored before the answer and after the tour.
    public enum Step: String, Sendable, Equatable {
        case ring, example, tour

        /// The step from the app's settings. Up to 0.7.1 the ring's first sync had a second screen, "next"; both are one now.
        public init?(stored: String?) {
            guard let stored else { return nil }
            self.init(rawValue: stored == "next" ? Step.ring.rawValue : stored)
        }
    }

    /// Whether the app shows setup instead of its tabs. `inUse`: the phone has a ring or ring data,
    /// or finished setup before. A database from a newer version always opens the tabs, which say so.
    public static func isShown(step: Step?, inUse: Bool, newerDatabase: Bool) -> Bool {
        if newerDatabase { return false }
        return step != nil || !inUse
    }

    /// The ring's screen, one thing at a time.
    public enum RingPhase: Equatable, Sendable, CaseIterable {
        /// Before the search: get the ring ready.
        case ready
        case looking, nothingFound, found
        /// A ring was tapped: iOS may ask to pair it now.
        case connecting
        /// The ring answered and is saved; its first sync runs or has ended.
        case saved

        public var title: String {
            switch self {
            case .ready: return "Get your ring ready"
            case .looking: return "Looking for your ring"
            case .nothingFound: return "No ring found yet"
            case .found: return "Tap your ring"
            case .connecting: return "Connecting to your ring"
            case .saved: return "Your ring is ready"   // only when it is: `savedTitle`
            }
        }
        /// Over the title: how far along setting up the ring is. The first question comes before it and the tour after it.
        public var position: String {
            switch self {
            case .ready: return "Step 1 of 3"
            case .looking, .nothingFound, .found, .connecting: return "Step 2 of 3"
            case .saved: return "Step 3 of 3"
            }
        }
        /// The button that starts the search; nil while it runs, and once a ring is saved.
        public var search: String? {
            switch self {
            case .ready: return "Look for my ring"
            case .nothingFound, .found: return "Look again"
            case .looking, .connecting, .saved: return nil
            }
        }
    }

    /// What the flock of starlings (`Flock`) does on the ring's screen.
    public enum Birds: Equatable, Sendable {
        /// Loose, for as long as Raavu looks for the ring, connects to it or reads it for the first time.
        case flying
        /// In a ring: only when the screen says that the ring is ready. A later sync doesn't undo it.
        case ring
    }
    /// Nil where they would say something that isn't so (a sync that stopped early) or stand beside a list or steps to follow.
    public static func birds(_ phase: RingPhase, sync: FirstSync) -> Birds? {
        switch phase {
        case .looking, .connecting: return .flying
        case .saved: return sync.isDone ? .ring : sync.isRunning ? .flying : nil
        case .ready, .nothingFound, .found: return nil
        }
    }

    /// `searched`: a search has ended and its list is still open, also when a ring is saved ("Choose another ring").
    public static func phase(ringSaved: Bool, finding: Bool, connecting: Bool, searched: Bool, found: Int) -> RingPhase {
        if connecting { return .connecting }
        if finding { return .looking }
        if searched { return found > 0 ? .found : .nothingFound }
        return ringSaved ? .saved : .ready
    }

    /// The title over a saved ring: "ready" only once everything the first sync does is known to be done.
    public static func savedTitle(_ sync: FirstSync) -> String {
        if sync.isDone { return RingPhase.saved.title }
        return sync.isRunning ? "Getting your ring ready" : "Your ring needs another sync"
    }

    // MARK: the first question

    public static let promise = "See how you slept and get a daily Readiness estimate. No account. No ads. Your scores are worked out on this iPhone."
    public static let question = "Do you have a ring?"
    public static let supported = "Raavu is made for the R09 ring. Other rings haven't been tested yet."
    public static let yes = "Yes, set up my ring"
    public static let no = "Not yet, show me the app"
    public static let back = "Back"

    public static let later = "Do this later"
    /// Under a saved ring, for a tap on the wrong one.
    public static let chooseAnother = "Choose another ring"
    /// Back from the list to the ring that is saved.
    public static let keepSaved = "Keep the saved ring"
    /// Before the search: what the ring saved now has sent stays, which is right for a new ring and wrong for somebody
    /// else's.
    public static let chooseAnotherTitle = "Choose another ring?"
    public static let chooseAnotherNote =
        "What Raavu has read from the ring saved now stays on this iPhone and counts as yours. If that ring is yours too, that's fine. "
        + "If it's someone else's, delete it first: tap Cancel, finish this setup, then open Raavu's Settings > Delete all my data. "
        + "If that ring is in iPhone Settings > Bluetooth, tap ⓘ next to it, then Forget This Device. "
        + "Raavu then starts from the beginning, and you can choose your own ring."
    /// Above the list while a ring paired to this iPhone stands first in it, ahead of nearer ones.
    public static let pairedFirst = "The first ring is already paired to this iPhone. Check that it's yours."

    // MARK: words

    public static let steps = [
        "Charge your ring, then wear it or keep it next to this iPhone.",
        "Make sure no other phone or computer is connected to it.",
        "Tap \(RingPhase.ready.search ?? ""). If your iPhone asks, allow Bluetooth.",
    ]

    /// What connecting to a ring does, before the search and right above the rings that were found, on every way to them. In full it stands
    /// under the rings (`changes`), also for a ring that records already.
    public static let changesInShort = "Raavu then adds its readings to yours, can change what it records and can set its clock."
    public static let beforeTheSearch = "Next you tap your ring in a list. " + changesInShort
    public static let changesTitle = "When Raavu connects to your ring, it:"
    public static func changes(_ prefs: RingLoggingPreferences) -> [String] {
        let records = ["heart rate"] + (prefs.stressEnabled ? ["stress"] : []) + (prefs.spo2Enabled ? ["blood oxygen"] : [])
        return [
            "sets what it records, also overnight: \(records.joined(separator: ", ")), HRV and skin temperature. Its earlier settings are replaced.",
            "reads what it has stored, as your readings, and then sends it this iPhone's time when its clock needs it.",
        ]
    }
    /// Opens `RingWording.firstSyncChanges`, with the values.
    public static let exactChanges = "See the exact settings"
    /// Over the rings that were found, also when it is only one.
    public static let onlyYours = "Tap only your own ring. " + changesInShort
    /// The question before the first ring is connected to, in setup and on the Ring tab. Nothing in what a ring sends says
    /// whose it is, and a tap on somebody else's would read their history and could change what it records.
    public static let firstRingTitle = "Is this your ring?"
    public static let firstRing =
        "Raavu can't tell whose ring this is. If it's someone else's, Raavu would read their data as yours and could change their ring's settings. "
        + "Not sure? Tap Cancel, take your ring away from other rings and look again."
    public static let firstRingYes = "Yes, it's mine"
    /// While the search runs.
    public static let keepClose = "Keep your ring close to this iPhone, and other rings away. This takes a few seconds."

    /// While the tapped ring is connected to, and while its first sync runs on a ring iOS hasn't paired yet.
    public static let pairing = "If your iPhone asks to pair the ring, tap Pair."
    /// While the tapped ring is connected to: lets it go and brings the list back.
    public static let cancel = "Cancel"
    /// In place of "Connecting to …" after that tap: letting go can take a few seconds.
    public static let stopping = "Stopping…"
    /// The title in place of "Get your ring ready" while Raavu isn't allowed to use Bluetooth.
    public static let allowBluetooth = "Allow Bluetooth first"
    /// Under that title, over the button that opens Raavu's page there. Short, so the button is near at the largest text size.
    public static let allowBluetoothHow = "Turn on Bluetooth for Raavu in iPhone Settings."
    /// iPhone Settings, on Raavu's own page, where Bluetooth can be allowed.
    public static let openSettings = "Open iPhone Settings"

    // MARK: how to wear the ring

    /// A card under the saved ring, and a page of its own on the Ring tab.
    public static let wearTitle = "How to wear your ring"
    /// What the ring's maker advises for its rings, in our words. Nothing on how exact the readings get.
    public static let wearing = [
        "Charge it fully before the first night.",
        "Your index finger is a good first choice. The middle or ring finger works too.",
        "Turn it so that the sensors inside are on the palm side of your hand.",
        "Wear it at the base of the finger, snug but comfortable. If it slides around or feels tight, try another finger.",
    ]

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

        /// The one line while something is missing and no sync runs; what exactly is in `result`, behind `details`.
        public static let unfinished = "Keep the ring close to the phone and tap \(FirstSetup.syncAgain)."
        public static let details = "Details"

        /// The first paragraph under it: tonight. It says the same about the settings as `result`.
        public var tonight: String {
            guard loggingIsOn == true else {
                return "Your ring may not record the whole night until it has confirmed its settings."
            }
            let records = "It records by itself. The app doesn't have to be open."
            return timeSent ? records : records + " Until its clock is set, a night can show at the wrong time."
        }
    }

    public static func ringSaved(_ name: String?) -> String { "Ring saved: \(RingWording.candidateName(name))" }
    /// Instead of the next line, once a full sync has finished and another one runs, whatever is still open.
    public static let laterSyncRunning = "Raavu is syncing with your ring."
    public static let canContinue = "You can continue. The sync goes on while Raavu is open."
    public static let syncAgain = "Sync again"

    /// A sync that ended without a good answer to every request (none, or an error): which one, and whether it was
    /// history, isn't known here.
    public static let partial = "Raavu couldn't complete every request to the ring. What arrived is saved."

    /// A sync problem as setup says it. Two of them send the person to Choose my ring, which is on the Ring tab: here
    /// the screen has a button of its own for it.
    public static func problemText(_ problem: SyncProblem?) -> String? {
        switch problem {
        case .anotherRingPaired?:
            return RingWording.anotherRingPaired(then: "tap \(chooseAnother) and choose it again.")
        case .ringNotRecognised?:
            return RingWording.ringNotRecognised(then: "tap \(chooseAnother) and pick yours.")
        case .partial?:
            return partial
        default:
            return RingWording.text(for: problem)
        }
    }

    // MARK: what comes next

    public struct Line: Equatable, Sendable, Identifiable {
        public let title: String
        public let detail: String
        public var id: String { title }
    }
    /// Under a saved ring once no sync runs. While something is missing only tonight, so that the sync stays the thing to do.
    public static func nextLines(_ sync: FirstSync) -> [Line] {
        let tonight = Line(title: "Wear your ring tonight", detail: sync.tonight)
        guard !sync.offersSync else { return [tonight] }
        return [
            tonight,
            Line(title: "Open Raavu in the morning",
                 detail: "Keep the ring close to the phone. Your Sleep score shows once the night has been read."),
            Line(title: "Give it a few nights",
                 detail: "Readiness is a rough estimate for the first 3 nights. Your own usual range takes about 4 weeks."),
        ]
    }
    /// The button under a saved ring and under the example: the tour, or the app for someone who has seen it.
    public static func goOn(tourSeen: Bool) -> String { tourSeen ? done : "See what Raavu can do" }
    public static let done = "Start using Raavu"
    /// The tour's last button without a ring, and the one under it.
    public static let openWithoutRing = "Open Raavu without a ring"
    public static let haveRing = "Set up my ring"

    /// Today before there is anything to show. "Set up" only when everything the first sync does is known to be done: a ring
    /// that gave all it had may still not have confirmed that it records overnight.
    public static func firstDay(hasRing: Bool, sync: FirstSync) -> String {
        guard hasRing else { return "Your scores show here once you have set up a ring." }
        if sync.isDone { return "Your ring is set up. Wear it tonight, and open Raavu in the morning with the ring close to the phone." }
        if sync.isRunning { return "Raavu is reading your ring. Keep it close to the phone." }
        return sync.readInWhole ? "Your ring needs another sync. Keep it close to the phone and pull down to sync."
            : "No ring data yet. Keep the ring close to the phone and pull down to sync."
    }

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
