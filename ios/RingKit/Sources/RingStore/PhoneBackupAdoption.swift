// RingStore: going on with the backups folder of an earlier install or a lost phone (issue 298). A new install has a new
// owner number, so the folder check refuses it the old folder: right for somebody else's, wrong for one's own. When the
// person has opened a copy in it and says that it is theirs, the marker gets this install's number.
//
// Rules:
// - Only the marker changes. No copy is touched, and none of them becomes this install's own by it: today's is replaced
//   only when the app also has the digest it had when the person opened it, and only by a copy that holds all of it
//   (`PhoneBackupSave`).
// - The new marker is written under a temporary name, then swapped in only while the old one still has the bytes that were
//   read. A marker that another phone changed in between stays, and nothing is adopted.
// - The folder keeps its number. The phone that saved here before finds another owner number and stops.
// - The Mac's backups folder and a marker this version can't read are refused, as before.
import Foundation

public enum PhoneBackupAdoption {
    /// Makes the folder this install's; its folder number. A folder that is this install's already stays as it is.
    /// `newFolder` is a new random folder number, for copies that lie in a folder without a marker.
    public static func adopt(_ access: PhoneBackupFolderAccess, owner: String,
                             newFolder: String) -> Result<String, PhoneBackupProblem> {
        guard !owner.isEmpty, !newFolder.isEmpty else { return .failure(.notSaved) }
        guard let names = try? access.list().map(\.name) else { return .failure(.noAccess) }
        let was = access.readMarker(listed: names)
        var replaced: Data?
        let folder: String
        switch PhoneBackupFolder.verdict(names: names, marker: was, owner: owner) {
        case .macFolder: return .failure(.macFolder)
        case .notReadable: return .failure(.notReadable)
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
