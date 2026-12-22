// RingHealth: what "Delete all my data" has to remember about Health. That deletion takes the ledger with it, so
// afterwards this app no longer knows which entries there are its own. One rule covers them: every day up to a noted
// date is left alone in Health. Nothing of it is written, replaced or deleted by an export, only by "Remove what Raavu
// sent to Health" and by a later deletion that also removes from Health.
// Source of truth: `HealthPlan.allGroups`, which plans nothing for those days, `HealthLedger`, whose latest day the
// date is, and `HealthExporter.removeAll`, which notes what a removal came to.
import Foundation
import RingStore
import RingTime

/// A small JSON file, for each kind: the last day whose entries are left alone, whether older entries may be left
/// after a removal, and whether everything was removed. No readings. A kind it says nothing about is unknown: this app
/// may have sent some (an earlier install, a version that forgot what Health refused to delete).
public struct HealthKept: Equatable, Sendable {
    private var days: [HealthKind: RingDay] = [:]
    /// Kinds of which a removal could not reach everything, or was cut short.
    private var older: Set<HealthKind> = []
    /// Kinds of which everything was removed, and nothing was sent since.
    private var removed: Set<HealthKind> = []

    public init() {}

    public var isEmpty: Bool { days.isEmpty && older.isEmpty && removed.isEmpty }

    /// The last day (a night by its wake day) whose entries of `kind` are to be left alone, or nil.
    public func through(_ kind: HealthKind) -> RingDay? { days[kind] }

    /// Entries of `kind` that no identifier reaches may still be in Health.
    public func mayHoldOlder(_ kind: HealthKind) -> Bool { older.contains(kind) }

    /// Nothing of `kind` that this app sent is left in Health.
    public func isRemoved(_ kind: HealthKind) -> Bool { removed.contains(kind) }

    /// Every day of `kind` up to and including `day` is left alone. A later day already noted stays.
    public mutating func keep(_ kind: HealthKind, through day: RingDay) {
        days[kind] = max(days[kind] ?? day, day)
        removed.remove(kind)
    }

    /// A removal of `kind` starts. Until `setRemoved`, some of it may be left.
    public mutating func setOlder(_ kind: HealthKind) {
        older.insert(kind)
        removed.remove(kind)
    }

    /// Everything of `kind` was removed from Health: nothing of it is left to leave alone.
    public mutating func setRemoved(_ kind: HealthKind) {
        days[kind] = nil
        older.remove(kind)
        removed.insert(kind)
    }

    func covers(_ group: HealthGroup) -> Bool { days[group.kind].map { group.day <= $0 } ?? false }

    /// For when nothing can tell: up to two days after `today`. An entry can carry tomorrow's date, and at the ends of
    /// the world's time zones the day after's, when the phone travelled west.
    private mutating func keepEverything(_ kind: HealthKind, today: RingDay) {
        keep(kind, through: today.adding(days: 2) ?? today)
    }

    // MARK: the file

    private static let version = 1
    /// Far more than this app ever writes.
    private static let largest = 4096

    private static func staging(_ url: URL) -> URL { url.appendingPathExtension("new") }

    /// The type of what is at `url`, itself and not what a link leads to; nil when nothing is there. Throws when the
    /// phone can't say.
    private static func type(_ url: URL) throws -> mode_t? {
        var info = stat()
        if lstat(url.path, &info) == 0 { return info.st_mode & S_IFMT }
        guard errno == ENOENT else { throw CocoaError(.fileReadUnknown) }
        return nil
    }

    /// The note at `url`; empty when there is none. Anything there that this app does not write, also a folder or a
    /// link, is replaced by a note that leaves everything alone, up to the later of `today` + 2 and the days it can
    /// still make out. So damage never shortens what is left alone, nor stops sending for good. Throws when the phone
    /// can't read or replace it: then nothing may be sent, and nothing deleted.
    public static func load(_ url: URL, today: RingDay) throws -> HealthKept {
        // With only the staging file there, the first write was cut short, or the note was being replaced.
        let at = try type(url) == nil ? staging(url) : url
        guard let found = try type(at) else { return HealthKept() }
        let data = found == S_IFREG ? try read(at) : Data()
        if at == url, let kept = decode(data) { return kept }
        var kept = decode(data) ?? HealthKept()
        if kept.isEmpty {
            let said = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            for kind in HealthKind.allCases {
                if let day = (said?[kind.rawValue] as? String).flatMap(RingDay.init(iso:)) { kept.keep(kind, through: day) }
                kept.keepEverything(kind, today: today)
            }
        }
        try kept.write(url)
        return kept
    }

    /// The note at `url` for showing it: nil when there is none, or it makes no sense or can't be read. Changes nothing.
    public static func peek(_ url: URL) -> HealthKept? {
        guard (try? type(url)) == S_IFREG else { return nil }
        return (try? read(url)).flatMap(decode)
    }

    /// Before an export that sends `kinds`: the note, which no longer says that everything of them was removed.
    public static func loadForSending(_ url: URL, kinds: Set<HealthKind>, today: RingDay) throws -> HealthKept {
        var kept = try load(url, today: today)
        guard !kept.removed.isDisjoint(with: kinds) else { return kept }
        kept.removed.subtract(kinds)
        try kept.write(url)
        return kept
    }

