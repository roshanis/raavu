// RingHealth: what this app has to remember about entries in Health that its ledger can't know: those from before
// "Delete all my data", which takes the ledger with it, and those of an earlier install. One rule covers them, for sleep
// and steps alike: every day up to a noted date is left alone in Health. An export never writes, replaces or deletes
// anything of it. Only a removal the person asks for (`HealthExporter.removeAll`) does.
// Source of truth: `HealthPlan.allGroups`, which plans nothing for those days.
import Foundation
import RingStore
import RingTime

/// A small JSON file with one date. No readings, and nothing about what was sent or removed.
public struct HealthKept: Equatable, Sendable {
    /// The last day (a night by its wake day) that is left alone, or nil when nothing is noted yet.
    public private(set) var through: RingDay?

    public init(through: RingDay? = nil) { self.through = through }

    func covers(_ day: RingDay) -> Bool { through.map { day <= $0 } ?? false }

    /// Two days after `today`. An entry can carry tomorrow's date, and at the ends of the world's time zones the day
    /// after's, when the phone travelled west.
    private static func last(_ today: RingDay) -> RingDay { today.adding(days: 2) ?? today }

    // MARK: the file

    private static let version = 1
    /// Far more than this app ever writes.
    private static let largest = 4096

    private static func staging(_ url: URL) -> URL { url.appendingPathExtension("new") }

    /// What is at a place.
    private enum Found {
        case nothing
        case note(HealthKept)
        /// Anything this app does not write, also a folder or a link, with the day that can still be made out.
        case damage(RingDay?)

        var day: RingDay? {
            switch self {
            case .nothing: return nil
            case .note(let kept): return kept.through
            case .damage(let day): return day
            }
        }

        var isNote: Bool { if case .note = self { true } else { false } }
    }

    /// Looks at `url` itself, never at what a link leads to. Throws when the phone can't say or can't read it.
    private static func find(_ url: URL) throws -> Found {
        guard let type = try FileType.of(url.path) else { return .nothing }
        guard type == S_IFREG else { return .damage(nil) }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let data = try file.read(upToCount: largest + 1) ?? Data()
        guard data.count <= largest, let said = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        else { return .damage(nil) }
        let day = (said["through"] as? String).flatMap(RingDay.init(iso:))
        guard let day, said["version"] as? Int == version, said.count == 2 else { return .damage(day) }
        return .note(HealthKept(through: day))
    }

    /// The note at `url`; empty when there is none. Anything there that this app does not write is replaced by a note
    /// up to two days after `today`, or up to the day it can still make out when that is later. So damage never
    /// shortens what is left alone, nor stops sending for good. Throws when the phone can't read or replace it: then
    /// nothing may be sent, and nothing deleted.
    public static func load(_ url: URL, today: RingDay) throws -> HealthKept {
        let main = try find(url), new = try find(staging(url))
        if case .note(let kept) = main { return kept }
        switch (main, new) {
        case (.nothing, .nothing):
            return HealthKept()
        case (.nothing, .note(let kept)):
            // Stopped just before the note got its name.
            try putInPlace(url, flush: DiskFlush.flush)
            return kept
        default:
            let kept = HealthKept(through: [main.day, new.day, last(today)].compactMap { $0 }.max())
            try kept.write(url)
            return kept
        }
    }

    /// An install that starts with no data yet: an earlier one may have left entries in Health that this app can't see,
    /// made up to `today` at the latest. So today is noted. A note that is there stays (Delete all my data's is later).
    public static func noteInstall(_ url: URL, today: RingDay) throws {
        guard try load(url, today: today).through == nil else { return }
        try HealthKept(through: today).write(url)
    }

    /// Before every day this app can send: nothing is left alone, and that is decided for good.
    static let beforeAll = RingDay(iso: "2000-01-01")!

    /// The note for an export or a removal, made when there is none. That is an install from before this rule, or one whose
    /// `noteInstall` failed. With rows in the ledger, marks too, it was sending already and goes on as before. With none, an
    /// earlier install may have sent up to the day its database was made (`installed`, or `today` when that isn't known or
    /// is later), with two days more because that day is told in the time zone the phone is in now. Noted before the ledger
    /// changes: later it can no longer tell the two apart.
    public static func decide(_ url: URL, ledger: HealthLedger, installed: RingDay?, today: RingDay) throws -> HealthKept {
        let kept = try load(url, today: today)
        guard kept.through == nil else { return kept }
        let first = HealthKept(through: try ledger.isEmpty() ? last(min(installed ?? today, today)) : beforeAll)
        try first.write(url)
        return first
    }

