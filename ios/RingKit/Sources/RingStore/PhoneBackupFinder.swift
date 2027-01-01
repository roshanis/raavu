// RingStore: finding the copies of an earlier install (or a lost phone) in the folder the person picks, and looking into
// one before anything is restored (issue 298). Two people on one Apple account hold each other's keys, so a copy that opens
// is not yet a copy of the right person: the app shows from when to when it goes, and the person says that it is theirs.
// Everything here only reads.
import Foundation
import RingTime

/// A copy in a folder listing: a day's backup, or one that was kept beside it ("set-aside").
public struct FoundBackup: Hashable, Sendable, Identifiable {
    /// The file's own name, also while iCloud lists only its stand-in.
    public let fileName: String
    /// The day it was made.
    public let day: RingDay
    /// 1 to 9 for a copy that was set aside; nil for the day's own.
    public let setAside: Int?
    /// Only iCloud's stand-in is listed: the file has to be downloaded first.
    public let needsDownload: Bool
    public var id: String { fileName }

    private init?(listed: String) {
        var core = listed
        if core.hasPrefix("."), core.hasSuffix(".icloud") {
            core = String(core.dropFirst().dropLast(".icloud".count))
            needsDownload = true
        } else {
            needsDownload = false
        }
        fileName = core
        if let name = PhoneBackupName(core), !name.isCloudPlaceholder {
            day = name.day
            setAside = nil
            return
        }
        guard core.hasPrefix(PhoneBackupName.prefix),
              let day = RingDay(iso: String(core.dropFirst(PhoneBackupName.prefix.count).prefix(10))),
              let at = [true, false].lazy.compactMap({ PhoneBackupName(day: day, compressed: $0).setAsideNames.firstIndex(of: core) }).first
        else { return nil }
        self.day = day
        setAside = at + 1
    }

    /// Every copy in a folder listing, the newest day first. Of one day the day's own copy comes first, then the one set
    /// aside last.
    public static func all(in names: [String]) -> [FoundBackup] {
        var found: [String: FoundBackup] = [:]
        for backup in names.compactMap(FoundBackup.init(listed:)) where found[backup.fileName]?.needsDownload != false {
            found[backup.fileName] = backup
        }
        return found.values.sorted { a, b in
            if a.day != b.day { return a.day > b.day }
            if a.setAside != b.setAside { return (a.setAside ?? .max) > (b.setAside ?? .max) }
            return a.fileName > b.fileName   // ".db.gz" before an older version's ".db"
        }
    }
}

/// What is in a copy, for the person to recognise it by, and the proof of which file it was.
public struct PhoneBackupLook: Hashable, Sendable {
    /// The first and last day with a reading or a night: a reading of 0 counts only when there is no other.
    public let firstDay: RingDay
    public let lastDay: RingDay
    public let nights: Int
    /// The id of the key that opened it; nil for a copy from before copies were locked.
    public let keyID: Data?
    /// The file as it is in the folder, for the record that this install may go on with it (`WrittenCopy`).
    public let bytes: Int64
    public let fileSHA256: String

    public init(firstDay: RingDay, lastDay: RingDay, nights: Int, keyID: Data?, bytes: Int64, fileSHA256: String) {
        self.firstDay = firstDay
        self.lastDay = lastDay
        self.nights = nights
        self.keyID = keyID
        self.bytes = bytes
        self.fileSHA256 = fileSHA256
    }

    /// Why a copy can't be looked into.
    public enum Problem: Error, Hashable, Sendable {
        /// Locked with a key this phone doesn't hold: its id, which a recovery code is checked against.
        case noKey(Data)
        /// Locked with a password, as Raavu for Android does.
        case password
        case newerVersion
        case tooLarge
        /// Cut off, changed, or no backup at all.
        case damaged
        /// Sound, but without a single reading or night (`RingDatabase.hasReadings`, without which no copy is saved).
        case empty
        /// Still in iCloud (or another service) after the wait.
        case notDownloaded
        /// The file couldn't be read or copied now.
        case notRead
    }

