// RingStore: the names of the phone's own backups in the folder its owner chose, and which of them
// this install wrote. The twin of MacBackupName: the phone writes "ring-phone-YYYY-MM-DD.db.gz" (the
// phone's local date, gzip-compressed), through a temporary ".ring-phone-YYYY-MM-DD.db.gz.tmp" (or,
// when that name is taken by a leftover, ".ring-phone-YYYY-MM-DD.1.db.gz.tmp" up to ".9.db.gz.tmp")
// and a rename. Earlier versions wrote uncompressed "ring-phone-YYYY-MM-DD.db"; both formats are
// recognised on read and restore. iCloud Drive may list a file it has not downloaded as
// ".ring-phone-YYYY-MM-DD.db.gz.icloud" (or ".ring-phone-YYYY-MM-DD.db.icloud").
//
// A Mac backup name ("ring-YYYY-MM-DD.db" / ".db.gz", 18 / 21 characters) is never a phone backup
// name (24 / 27 characters, "ring-phone-" first), and the other way round.
//
// Names and sizes only: the app lists the folder and passes them in, so this is tested without files.
import RingTime

/// One dated backup the phone saved, recognised from its file name.
public struct PhoneBackupName: Hashable, Comparable, Sendable {
    /// The name as listed in the folder.
    public let listedName: String
    /// The day in the name (the phone's local date when the copy was made).
    public let day: RingDay
    /// True for iCloud Drive's stand-in for a file it has not downloaded yet
    /// (".ring-phone-YYYY-MM-DD.db.gz.icloud" or ".ring-phone-YYYY-MM-DD.db.icloud").
    public let isCloudPlaceholder: Bool
    /// True for a gzip-compressed backup (".db.gz"), false for a legacy uncompressed ".db".
    public let isCompressed: Bool

    /// Nil unless `listedName` is exactly "ring-phone-YYYY-MM-DD.db.gz" or "ring-phone-YYYY-MM-DD.db"
    /// with a real date, or its iCloud stand-in. Temporary copies, Mac backups, other names and paths are nil.
    public init?(_ listedName: String) {
        var core = Substring(listedName)
        var placeholder = false
        if core.hasPrefix("."), core.hasSuffix(".icloud") {
            core = core.dropFirst().dropLast(".icloud".count)
            placeholder = true
        }
        let compressed: Bool
        let iso: Substring
        if core.utf8.count == 27, core.hasPrefix(Self.prefix), core.hasSuffix(".db.gz") {
            compressed = true
            iso = core.dropFirst(Self.prefix.count).dropLast(6)
        } else if core.utf8.count == 24, core.hasPrefix(Self.prefix), core.hasSuffix(".db") {
            compressed = false
            iso = core.dropFirst(Self.prefix.count).dropLast(3)
        } else {
            return nil
        }
        guard let day = RingDay(iso: String(iso)) else { return nil }
        self.listedName = listedName
        self.day = day
        self.isCloudPlaceholder = placeholder
        self.isCompressed = compressed
    }

    /// The backup of `day` as the phone writes it (gzip-compressed by default).
    public init(day: RingDay, compressed: Bool = true) {
        self.day = day
        self.isCloudPlaceholder = false
        self.isCompressed = compressed
        self.listedName = compressed ? "ring-phone-\(day.iso).db.gz" : "ring-phone-\(day.iso).db"
    }

    static let prefix = "ring-phone-"

    private var ext: String { isCompressed ? ".db.gz" : ".db" }

    /// The backup's own file name, "ring-phone-YYYY-MM-DD.db.gz" or ".db" (also for a placeholder).
    public var fileName: String { "ring-phone-\(day.iso)\(ext)" }

    /// The temporary name the copy has while it is written, ".ring-phone-YYYY-MM-DD.db.gz.tmp"
    /// (or ".db.tmp" for uncompressed): the first of `tempNames`.
    public var tempName: String { ".ring-phone-\(day.iso)\(ext).tmp" }

