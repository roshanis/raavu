// RingStore: putting a checked copy of the phone's database into the folder its owner chose. Every
// decision is here; the app only supplies the folder (`PhoneBackupFolderAccess`, coordinated file
// access on the phone) and runs it off the main thread.
//
// Rules:
// - The folder check (`PhoneBackupFolder.verdict`) runs first, every time. Anything but "ready" stops
//   here and nothing is written.
// - A folder without a marker gets this install's marker first: written under a temporary name and
//   renamed into place, never over an existing marker.
// - Today's file ("ring-phone-YYYY-MM-DD.db.gz") may be replaced only when it is this install's own
//   copy (`PhoneBackupRetention.isOwnCopy`: same folder number, day and size) AND its bytes still have
//   the digest this install recorded for it, checked again inside the same exclusive access as the
//   swap. An own copy without that proof (no digest on record, a different digest, or a file that
//   changed while the new copy was being written) is kept under a set-aside name and the fresh copy
//   takes today's name. With a `PhoneBackupComparison`, so is an own copy that holds anything the new one
//   doesn't: a history that was lost and partly synced again never takes the place of the full one. So is
//   every copy from before a restore (`WrittenCopy.stays`): it may be the one that the person's recovery code
//   opens, and the new one can have another key. Any other file of that day (compressed or legacy ".db"), or only its iCloud stand-in, is left as it is and
//   nothing is written ("today taken").
// - When the folder already has this install's newest backup with the exact same verified database
//   SHA-256 (`contentSHA256`) and verified file digest, no duplicate file is written
//   (`skippedUnchanged = true`). With a `PhoneBackupComparison`, only when it is locked with the same key
//   too: a copy whose key is gone is no backup.
// - The copy is written under a temporary name (".ring-phone-YYYY-MM-DD.db.gz.tmp", or the next free
//   one of `PhoneBackupName.tempNames`), its size and digest are checked, and only then is it renamed into place
//   (or swapped with this install's own file of that day). A cut-off write leaves only the temporary
//   name, never a half file under the real name.
// - Saving removes nothing from the folder. Only `PhoneBackupClearing` does, afterwards and by its own rules.
//   A temporary name that is already there (an earlier write that was cut off) is left alone, and this
//   try takes the next free temporary name of the sequence, so a leftover never blocks a later try.
//   Only when every name of the sequence is taken does the try end with "not saved", writing nothing.
import Foundation
import RingTime

/// The folder the person chose, as the backup sees it. Every call either does exactly what it says
/// or throws and changes nothing.
public protocol PhoneBackupFolderAccess {
    /// Every name in the folder (hidden names and iCloud stand-ins included), each with its size in
    /// bytes (nil for an iCloud stand-in, a folder, or a size that could not be read). Throws when the
    /// folder cannot be listed.
    func list() throws -> [ListedBackup]
    /// The marker (`PhoneBackupFolder.markerName`) as read; `listed` is the listing just taken.
    func readMarker(listed: [String]) -> PhoneBackupFolder.MarkerRead
    /// Creates the new file `name` holding `contents`. Throws, writing nothing, when `name` exists.
    func create(_ name: String, contents: Data) throws
    /// Copies the local file at `path` into the folder as the new file `name`. Throws when `name` exists.
    func copy(localFile path: String, to name: String) throws
    /// Renames `from` to `to` inside the folder. Throws, changing nothing, when `to` exists.
    func rename(_ from: String, to: String) throws
    /// Puts the folder's file `from` in place of its existing file `name`, but only while `name` still
    /// has the SHA-256 `digest`: the file is read and swapped inside one exclusive access, so no other
    /// writer can change it between the check and the swap. Afterwards only `name` exists. When `name`
    /// has any other bytes it throws `PhoneBackupFileChanged` and changes nothing.
    func replace(_ name: String, with from: String, expecting digest: String) throws
    /// The size of the folder's file `name` in bytes.
    func size(of name: String) throws -> Int64
    /// Re-read the file from the chosen folder. A listing alone cannot detect changed bytes.
    func digest(of name: String) throws -> String
    /// Copies the folder's file `name` to the new local file `path`, to look into it. Changes nothing in the
    /// folder.
    func copyOut(_ name: String, toNewFileAt path: String) throws
    /// Whether the file `name` is on this phone, not only in the cloud that the folder belongs to.
    func isOnThisPhone(_ name: String) -> Bool
    /// Removes the folder's file `name`, but only while it still has the SHA-256 `digest`: read and removed inside one
    /// exclusive access. With any other bytes it throws `PhoneBackupFileChanged` and changes nothing. The same access also
    /// holds the file `keeper`, which has everything that `name` has: unless it still has the SHA-256 `keeperDigest`, this
    /// throws `PhoneBackupKeeperChanged` and changes nothing. Only `PhoneBackupClearing` calls it.
    func remove(_ name: String, expecting digest: String, while keeper: String, has keeperDigest: String) throws
}