    /// The note at `url` for showing it: nil when there is none, or it makes no sense or can't be read. Changes nothing.
    /// One that was stopped just before it got its name counts, as in `load`.
    public static func peek(_ url: URL) -> HealthKept? {
        switch try? find(url) {
        case .note(let kept)?: return kept
        case .nothing?:
            guard case .note(let kept)? = try? find(staging(url)) else { return nil }
            return kept
        case .damage?, nil: return nil
        }
    }

    /// Writes the note and has it on the disk before it returns: what comes next may be the deletion of the ledger. A
    /// stop at any moment leaves the old note or the new one, never neither.
    func write(_ url: URL, flush: (Int32) -> Bool = DiskFlush.flush,
               stage: (Data, URL) throws -> Void = { try $0.write(to: $1, options: .atomic) }) throws {
        guard let through else { return }
        let new = Self.staging(url)
        // The staged file can be the only one that tells a day, or the later one, damaged or not: it gets its name before
        // it is written anew. Not when the note is whole, or damaged and tells a later day: then that one is the copy to
        // keep until the new text has its name.
        let main = try Self.find(url)
        if !main.isNote, let staged = try Self.find(new).day, main.day.map({ $0 <= staged }) ?? true {
            try Self.putInPlace(url, flush: flush)
        }
        if try FileType.of(new.path) != nil { try FileManager.default.removeItem(at: new) }
        // A lone .new is read on restart. Publish it atomically so a stop cannot turn an upgrade into a
        // damaged note that holds back pending corrections. Any earlier date we need is already at url.
        let data = try JSONSerialization.data(withJSONObject: ["version": Self.version, "through": through.iso] as [String: Any],
                                              options: .sortedKeys)
        do {
            try stage(data, new)
        } catch {
            try? FileManager.default.removeItem(at: new)
            throw error
        }
        try Self.putInPlace(url, flush: flush)
    }

    /// Gives the staged file the note's name.
    private static func putInPlace(_ url: URL, flush: (Int32) -> Bool) throws {
        let new = staging(url), folder = url.deletingLastPathComponent()
        func flushed(_ url: URL) throws {
            let handle = open(url.path, O_RDONLY)
            guard handle >= 0 else { throw CocoaError(.fileWriteUnknown) }
            defer { close(handle) }
            guard flush(handle) else { throw CocoaError(.fileWriteUnknown) }
        }
        try flushed(new)
        if let type = try FileType.of(url.path), type != S_IFREG {
            // `rename` can't replace a folder. The staged file is on the disk under its name first: `load` takes it.
            try flushed(folder)
            try FileManager.default.removeItem(at: url)
        }
        guard rename(new.path, url.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
        try flushed(folder)
    }

    /// Before the ledger is deleted: everything in Health is left alone up to two days after `today`, or up to the last
    /// day in the ledger or the day already noted when one is later (the phone's clock may have been set back since).
    /// Whatever the ledger says or misses, no day is left out. `ledgerPath` is nil when there is no ledger. Throws when a
    /// ledger that may be whole can't be read, or the note is not certain to be on the disk: then the ledger must stay.
    ///
    /// `finishing`: the app was closed after the deletion and goes over everything again, maybe days later. The ledger
    /// goes only after the note is on the disk, so without one the day noted then stands, as the person was told. An
    /// install that sent before this rule (`beforeAll`) has no such day yet.
    public static func remember(ledgerPath: String?, note: URL, today: RingDay, finishing: Bool = false) throws {
        try remember(ledgerPath: ledgerPath, note: note, today: today, finishing: finishing, lastDay: HealthLedger.lastDay)
    }

    static func remember(ledgerPath: String?, note: URL, today: RingDay, finishing: Bool = false,
                         lastDay: (String) throws -> RingDay?) throws {
        let noted = try load(note, today: today).through
        if finishing, ledgerPath == nil, let noted, noted != beforeAll { return }
        let sent = try ledgerPath.flatMap(lastDay)
        try HealthKept(through: [noted, sent, last(today)].compactMap { $0 }.max()).write(note)
    }
}

/// The type of what is at a path, itself and not what a link leads to.
enum FileType {
    /// Nil when nothing is there. Throws when the phone can't say.
    static func of(_ path: String) throws -> mode_t? {
        var info = stat()
        if lstat(path, &info) == 0 { return info.st_mode & S_IFMT }
        guard errno == ENOENT else { throw CocoaError(.fileReadUnknown) }
        return nil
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