    /// How many more temporary names follow the first one (".1" to ".9").
    public static let moreTempNames = 9

    /// The temporary name number `number` of this day: 0 is `tempName`, then
    /// ".ring-phone-YYYY-MM-DD.1.db.gz.tmp" and so on. No random or identifying part, never a backup name.
    public func numberedTempName(_ number: Int) -> String {
        number == 0 ? tempName : ".ring-phone-\(day.iso).\(number)\(ext).tmp"
    }

    /// Every temporary name a copy of this day may be written under, in the order they are tried: a try
    /// takes the first one that is not listed, so a leftover from a cut-off try never blocks a later one.
    public var tempNames: [String] { (0...Self.moreTempNames).map { numberedTempName($0) } }

    /// The names a file of this day is kept under when it is in the way and is not (or no longer) the
    /// copy this install wrote: "ring-phone-YYYY-MM-DD.set-aside-1.db.gz" to "-9". Not a backup name,
    /// so it is never listed, replaced or counted as this install's copy; the file itself is untouched.
    public var setAsideNames: [String] { (1...9).map { "ring-phone-\(day.iso).set-aside-\($0)\(ext)" } }

    /// iCloud Drive's stand-in name for this day's file, ".ring-phone-YYYY-MM-DD.db.gz.icloud" (or ".db.icloud").
    public var placeholderName: String { ".ring-phone-\(day.iso)\(ext).icloud" }

    /// Older day first; on the same day a placeholder sorts before a downloaded file, and a legacy
    /// uncompressed ".db" sorts before a compressed ".db.gz".
    public static func < (a: PhoneBackupName, b: PhoneBackupName) -> Bool {
        if a.day != b.day { return a.day < b.day }
        if a.isCloudPlaceholder != b.isCloudPlaceholder { return a.isCloudPlaceholder }
        if a.isCompressed != b.isCompressed { return !a.isCompressed }
        return a.listedName < b.listedName
    }

    /// Every phone backup in a folder listing, oldest first. Other names are left out.
    public static func backups(in names: [String]) -> [PhoneBackupName] {
        names.compactMap(PhoneBackupName.init).sorted()
    }

    /// The days that have a phone backup (a file or its stand-in), newest first, each once.
    public static func days(in names: [String]) -> [RingDay] {
        var seen = Set<RingDay>()
        return backups(in: names).reversed().compactMap { seen.insert($0.day).inserted ? $0.day : nil }
    }

    /// The newest phone backup in a folder listing (the downloaded file when both it and its
    /// placeholder are listed, preferring ".db.gz" over ".db" on the same day), or nil when there is none.
    public static func newest(in names: [String]) -> PhoneBackupName? {
        backups(in: names).last
    }
}

/// One name in a folder listing, with its size in bytes: nil for an iCloud stand-in, a folder, or a
/// file whose size could not be read.
public struct ListedBackup: Hashable, Sendable {
    public let name: String
    public let bytes: Int64?

    public init(name: String, bytes: Int64?) {
        self.name = name
        self.bytes = bytes
    }
}

/// One copy this install wrote: the folder number of the marker it was written under, the day in its
/// name ("YYYY-MM-DD"), its written file size in bytes, and optionally the SHA-256 of the verified
/// uncompressed SQLite snapshot (used to skip writing duplicate backups when nothing changed).
/// RingDiaryCore's `PhoneBackupState.Copy` has the same fields.
public struct WrittenCopy: Codable, Hashable, Sendable {
    public var folder: String
    public var day: String
    public var bytes: Int64
    public var contentSHA256: String?
    /// Digest of the actual file, including any encryption. Absent on older records.
    public var fileSHA256: String?
    /// The mark of what damage the app's own files had seen by then (`SavedEntries.damage`), "" without any. Absent on
    /// records from before 0.7.1, whose copies hold none of these files.
    public var damage: String?
    /// True for a copy that `PhoneBackupClearing` never removes and never looks into again, and that no copy of the same day
    /// takes the place of: it holds something that a later copy lacked, or there was a restore since. Absent otherwise.
    public var stays: Bool?