/// The folder can't do this.
struct PhoneBackupCannot: Error {}

extension PhoneBackupFolderAccess {
    /// For a folder whose caller compares the copies itself and gives `save` no `PhoneBackupComparison`.
    public func copyOut(_ name: String, toNewFileAt path: String) throws { throw PhoneBackupCannot() }
    /// For a folder that is never cleared out.
    public func isOnThisPhone(_ name: String) -> Bool { false }
    public func remove(_ name: String, expecting digest: String, while keeper: String, has keeperDigest: String) throws {
        throw PhoneBackupCannot()
    }
}

/// Thrown by `PhoneBackupFolderAccess.replace` and `remove` when the file no longer has the expected
/// bytes. Nothing was changed.
public struct PhoneBackupFileChanged: Error, Hashable, Sendable {
    public init() {}
}

/// Thrown by `PhoneBackupFolderAccess.remove` when the newer copy, for whose sake the old one could go, no longer has the
/// expected bytes. Nothing was changed.
public struct PhoneBackupKeeperChanged: Error, Hashable, Sendable {
    public init() {}
}

/// Why a backup was not saved, or why a chosen folder cannot be used.
public enum PhoneBackupProblem: Error, Hashable, Sendable {
    /// The folder cannot be reached (its bookmark does not resolve, or it cannot be listed).
    case noAccess
    /// The marker could not be read yet (still in iCloud).
    case notReadable
    /// It is the Mac's backups folder.
    case macFolder
    /// Another phone or an earlier install keeps its backups there.
    case otherOwner
    /// Today's file in the folder is not this install's own copy; it was left as it is.
    case todayTaken
    /// The copy could not be written.
    case notSaved

    /// Whether a folder the person has just chosen is kept when the check or its first backup ends with
    /// this: only a folder that passed the folder check ("ready") is kept.
    public var keepsChosenFolder: Bool {
        switch self {
        case .todayTaken, .notSaved: return true
        case .noAccess, .notReadable, .macFolder, .otherOwner: return false
        }
    }
}

/// What a backup will do in a folder that passed the check.
public struct PhoneBackupPlan: Hashable, Sendable {
    /// The marker to write first (the folder has none yet); nil when the folder already has this
    /// install's marker.
    public var markerToWrite: Data?
    /// The folder number the copy is written under.
    public var folder: String
    /// The backup's file name and day.
    public var name: PhoneBackupName
    /// True when today's file is this install's own copy and the new copy takes its place.
    public var replacesOwnCopy: Bool
}

/// A backup that was saved (or skipped because an identical verified backup is already in the folder).
public struct PhoneBackupSaved: Hashable, Sendable {
    /// The entry for the list of copies this install wrote.
    public var written: WrittenCopy
    /// Whether the marker was written in this run.
    public var wroteMarker: Bool
    /// Whether the copy took the place of this install's own earlier copy of the same day.
    public var replacedOwnCopy: Bool
    /// True when the database was unchanged since the newest verified copy still in the folder, so no
    /// duplicate file was written.
    public var skippedUnchanged: Bool
    /// The name today's earlier file was kept under, when it was no longer the file this install wrote
    /// (a different file of the same size, or the copy after damage), when the app's own files were damaged since, when
    /// it holds something the new copy doesn't, or when it is from before a restore; nil otherwise.
    public var setAsideName: String?

    public init(written: WrittenCopy, wroteMarker: Bool, replacedOwnCopy: Bool, skippedUnchanged: Bool = false,
                setAsideName: String? = nil) {
        self.written = written
        self.wroteMarker = wroteMarker
        self.replacedOwnCopy = replacedOwnCopy
        self.skippedUnchanged = skippedUnchanged
        self.setAsideName = setAsideName
    }
}

public enum PhoneBackupSave {
    /// Stream the file at the URL supplied by the folder coordinator.
    public static func fileDigest(at url: URL) throws -> String {
        try RingSHA256.hex(fileAtPath: url.path)
    }