    /// Looks into the private copy at `path`. What is unpacked on the way lies in a folder of its own beside it, which is
    /// removed before this returns.
    public static func read(_ path: String, keys: [Data], sealer: BackupSealer) throws -> PhoneBackupLook {
        let file: Data
        do { file = try Data(contentsOf: URL(fileURLWithPath: path)) } catch { throw Problem.notRead }
        let work = URL(fileURLWithPath: path).deletingLastPathComponent()
            .appendingPathComponent("look-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: work) }
        var opened = path
        var keyID: Data?
        do {
            if BackupLock.isLocked(file) {
                let header = try BackupLockHeader.read(file)
                guard header.kind == .appKey else { throw Problem.password }
                guard let key = BackupLock.key(for: file, among: keys) else { throw Problem.noKey(header.keyID) }
                keyID = header.keyID
                opened = work.appendingPathComponent("opened.db.gz").path
                try BackupLock.unlock(file, key: key, sealer: sealer).write(to: URL(fileURLWithPath: opened))
            }
            if BackupGzip.isGzipFile(atPath: opened) {
                let database = work.appendingPathComponent("copy.db").path
                try BackupGzip.decompress(from: opened, to: database)
                opened = database
            }
            let copy = try SQLiteConnection.openReadOnly(path: opened)
            _ = try HistoryImport.checkSource(copy)
            func days(zeros: Bool) throws -> (first: RingDay, last: RingDay)? {
                let row = try copy.query("""
                    SELECT MIN(day), MAX(day) FROM (
                      SELECT substr(ts, 1, 10) AS day FROM samples WHERE COALESCE(value, 0) <> 0 OR ?
                      UNION ALL SELECT wake_day FROM sleep_sessions)
                    """, [.integer(zeros ? 1 : 0)]).first?.compactMap { $0.string.flatMap(RingDay.init(iso:)) } ?? []
                return row.count == 2 ? (row[0], row[1]) : nil
            }
            guard let days = try days(zeros: false) ?? days(zeros: true) else { throw Problem.empty }
            return PhoneBackupLook(firstDay: days.first, lastDay: days.last,
                                   nights: try copy.scalar("SELECT COUNT(*) FROM sleep_sessions")?.int ?? 0,
                                   keyID: keyID, bytes: Int64(file.count), fileSHA256: RingSHA256.hex(file))
        } catch let problem as Problem {
            throw problem
        } catch BackupLockError.newerVersion {
            throw Problem.newerVersion
        } catch HistoryImportError.newerFormat {
            throw Problem.newerVersion
        } catch BackupGzipError.tooLarge {
            throw Problem.tooLarge
        } catch {
            throw Problem.damaged
        }
    }
}

/// The folder the person picked, as the search sees it.
public protocol PhoneBackupReading {
    /// Every name in the folder, hidden names included. A file that iCloud hasn't brought to this phone comes as its
    /// stand-in (".name.icloud"), also where iOS lists it under its own name.
    func names() throws -> [String]
    /// Has the file `name` brought to this phone and waits a while for it. False when it isn't here then.
    func download(_ name: String) -> Bool
    /// The first `count` bytes of the file `name`.
    func start(of name: String, count: Int) throws -> Data
    /// Copies the file `name` to the new local file `path`.
    func copyOut(_ name: String, toNewFileAt path: String) throws
}

/// Finds the newest copy that opens. Where a newer one doesn't, it says which and why: nobody should get an older copy back
/// and think it was the newest.
public struct PhoneBackupSearch {
    /// A copy that opened, as a private file in `work`, still locked if it was.
    public struct Opened: Hashable, Sendable {
        public let backup: FoundBackup
        public let look: PhoneBackupLook
        public let path: String
    }

    public struct Skipped: Hashable, Sendable {
        public let backup: FoundBackup
        public let problem: PhoneBackupLook.Problem
    }

    public struct Found: Hashable, Sendable {
        /// Every copy in the folder, newest first.
        public var all: [FoundBackup] = []
        public var opened: Opened?
        /// The newer ones that didn't open, or all that were tried when none did.
        public var skipped: [Skipped] = []

        /// The ids of the keys that this phone lacks: a recovery code is typed for these.
        public var missingKeys: Set<Data> {
            Set(skipped.compactMap { if case .noKey(let id) = $0.problem { return id } else { return nil } })
        }
    }

    /// The search gives up after this many copies. Only iCloud says which files aren't on the phone yet; in another
    /// service's folder reading the start of one can already download all of it.
    static let mostTries = 10
    /// Of these, at most this many that have to be downloaded: each can take minutes.
    static let mostDownloads = 5

    let folder: PhoneBackupReading
    /// The search's own temporary folder, which the caller removes.
    let work: URL
    /// Every key this phone holds.
    let keys: [Data]
    let sealer: BackupSealer

    public init(folder: PhoneBackupReading, work: URL, keys: [Data], sealer: BackupSealer) {
        self.folder = folder
        self.work = work
        self.keys = keys
        self.sealer = sealer
    }

    /// Throws only when the folder can't be listed.
    public func newest() throws -> Found {
        var found = Found(all: FoundBackup.all(in: try folder.names()))
        var downloads = 0
        for backup in found.all.prefix(Self.mostTries) {
            if backup.needsDownload {
                guard downloads < Self.mostDownloads else {
                    found.skipped.append(Skipped(backup: backup, problem: .notDownloaded))
                    continue
                }
                downloads += 1
            }
            switch open(backup) {
            case .success(let opened):
                found.opened = opened
                return found
            case .failure(let problem):
                found.skipped.append(Skipped(backup: backup, problem: problem))
            }
        }
        return found
    }

    /// Opens one copy. A locked one is copied out only when this phone has its key.
    public func open(_ backup: FoundBackup) -> Result<Opened, PhoneBackupLook.Problem> {
        guard !backup.needsDownload || folder.download(backup.fileName) else { return .failure(.notDownloaded) }
        do {
            let start = try folder.start(of: backup.fileName, count: BackupLockHeader.size)
            if let header = try? BackupLockHeader.read(start), header.kind == .appKey, BackupLock.key(for: start, among: keys) == nil {
                return .failure(.noKey(header.keyID))
            }
            let own = work.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: own, withIntermediateDirectories: false)
            let path = own.appendingPathComponent(backup.fileName).path
            do {
                try folder.copyOut(backup.fileName, toNewFileAt: path)
                return .success(Opened(backup: backup, look: try PhoneBackupLook.read(path, keys: keys, sealer: sealer), path: path))
            } catch {
                try? FileManager.default.removeItem(at: own)
                throw error
            }
        } catch {
            return .failure(error as? PhoneBackupLook.Problem ?? .notRead)
        }
    }
}
