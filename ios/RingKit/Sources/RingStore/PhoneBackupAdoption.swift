// RingStore: going on with the backups folder of an earlier install or a lost phone (issue 298). A new install has a new
// owner number, so the folder check refuses it the old folder: right for somebody else's, wrong for one's own. When the
// person has opened a copy in it and says that it is theirs, the marker gets this install's number.
//
// Rules:
// - Only the marker changes. No copy is touched, and none of them is ever replaced by this install: the app
//   records them as copies that stay (`WrittenCopy.stays`), so today's is set aside when this install saves its own.
// - Only while the folder is as it was when the person looked into it (`Seen`): the phone that stops is the one they meant.
//   Right before their yes counts, the app looks once more (`lookAgain`): with a newer backup there, the dates on the screen
//   are old. After the history came back, the folder is taken over only if it is still the same one then: the marker, the
//   backup that was opened, and no newer one. The new marker is written under a temporary name, then swapped in only while the
//   old one still has the bytes that were read.
// - The folder keeps its number. The phone that saved here before finds another owner number and stops.
// - Not while today's copy, or the one that was opened, is only in iCloud: another phone may just have saved it, and until
//   today's is here, this install could save nothing today while the other phone had stopped for it.
// - The Mac's backups folder and a marker this version can't read are refused, as before.
import Foundation
import RingTime

public enum PhoneBackupAdoption {
    public struct Adopted: Hashable, Sendable {
        /// The folder's number.
        public let folder: String
        /// The size of the earlier install's copy of today; nil when there is none.
        public let todaysBytes: Int64?
    }

    /// The folder as it was when the person looked into it.
    public struct Seen: Equatable, Sendable {
        public var marker: PhoneBackupFolder.MarkerRead
        /// The backups by name, also those only in iCloud, with their sizes where these are known.
        private var backups: [String: Backup]

        private struct Backup: Equatable {
            let day: RingDay
            let bytes: Int64?
        }

        public init(marker: PhoneBackupFolder.MarkerRead, listing: [ListedBackup]) {
            self.marker = marker
            let sizes = Dictionary(listing.map { ($0.name, $0.bytes) }, uniquingKeysWith: { a, _ in a })
            backups = Dictionary(FoundBackup.all(in: listing.map(\.name)).map {
                ($0.fileName, Backup(day: $0.day, bytes: sizes[$0.fileName] ?? nil))
            }, uniquingKeysWith: { a, _ in a })
        }

        /// Whether `now` has a backup made after `day` that wasn't there, or that has another size. One that has only been
        /// downloaded since is the same.
        func hasNewer(than day: RingDay, in now: Seen) -> Bool {
            now.backups.contains { name, backup in
                guard backup.day > day else { return false }
                guard let before = backups[name] else { return true }
                return before.bytes.flatMap { old in backup.bytes.map { $0 != old } } ?? false
            }
        }
    }

    /// The backup that the person looked into: its name, its day, and the SHA-256 of the file.
    public struct Opened: Equatable, Sendable {
        let name: String
        let day: RingDay
        let digest: String

        public init(_ backup: FoundBackup, digest: String) {
            name = backup.fileName
            day = backup.day
            self.digest = digest
        }
    }

    /// Before the history comes back. Nil when the dates on the screen are old: the backup that was opened is another file now,
    /// or, unless the person chose it from the list themselves (`chosen`), there is a newer one than they were shown. Otherwise
    /// the folder as it is now, with the marker from then; one that only arrives now is taken as it is. A folder or file that
    /// can't be read now changes nothing: what was opened is a private copy, and `adopt` looks again.
    public static func lookAgain(_ access: PhoneBackupFolderAccess, since seen: Seen, opened: Opened, chosen: Bool) -> Seen? {
        guard let listing = try? access.list() else { return seen }
        var now = Seen(marker: seen.marker, listing: listing)
        if !chosen, seen.hasNewer(than: opened.day, in: now) { return nil }
        if access.isOnThisPhone(opened.name), let digest = try? access.digest(of: opened.name), digest != opened.digest { return nil }
        if now.marker == .notDownloaded { now.marker = access.readMarker(listed: listing.map(\.name)) }
        return now
    }

    /// Makes the folder this install's. A folder that is this install's already stays as it is. `seen` is the folder as it was
    /// right before the history in `opened` came back; `newFolder` a new random folder number, for copies that lie in a folder
    /// without a marker.
    public static func adopt(_ access: PhoneBackupFolderAccess, seen: Seen, opened: Opened, owner: String, today: RingDay,
                             newFolder: String) -> Result<Adopted, PhoneBackupProblem> {
        guard let listing = try? access.list() else { return .failure(.noAccess) }
        let todays = PhoneBackupName(day: today), names = listing.map(\.name)
        guard !names.contains(todays.placeholderName), !names.contains(todays.fileName) || access.isOnThisPhone(todays.fileName),
              access.isOnThisPhone(opened.name), let digest = try? access.digest(of: opened.name) else { return .failure(.notReadable) }
        guard digest == opened.digest, !seen.hasNewer(than: opened.day, in: Seen(marker: seen.marker, listing: listing)) else {
            return .failure(.otherOwner)
        }
        return take(access, names: names, seen: seen.marker, owner: owner, newFolder: newFolder).map { folder in
            Adopted(folder: folder, todaysBytes: listing.first { $0.name == todays.fileName }?.bytes)
        }
    }

    private static func take(_ access: PhoneBackupFolderAccess, names: [String], seen: PhoneBackupFolder.MarkerRead, owner: String,
                             newFolder: String) -> Result<String, PhoneBackupProblem> {
        guard !owner.isEmpty, !newFolder.isEmpty else { return .failure(.notSaved) }
        let was = access.readMarker(listed: names)
        let verdict = PhoneBackupFolder.verdict(names: names, marker: was, owner: owner)
        if verdict == .macFolder { return .failure(.macFolder) }
        if verdict == .notReadable || seen == .notDownloaded { return .failure(.notReadable) }
        guard was == seen else { return .failure(.otherOwner) }
        var replaced: Data?
        let folder: String
        switch verdict {
        case .macFolder, .notReadable: return .failure(.notReadable)   // handled above
        case .ready(writeMarker: false, let number?): return .success(number)
        case .ready: folder = newFolder
        case .otherOwner:
            guard case .bytes(let data) = was else {
                folder = newFolder   // copies without a marker
                break
            }
            guard let marker = PhoneBackupFolder.marker(data) else { return .failure(.otherOwner) }
            folder = marker.folder
            replaced = data
        }
        guard let temp = PhoneBackupSave.firstFree(PhoneBackupFolder.markerTempNames, listed: Set(names)) else {
            return .failure(.notSaved)
        }
        do {
            try access.create(temp, contents: PhoneBackupFolder.markerData(owner: owner, folder: folder))
            if let replaced {
                try access.replace(PhoneBackupFolder.markerName, with: temp, expecting: RingSHA256.hex(replaced))
            } else {
                try access.rename(temp, to: PhoneBackupFolder.markerName)
            }
        } catch {
            return .failure(.notSaved)
        }
        return .success(folder)
    }
}