    /// What a backup of `day` would do in a folder with this listing and marker, or why it cannot run.
    /// Pure. `newFolder` is the folder number to use when the folder has no marker yet.
    public static func plan(listing: [ListedBackup], marker: PhoneBackupFolder.MarkerRead, owner: String,
                            written: [WrittenCopy], day: RingDay,
                            newFolder: String) -> Result<PhoneBackupPlan, PhoneBackupProblem> {
        let names = listing.map(\.name)
        let folder: String
        var markerToWrite: Data?
        switch PhoneBackupFolder.verdict(names: names, marker: marker, owner: owner) {
        case .macFolder: return .failure(.macFolder)
        case .otherOwner: return .failure(.otherOwner)
        case .notReadable: return .failure(.notReadable)
        case .ready(writeMarker: true, _):
            guard !owner.isEmpty, !newFolder.isEmpty else { return .failure(.notSaved) }
            folder = newFolder
            markerToWrite = PhoneBackupFolder.markerData(owner: owner, folder: newFolder)
        case .ready(writeMarker: false, let number):
            guard let number, !number.isEmpty else { return .failure(.otherOwner) }
            folder = number
        }
        let name = PhoneBackupName(day: day)
        let legacy = PhoneBackupName(day: day, compressed: false)
        let todayListed = names.contains(name.fileName) || names.contains(name.placeholderName)
        let legacyListed = names.contains(legacy.fileName) || names.contains(legacy.placeholderName)
        var replaces = false
        if todayListed {
            guard PhoneBackupRetention.isOwnCopy(name: name, listing: listing, written: written, folder: folder) else {
                return .failure(.todayTaken)
            }
            replaces = true
        } else if legacyListed {
            // Do not shadow another install's legacy uncompressed copy of today.
            guard PhoneBackupRetention.isOwnCopy(name: legacy, listing: listing, written: written, folder: folder) else {
                return .failure(.todayTaken)
            }
        }
        return .success(PhoneBackupPlan(markerToWrite: markerToWrite, folder: folder, name: name,
                                         replacesOwnCopy: replaces))
    }

    /// The folder check and the plan, reading the folder only (nothing is written). The app runs it
    /// before it takes a snapshot, so no snapshot is made for a folder that cannot take it.
    public static func check(_ access: PhoneBackupFolderAccess, owner: String, written: [WrittenCopy],
                             day: RingDay) -> Result<PhoneBackupPlan, PhoneBackupProblem> {
        let listing: [ListedBackup]
        do { listing = try access.list() } catch { return .failure(.noAccess) }
        let marker = access.readMarker(listed: listing.map(\.name))
        return plan(listing: listing, marker: marker, owner: owner, written: written, day: day,
                    newFolder: "not-written")
    }

