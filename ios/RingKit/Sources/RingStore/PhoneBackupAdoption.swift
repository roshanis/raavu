// RingStore: going on with the backups folder of an earlier install or a lost phone (issue 298). A new install has a new
// owner number, so the folder check refuses it the old folder: right for somebody else's, wrong for one's own. When the
// person has opened a copy in it and says that it is theirs, the marker gets this install's number.
//
// Rules:
// - Only the marker changes. No copy is touched, and none of them is ever replaced or cleared out by this install: the app
//   records them as copies that stay (`WrittenCopy.stays`), so today's is set aside when this install saves its own.
// - Only while the marker is the one that was there when the person looked into the folder (`seen`): the phone that stops is
//   the one they meant. The new marker is written under a temporary name, then swapped in only while the old one still has
//   the bytes that were read. A marker that another phone changed in between stays, and nothing is adopted.
// - The folder keeps its number. The phone that saved here before finds another owner number and stops.
// - The Mac's backups folder and a marker this version can't read are refused, as before.
import Foundation
import RingTime

public enum PhoneBackupAdoption {
    public struct Adopted: Hashable, Sendable {
        /// The folder's number.
        public let folder: String
        /// The size of the earlier install's copy of today; nil when there is none, or only its iCloud stand-in.
        public let todaysBytes: Int64?
    }

    /// Makes the folder this install's. A folder that is this install's already stays as it is. `seen` is the marker as it
    /// was when the person looked into the folder; `newFolder` a new random folder number, for copies that lie in a folder
    /// without a marker.
    public static func adopt(_ access: PhoneBackupFolderAccess, seen: PhoneBackupFolder.MarkerRead, owner: String, today: RingDay,
                             newFolder: String) -> Result<Adopted, PhoneBackupProblem> {
        guard let listing = try? access.list() else { return .failure(.noAccess) }
        return take(access, names: listing.map(\.name), seen: seen, owner: owner, newFolder: newFolder).map { folder in
            Adopted(folder: folder, todaysBytes: listing.first { $0.name == PhoneBackupName(day: today).fileName }?.bytes)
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
