import Foundation

/// The phone's setup check (#129, Check setup in Ring tab > Settings): one line per check, OK, CHECK or PROBLEM,
/// as the Mac's `doctor.py` prints them. It is worked out from facts the app already holds and reads no
/// readings: its text holds no reading, ring name, identifier or error text, so it can be pasted into a
/// bug report as it is. It sends nothing to the ring and starts no sync.
public enum SetupCheck {
    public enum Status: String, Equatable, Sendable {
        case ok = "OK", check = "CHECK", problem = "PROBLEM"
    }

    public struct Line: Equatable, Sendable {
        public var status: Status
        public var name: String
        public var detail: String

        public init(_ status: Status, _ name: String, _ detail: String) {
            self.status = status
            self.name = name
            self.detail = detail
        }
    }

    /// What the app knows when the check runs.
    public struct Facts: Equatable, Sendable {
        /// A ring was chosen on this phone.
        public var ringChosen: Bool
        /// What the last sync ran into (nil: nothing).
        public var problem: SyncProblem?
        /// The phone's sync log: the last good sync, and whether the last try failed.
        public var log: PhoneSyncLog
        /// The database's integrity check: true ok, false failed, nil not run (the file could not be
        /// opened, or a sync was running).
        public var databaseOK: Bool?
        /// The database could be opened at all.
        public var databaseOpened: Bool
        /// A folder for Your backups was chosen, and when the last copy was saved in it.
        public var backupFolderChosen: Bool
        public var lastBackupAt: Date?
        public var recoveryCode: RecoveryCode
        /// The ring confirmed every logging setting chosen in the app: nil before a sync has read them.
        /// False is not "off". It also covers a setting just changed here, and one the ring didn't answer for.
        public var loggingIsOn: Bool?

        /// Whether the person could open the last copy without this iPhone's keychain.
        public enum RecoveryCode: Equatable, Sendable, CaseIterable {
            case notSaved, opensLastCopy
            /// The last copy was locked with another key than the saved code's.
            case newerThanLastCopy
            /// Its key is gone from the keychain, so no copy is saved.
            case keyMissing
        }

        public init(ringChosen: Bool, problem: SyncProblem?, log: PhoneSyncLog, databaseOK: Bool?,
                    databaseOpened: Bool, backupFolderChosen: Bool, lastBackupAt: Date?, recoveryCode: RecoveryCode,
                    loggingIsOn: Bool?) {
            self.ringChosen = ringChosen
            self.problem = problem
            self.log = log
            self.databaseOK = databaseOK
            self.databaseOpened = databaseOpened
            self.backupFolderChosen = backupFolderChosen
            self.lastBackupAt = lastBackupAt
            self.recoveryCode = recoveryCode
            self.loggingIsOn = loggingIsOn
        }
    }

    /// A last good sync older than this is a CHECK, and older than `syncStale` a PROBLEM.
    public static let syncLate: TimeInterval = 24 * 3600
    public static let syncStale: TimeInterval = 3 * 24 * 3600
    /// A last backup older than this is a CHECK.
    public static let backupLate: TimeInterval = 7 * 24 * 3600

    public static func lines(_ facts: Facts, now: Date) -> [Line] {
        [ring(facts), link(facts, now: now), logging(facts), database(facts), backups(facts, now: now)]
    }

    /// The app and the phone the check ran on. The model is the kind of iPhone ("iPhone16,2", the same for
    /// everyone who has one), never the phone's name or an identifier of this one.
    public struct Versions: Equatable, Sendable {
        public var app, build, system, model: String

        public init(app: String, build: String, system: String, model: String) {
            self.app = app
            self.build = build
            self.system = system
            self.model = model
        }

        /// From the app's Info.plist, the iOS version, and `utsname.machine`.
        public init(info: [String: Any]?, system: String, machine: String) {
            self.init(app: info?["CFBundleShortVersionString"] as? String ?? "?",
                      build: info?["CFBundleVersion"] as? String ?? "?", system: system, model: machine)
        }

        public var line: String { "Raavu \(app) (\(build)), iOS \(system), \(model)" }
    }

    /// The whole text that Copy and Share send: what it ran on, the lines, and a closing count, as
    /// `doctor.py` prints them. The app shows this same text before it is sent.
    public static func report(_ lines: [Line], versions: Versions) -> String {
        var out = ["Raavu setup check (no readings, names or ids)", versions.line]
        out += lines.map { $0.status.rawValue.padding(toLength: 8, withPad: " ", startingAt: 0) + " \($0.name): \($0.detail)" }
        let problems = lines.filter { $0.status == .problem }.count
        let checks = lines.filter { $0.status == .check }.count
        out.append(problems == 0 && checks == 0 ? "All good."
                   : "\(problems) problem\(problems == 1 ? "" : "s"), \(checks) to check.")
        return out.joined(separator: "\n")
    }

    /// What the Setup check section shows. A new check takes the last result away at once, so it can't be
    /// copied or shared while the next one is worked out, and "Copied" always means the text on screen.
    public struct Panel: Equatable, Sendable {
        public private(set) var lines: [Line]?
        public private(set) var checking = false
        public private(set) var copied = false