    /// Saves `copy` (a checked snapshot, `RingDatabase.writeBackup`) as the backup of `day` in the folder.
    /// The folder is listed and checked again first. `newFolder` is a new random folder number, used
    /// only when the folder has no marker yet. When `skipIfUnchanged` is true and the folder already
    /// holds this install's newest backup with the exact same `contentSHA256` and verified file digest, no
    /// duplicate copy is written. `damage` is the mark of what damage the app's own files have seen so far. When today's earlier
    /// copy has another one, that copy may be the only one with what was lost: it is set aside, not replaced.
    /// `comparison` looks into the earlier copies: today's is then replaced only when the new one holds all of it, and an
    /// unchanged backup is skipped only when it has the same key. Without it, the caller has to see to both.
    public static func save(_ copy: PhoneBackupCopy, day: RingDay, into access: PhoneBackupFolderAccess,
                            owner: String, written: [WrittenCopy],
                            newFolder: String, damage: String = "", comparison: PhoneBackupComparison? = nil,
                            skipIfUnchanged: Bool = true) -> Result<PhoneBackupSaved, PhoneBackupProblem> {
        let listing: [ListedBackup]
        do { listing = try access.list() } catch { return .failure(.noAccess) }
        let names = Set(listing.map(\.name))
        let marker = access.readMarker(listed: listing.map(\.name))
        let plan: PhoneBackupPlan
        switch Self.plan(listing: listing, marker: marker, owner: owner, written: written, day: day,
                         newFolder: newFolder) {
        case .failure(let problem): return .failure(problem)
        case .success(let p): plan = p
        }

        if skipIfUnchanged, plan.markerToWrite == nil, !copy.contentSHA256.isEmpty,
           let latest = written.filter({ $0.folder == plan.folder }).max(by: { $0.day < $1.day }),
           latest.contentSHA256 == copy.contentSHA256,
           let digest = latest.fileSHA256, !digest.isEmpty,
           let latestDay = RingDay(iso: latest.day) {
            let latestName = PhoneBackupName(day: latestDay, compressed: true)
            if PhoneBackupRetention.isOwnCopy(name: latestName, listing: listing, written: written,
                                              folder: plan.folder),
               (try? access.digest(of: latestName.fileName)) == digest,
               comparison?.isLockedAlike(latestName.fileName, digest: digest, as: copy, in: access) ?? true {
                return .success(PhoneBackupSaved(written: latest, wroteMarker: false,
                                                 replacedOwnCopy: false, skippedUnchanged: true))
            }
        }

        // Today's file is replaced only when it is proven to be the copy this install wrote. Name, day
        // and size are not proof: a different file of the same name and length would pass, and so would
        // this install's own copy after it was damaged. So the file must have the digest this install
        // recorded for it. Without that proof (no digest on record, as for copies made before digests
        // were kept, or a different digest) the file is kept under a set-aside name and the fresh copy
        // takes today's name. A file that cannot be read is left alone and nothing is written. A proven own
        // copy still stays when it holds something that the new one lacks.
        var setAside: String?
        var expected: String?
        if plan.replacesOwnCopy {
            let listedBytes = listing.first(where: { $0.name == plan.name.fileName })?.bytes
            let known = written.filter {
                $0.folder == plan.folder && $0.day == day.iso && $0.bytes == listedBytes && $0.fileSHA256?.isEmpty == false
            }
            var proven = false
            if !known.isEmpty {
                guard let inFolder = try? access.digest(of: plan.name.fileName) else { return .failure(.notSaved) }
                if let own = known.first(where: { $0.fileSHA256 == inFolder }), own.stays != true, damage == own.damage ?? damage,
                   comparison?.newCopyHoldsAll(of: plan.name.fileName, digest: inFolder, in: access) ?? true {
                    proven = true
                    expected = inFolder
                }
            }
            if !proven {
                guard let free = firstFree(plan.name.setAsideNames, listed: names) else {
                    return .failure(.todayTaken)
                }
                setAside = free
            }
        }

        // The temporary names are chosen before anything is written: the first of each sequence that is
        // not listed. With every name of a sequence that is needed taken, nothing is written.
        guard let temp = firstFree(plan.name.tempNames, listed: names) else { return .failure(.notSaved) }
        let markerTemp = firstFree(PhoneBackupFolder.markerTempNames, listed: names)
        if plan.markerToWrite != nil, markerTemp == nil { return .failure(.notSaved) }

        if let data = plan.markerToWrite, let markerTemp {
            do {
                try access.create(markerTemp, contents: data)
                try access.rename(markerTemp, to: PhoneBackupFolder.markerName)
            } catch {
                return .failure(.notSaved)
            }
        }

        do {
            try access.copy(localFile: copy.path, to: temp)
            guard try access.size(of: temp) == copy.bytes,
                  try access.digest(of: temp) == copy.sha256 else { return .failure(.notSaved) }
            if let expected {
                // The check above was made before the new copy was written. The swap checks the file
                // again in the same exclusive access; a file that changed in between is set aside.
                do {
                    try access.replace(plan.name.fileName, with: temp, expecting: expected)
                } catch is PhoneBackupFileChanged {
                    guard let free = firstFree(plan.name.setAsideNames, listed: names) else {
                        return .failure(.todayTaken)
                    }
                    setAside = free
                }
            }
            if let setAside {
                // Rename refuses a taken name, so nothing is ever overwritten on this path. Whatever
                // is under today's name at this moment is what is kept.
                try access.rename(plan.name.fileName, to: setAside)
                try access.rename(temp, to: plan.name.fileName)
            } else if expected == nil {
                try access.rename(temp, to: plan.name.fileName)
            }
        } catch {
            return .failure(.notSaved)
        }
        return .success(PhoneBackupSaved(
            written: WrittenCopy(folder: plan.folder, day: day.iso, bytes: copy.bytes,
                                 contentSHA256: copy.contentSHA256, fileSHA256: copy.sha256, damage: damage),
            wroteMarker: plan.markerToWrite != nil,
            replacedOwnCopy: plan.replacesOwnCopy && setAside == nil,
            skippedUnchanged: false,
            setAsideName: setAside
        ))
    }

    /// The first of `candidates` that is not in the listing, neither as itself nor as its iCloud stand-in
    /// ("." + name + ".icloud"); nil when every one is taken. Create, copy and rename still refuse a name
    /// that exists, so a name that appears after the listing ends the try instead of being overwritten.
    static func firstFree(_ candidates: [String], listed: Set<String>) -> String? {
        candidates.first { !listed.contains($0) && !listed.contains("." + $0 + ".icloud") }
    }
}
