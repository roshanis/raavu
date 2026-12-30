import Foundation

// SavedEntries: what the person tapped and started, kept in small files beside ring.db, as Your backups takes them along
// and brings them back. They are in a backup because an experiment is nothing without the tags and answers it is worked
// out from. A restore adds what this phone doesn't have and changes nothing that is here (promise D7).
//
// One more file goes with them: the corrected sleep times (`sleep-times.json`). RingKit reads and writes it, so the app
// hands its name and its rules in as `others`.

/// How many days (or experiments) of a backup were new here, the same here, and kept as they are here, and how many of
/// them this version of the app can't read.
public struct AddedEntries: Equatable, Sendable {
    public var new = 0
    public var same = 0
    public var kept = 0
    public var unread = 0

    public init(new: Int = 0, same: Int = 0, kept: Int = 0, unread: Int = 0) {
        self.new = new
        self.same = same
        self.kept = kept
        self.unread = unread
    }
}

public enum SavedEntries {
    public enum Kind: String, CaseIterable, Sendable {
        case tags, checkIns, experiments

        /// The file in the folder ring.db is in, and its name in a backup.
        public var fileName: String {
            switch self {
            case .tags: return DayTagFile.name
            case .checkIns: return MorningCheckInFile.name
            case .experiments: return ExperimentFile.name
            }
        }

        var label: String {
            switch self {
            case .tags: return "Tagged days"
            case .checkIns: return "Morning check-ins"
            case .experiments: return "Experiments"
            }
        }
    }

    public enum Outcome: Equatable, Sendable {
        case added(AddedEntries)
        /// The backup's file is damaged or from a newer version of the app.
        case notReadable
        /// This phone's own file could not be read or written.
        case notSaved
    }

    public struct Restored: Equatable, Sendable {
        /// Nil for the corrected sleep times.
        public let kind: Kind?
        public let outcome: Outcome

        public init(kind: Kind, outcome: Outcome) {
            self.kind = kind
            self.outcome = outcome
        }

        /// What became of the backup's corrected sleep times.
        public init(sleepTimes outcome: Outcome) {
            kind = nil
            self.outcome = outcome
        }

        private var label: String { kind?.label ?? "Corrected sleep times" }

        /// "Tagged days: 12 new, 3 already here, 1 kept as they are on this phone"
        public var line: String {
            func number(_ n: Int) -> String { Wording.steps(n) ?? "\(n)" }
            switch outcome {
            case .added(let n):
                return "\(label): \(number(n.new)) new, \(number(n.same)) already here"
                    + (n.kept > 0 ? ", \(number(n.kept)) kept as they are on this phone" : "")
                    + (n.unread > 0 ? ", \(number(n.unread)) that this version of the app can't read" : "")
            case .notReadable: return "\(label): this version of the app can't read them, so none were added"
            case .notSaved: return "\(label): could not be saved on this phone. Restore this backup again to add them"
            }
        }
    }

    /// A file that is there and can't be read now.
    public struct Unreadable: Error, Equatable {}

    /// The files for a backup, byte for byte as they are in `folder`, those named in `others` too. Throws when one is there
    /// but can't be read: a copy without it would take the place of an earlier one of the same day that has it.
    public static func files(in folder: URL, others: [String] = []) throws -> [String: Data] {
        try files(in: folder, others: others, reading: { try Data(contentsOf: $0) })
    }

    static func files(in folder: URL, others: [String] = [], reading: (URL) throws -> Data) throws -> [String: Data] {
        var out: [String: Data] = [:]
        for name in Kind.allCases.map(\.fileName) + others {
            let file = folder.appendingPathComponent(name)
            guard FileManager.default.fileExists(atPath: file.path) else { continue }
            guard let data = try? reading(file) else { throw Unreadable() }
            out[name] = data
        }
        return out
    }

    /// A mark of all the damage the files have seen: of the copies kept of damaged ones, in their order, and of a file that
    /// can't be read whole now. "" without any. The first save after a damage moves the file's bytes into a copy, so the
    /// mark stays; more damage, also with the same bytes as before, makes another one. A backup copy with another mark
    /// may be the only one with what was lost since, so it is not replaced (`PhoneBackupSave.save`). `others`: by name, the
    /// bytes of another file that can't be read now, nil when it can.
    public static func damage(in folder: URL, others: [String: Data?] = [:]) -> String {
        var mark: UInt64 = 0xcbf2_9ce4_8422_2325, none = true   // FNV-1a, 64 bits
        func add(_ label: String, _ file: URL, _ now: Data?) {
            for bytes in DayTagFile.damagedCopies(of: file).map({ (try? Data(contentsOf: $0)) ?? Data() }) + [now].compactMap({ $0 }) {
                none = false
                for byte in Data("\(label) \(bytes.count) ".utf8) + bytes { mark = (mark ^ UInt64(byte)) &* 0x100_0000_01b3 }
            }
        }
        for kind in Kind.allCases {
            let file = folder.appendingPathComponent(kind.fileName)
            let now: Data?
            switch kind {
            case .tags: now = DayTagFile.read(file).toKeep
            case .checkIns: now = MorningCheckInFile.read(file).toKeep
            case .experiments: now = ExperimentFile.read(file).toKeep
            }
            add(kind.rawValue, file, now)
        }
        for (name, now) in others.sorted(by: { $0.key < $1.key }) { add(name, folder.appendingPathComponent(name), now) }
        return none ? "" : String(mark, radix: 16)
    }