    private static func read(_ url: URL) throws -> Data {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let data = try file.read(upToCount: largest + 1) ?? Data()
        return data.count > largest ? Data() : data
    }

    /// Nil for anything this app does not write: another version, a key it does not know, a day that is none, a kind
    /// that is both removed and left alone, or a note that says nothing.
    private static func decode(_ data: Data) -> HealthKept? {
        guard let said = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              said["version"] as? Int == version else { return nil }
        var kept = HealthKept()
        func kinds(_ value: Any) -> Set<HealthKind>? {
            guard let names = value as? [String] else { return nil }
            let kinds = names.compactMap(HealthKind.init(rawValue:))
            return kinds.count == names.count ? Set(kinds) : nil
        }
        for (key, value) in said where key != "version" {
            if let kind = HealthKind(rawValue: key) {
                guard let day = (value as? String).flatMap(RingDay.init(iso:)) else { return nil }
                kept.days[kind] = day
            } else if key == "older", let named = kinds(value) {
                kept.older = named
            } else if key == "removed", let named = kinds(value) {
                kept.removed = named
            } else {
                return nil
            }
        }
        guard !kept.isEmpty, kept.removed.isDisjoint(with: kept.older.union(kept.days.keys)) else { return nil }
        return kept
    }

    private func encoded() throws -> Data {
        var said: [String: Any] = ["version": Self.version]
        for (kind, day) in days { said[kind.rawValue] = day.iso }
        if !older.isEmpty { said["older"] = older.map(\.rawValue).sorted() }
        if !removed.isEmpty { said["removed"] = removed.map(\.rawValue).sorted() }
        return try JSONSerialization.data(withJSONObject: said, options: .sortedKeys)
    }

    /// Writes the note, or removes the file when it says nothing, and has it on the disk before it returns: what comes
    /// next may be the deletion of the ledger, and a power cut must never leave neither.
    public func write(_ url: URL) throws { try write(url, flush: DiskFlush.flush) }

    func write(_ url: URL, flush: (Int32) -> Bool) throws {
        let fm = FileManager.default, new = Self.staging(url), folder = url.deletingLastPathComponent()
        func flushed(_ url: URL) throws {
            let handle = open(url.path, O_RDONLY)
            guard handle >= 0 else { throw CocoaError(.fileWriteUnknown) }
            defer { close(handle) }
            guard flush(handle) else { throw CocoaError(.fileWriteUnknown) }
        }
        if try Self.type(new) != nil { try fm.removeItem(at: new) }   // of a write that was cut short, or damage
        if isEmpty {
            if try Self.type(url) != nil { try fm.removeItem(at: url) }
        } else {
            try encoded().write(to: new)
            try flushed(new)
            if let found = try Self.type(url), found != S_IFREG {
                // `rename` can't replace a folder. The staging file is on the disk under its name first: `load` takes it.
                try flushed(folder)
                try fm.removeItem(at: url)
            }
            guard rename(new.path, url.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
        }
        try flushed(folder)
    }

    /// Before the ledger is deleted: each kind it has rows of is left alone in Health up to the latest day of them,
    /// marks included (a mark can be an entry whose save landed), or up to the day already noted when that is later. A
    /// kind that was removed stays so. Of any other, and of both when the ledger can't be read, nobody can tell what is
    /// in Health: everything is left alone. `ledgerPath` is nil when there is no ledger. Looking changes nothing there.
    /// Throws when the note is not certain to be on the disk: then the ledger must stay.
    public static func remember(ledgerPath: String?, note: URL, today: RingDay) throws {
        var kept = try load(note, today: today)
        let last: [HealthKind: RingDay]?
        if let ledgerPath {
            last = try? type(URL(fileURLWithPath: ledgerPath)) == S_IFREG ? HealthLedger.lastDays(inFile: ledgerPath) : nil
        } else {
            last = [:]
        }
        for kind in HealthKind.allCases {
            if last == nil {
                kept.keepEverything(kind, today: today)
            } else if let day = last?[kind] {
                kept.keep(kind, through: day)
            } else if kept.through(kind) == nil, !kept.isRemoved(kind) {
                kept.keepEverything(kind, today: today)
            }
        }
        try kept.write(note)
    }
}

/// Waits until what was written is on the disk itself.
enum DiskFlush {
    static func flush(_ handle: Int32) -> Bool {
#if canImport(Darwin)
        // `fsync` alone leaves the data in the drive's own memory (Apple's fsync manual page).
        return flush(handle, full: { fcntl($0, F_FULLFSYNC) }, plain: { fsync($0) })
#else
        return flush(handle, full: { fsync($0) }, plain: { fsync($0) })
#endif
    }

    /// `plain` only where the disk has no `full`: any other failure means that the data may not be there.
    static func flush(_ handle: Int32, full: (Int32) -> Int32, plain: (Int32) -> Int32) -> Bool {
        if full(handle) == 0 { return true }
        guard errno == ENOTSUP || errno == ENOTTY || errno == EINVAL else { return false }
        return plain(handle) == 0
    }
}