        public init() {}

        public mutating func begin() {
            lines = nil
            checking = true
            copied = false
        }

        public mutating func finish(_ lines: [Line]) {
            self.lines = lines
            checking = false
            copied = false
        }

        /// The person tapped Copy. Returns the text for the clipboard: nil when no result is shown.
        public mutating func copy(versions: Versions) -> String? {
            guard let lines else { return nil }
            copied = true
            return SetupCheck.report(lines, versions: versions)
        }
    }

    /// "12 minutes ago", "5 hours ago", "3 days ago": rough on purpose, as `doctor.ago`.
    public static func ago(_ then: Date, now: Date) -> String {
        let s = max(0, Int(now.timeIntervalSince(then)))
        let (n, unit) = s < 3600 ? (s / 60, "minute") : s < 2 * 86400 ? (s / 3600, "hour") : (s / 86400, "day")
        return "\(n) \(unit)\(n == 1 ? "" : "s") ago"
    }

    static func ring(_ f: Facts) -> Line {
        f.ringChosen ? Line(.ok, "Ring", "chosen on this iPhone")
                     : Line(.problem, "Ring", "no ring chosen yet (Ring tab, Choose my ring)")
    }

    static func link(_ f: Facts, now: Date) -> Line {
        switch f.problem {
        case .bluetoothOff?:
            return Line(.problem, "Ring link", "Bluetooth is off")
        case .bluetoothNotAllowed?:
            return Line(.problem, "Ring link", "Bluetooth is not allowed for Raavu (turn on Raavu in iPhone Settings > Privacy & Security > Bluetooth)")
        case .anotherRingPaired?:
            return Line(.check, "Ring link", "another ring is paired to this iPhone")
        case .ringNotRecognised?:
            return Line(.check, "Ring link", "a ring like yours was seen but not confirmed; choose your ring again")
        case .notFound?:
            return Line(.check, "Ring link", "the ring was not found nearby on the last try")
        case .interrupted?:
            return Line(.check, "Ring link", "the last sync stopped early")
        case .partial?:
            return Line(.check, "Ring link", "some replies were missing in the last sync")
        case .noRingChosen?, .cannotOpenData?, .dataFromNewerVersion?, nil:
            break
        }
        guard let good = f.log.lastGoodSync else {
            return Line(f.ringChosen ? .problem : .check, "Last sync", "this iPhone has never synced with the ring")
        }
        let age = now.timeIntervalSince(good)
        var status: Status = age <= syncLate ? .ok : age <= syncStale ? .check : .problem
        var detail = "last good sync \(ago(good, now: now))"
        if f.log.lastAttemptFailed, let tried = f.log.lastAttempt, tried > good {
            detail += "; the try after it failed"
            if status == .ok { status = .check }
        }
        return Line(status, "Last sync", detail)
    }

    static func logging(_ f: Facts) -> Line {
        // No sync can run while the stored file is from a newer version, so none is suggested.
        let blocked = f.problem == .dataFromNewerVersion
        switch f.loggingIsOn {
        case true?: return Line(.ok, "Overnight logging", "on")
        case false?: return Line(.check, "Overnight logging", "the ring hasn't confirmed the settings chosen in Raavu; "
                                 + (blocked ? "update Raavu first" : "a full sync checks them again"))
        case nil: return Line(.check, "Overnight logging", "not known; "
                              + (blocked ? "update Raavu first" : "a full sync reads the ring's settings"))
        }
    }

    static func database(_ f: Facts) -> Line {
        if f.problem == .dataFromNewerVersion {
            return Line(.problem, "Database", "saved by a newer version of Raavu; update Raavu to open it")
        }
        guard f.databaseOpened, f.problem != .cannotOpenData else {
            return Line(.problem, "Database", "the ring data on this iPhone could not be opened")
        }
        switch f.databaseOK {
        case true?: return Line(.ok, "Database", "opens, integrity check ok")
        case false?: return Line(.problem, "Database", "failed its integrity check; bring back a backup")
        case nil: return Line(.check, "Database", "not checked while a sync runs; try again in a minute")
        }
    }

    static func backups(_ f: Facts, now: Date) -> Line {
        guard f.backupFolderChosen else { return Line(.check, "Backups", "no folder chosen (Ring tab > Settings > Your backups)") }
        guard let last = f.lastBackupAt else {
            return Line(.check, "Backups", "folder chosen, no copy saved yet"
                        + (f.recoveryCode == .keyMissing ? "; the key for your recovery code is gone, so none can be saved" : ""))
        }
        let code: String
        switch f.recoveryCode {
        case .opensLastCopy: code = ""
        case .notSaved: code = "; no recovery code saved yet"
        case .newerThanLastCopy: code = "; your recovery code doesn't open it yet"
        case .keyMissing: code = "; the key for your recovery code is gone, so no new ones are saved"
        }
        return Line(now.timeIntervalSince(last) <= backupLate && f.recoveryCode == .opensLastCopy ? .ok : .check, "Backups",
                    "last copy saved \(ago(last, now: now))" + code)
    }
}