    /// Whether a backup with the files `new` has every day (or experiment) that one with the files `earlier` has, as it is
    /// there. Another answer for a day doesn't count: after a restore the one in `new` can be the older of the two. False
    /// when `earlier` has anything that can't be read here, unless `new` has the very same file. `others`: the same question
    /// for a file that isn't one of these, by its name.
    /// `changedSince`: another answer for a day does count. Only for two copies of one phone with no restore between them,
    /// where the later answer is the person's own newer one: before an old copy is cleared out.
    public static func holdsAll(of earlier: [String: Data], in new: [String: Data], changedSince: Bool = false,
                                others: [String: (_ earlier: Data, _ new: Data) -> Bool] = [:]) -> Bool {
        func addsNothing<Log>(_ earlier: (log: Log, skipped: Int)?, to new: Log?, with merge: (inout Log, Log) -> AddedEntries) -> Bool {
            guard let earlier, earlier.skipped == 0, var log = new else { return false }
            let counts = merge(&log, earlier.log)
            return counts.new == 0 && (changedSince || counts.kept == 0)
        }
        return earlier.allSatisfy { name, was in
            guard let now = new[name] else { return false }
            guard now != was else { return true }
            switch Kind.allCases.first(where: { $0.fileName == name }) {
            case .tags: return addsNothing(DayTagFile.parse(was), to: DayTagFile.parse(now)?.log) { $0.add($1) }
            case .checkIns:
                guard let old = MorningCheckInFile.parts(was), old.whole, let log = MorningCheckInFile.parse(now)?.log,
                      changedSince || old.log.order.allSatisfy({ log.order[$0.key] == $0.value }) else { return false }
                return addsNothing((old.log, old.skipped), to: log) { $0.add($1) }
            case .experiments: return addsNothing(ExperimentFile.parse(was), to: ExperimentFile.parse(now)?.log) { $0.add($1) }
            case nil: return others[name]?(was, now) ?? false
            }
        }
    }

    /// Adds what `files`, from a backup, has and `folder` doesn't. A file with nothing new is not written, and one that
    /// can't be read here is left as it is. A backup from before 0.7.1 has no files, so there is nothing to say.
    public static func restore(_ files: [String: Data], to folder: URL) -> [Restored] {
        Kind.allCases.compactMap { kind in
            guard let data = files[kind.fileName] else { return nil }
            let file = folder.appendingPathComponent(kind.fileName)
            let outcome: Outcome
            switch kind {
            case .tags:
                let was = DayTagFile.read(file)
                outcome = add(DayTagFile.parse(data), to: was.shownLog, with: { $0.add($1) }) { try DayTagFile.save($0, to: file, was: was) }
            case .checkIns:
                let was = MorningCheckInFile.read(file)
                outcome = add(MorningCheckInFile.parse(data), to: was.shownLog, with: { $0.add($1) }) { try MorningCheckInFile.save($0, to: file, was: was) }
            case .experiments:
                let was = ExperimentFile.read(file)
                outcome = add(ExperimentFile.parse(data), to: was.shownLog, with: { $0.add($1) }) { try ExperimentFile.save($0, to: file, was: was) }
            }
            return Restored(kind: kind, outcome: outcome)
        }
    }

    private static func add<Log>(_ backup: (log: Log, skipped: Int)?, to here: Log?, with merge: (inout Log, Log) -> AddedEntries,
                                 save: (Log) throws -> Void) -> Outcome {
        guard let backup else { return .notReadable }
        guard var log = here else { return .notSaved }
        var counts = merge(&log, backup.log)
        counts.unread = backup.skipped
        guard counts.new > 0 else { return .added(counts) }
        do { try save(log) } catch { return .notSaved }
        return .added(counts)
    }

    /// The entries by their key, the phone's own first.
    static func merge<Value: Equatable>(_ here: inout [String: Value], _ backup: [String: Value]) -> AddedEntries {
        var counts = AddedEntries()
        for (key, value) in backup {
            if let mine = here[key] {
                if mine == value { counts.same += 1 } else { counts.kept += 1 }
            } else {
                here[key] = value
                counts.new += 1
            }
        }
        return counts
    }
}