    public init(folder: String, day: String, bytes: Int64, contentSHA256: String? = nil, fileSHA256: String? = nil,
                damage: String? = nil, stays: Bool? = nil) {
        self.folder = folder
        self.day = day
        self.bytes = bytes
        self.contentSHA256 = contentSHA256
        self.fileSHA256 = fileSHA256
        self.damage = damage
        self.stays = stays
    }
}

/// How many of its own copies this install keeps in the folder once it saves them by itself (`PhoneBackupClearing`).
public struct PhoneBackupKeep: Hashable, Sendable {
    /// The newest ones.
    public var newest: Int
    /// From before those, one a week for this many weeks that have a copy.
    public var weeks: Int

    public init(newest: Int, weeks: Int) {
        self.newest = newest
        self.weeks = weeks
    }

    public static let standard = PhoneBackupKeep(newest: 7, weeks: 8)
}

public enum PhoneBackupRetention {
    /// The copies in this folder that `keep` has no place for, oldest first. Only copies this install wrote and that are
    /// there now count (`isOwnCopy`), so another phone's files are never in the answer and never take up a place. Weeks run
    /// from Monday to Sunday and each keeps its newest copy, so the copy a week keeps doesn't change as days go by. What
    /// counts is copies, not time: after months without a backup, the old ones are all still in their places. A copy with
    /// a day after `today` (the clock was wrong) is left out of all this.
    public static func pastTheirPlace(listing: [ListedBackup], written: [WrittenCopy], folder: String, today: RingDay,
                                      keep: PhoneBackupKeep) -> [WrittenCopy] {
        var days = Set<RingDay>()
        let own = written.compactMap { copy -> (day: RingDay, copy: WrittenCopy)? in
            guard copy.folder == folder, let day = RingDay(iso: copy.day), day <= today, copy.contentSHA256 != nil,
                  isOwnCopy(name: PhoneBackupName(day: day), listing: listing, written: [copy], folder: folder),
                  days.insert(day).inserted else { return nil }
            return (day, copy)
        }.sorted { $0.day > $1.day }
        func week(_ day: RingDay) -> Int { day.daysSince1970 - day.weekday }
        var kept = Set(own.prefix(max(keep.newest, 1)).map { week($0.day) }), weeks = 0
        var past: [WrittenCopy] = []
        for (day, copy) in own.dropFirst(max(keep.newest, 1)) {
            // The week's newest copy comes first here, or is among the newest of all.
            if weeks < keep.weeks, kept.insert(week(day)).inserted { weeks += 1 } else { past.append(copy) }
        }
        return past.reversed()
    }

    /// Whether the specific backup `name` in this folder is a copy this install wrote:
    /// listed as a downloaded file (not only its stand-in), and `written` has an entry with this
    /// folder's number, that day and exactly the listed size. Anything else is someone else's.
    public static func isOwnCopy(name: PhoneBackupName, listing: [ListedBackup], written: [WrittenCopy],
                                 folder: String) -> Bool {
        guard !name.isCloudPlaceholder, !folder.isEmpty,
              let listed = listing.first(where: { $0.name == name.fileName }), let bytes = listed.bytes else {
            return false
        }
        return written.contains { $0.folder == folder && $0.day == name.day.iso && $0.bytes == bytes }
    }

    /// Whether the file of `day` in this folder is a copy this install wrote, so it may be replaced.
    /// Checks the current compressed backup name first, then legacy uncompressed ".db".
    public static func isOwnCopy(day: RingDay, listing: [ListedBackup], written: [WrittenCopy],
                                 folder: String) -> Bool {
        let compressed = PhoneBackupName(day: day, compressed: true)
        if listing.contains(where: { $0.name == compressed.fileName }) {
            return isOwnCopy(name: compressed, listing: listing, written: written, folder: folder)
        }
        return isOwnCopy(name: PhoneBackupName(day: day, compressed: false), listing: listing, written: written,
                         folder: folder)
    }
}
