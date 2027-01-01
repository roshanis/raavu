// RingStore: clearing out this install's own old backups, once it saves them by itself (issue 298, step 4).
// Nothing else in Raavu removes a file from the folder the person chose.
//
// Rules:
// - Only right after a backup was saved, or was skipped because the newest copy is the same: the snapshot is at hand and
//   a proven copy with everything in it is in the folder.
// - Only a copy that has no place any more (`PhoneBackupRetention.pastTheirPlace`): not one of the newest, not its week's.
// - Only a copy this install wrote itself, proven by its bytes: the SHA-256 on record is checked again inside the same
//   exclusive access as the removal. An earlier install's copies, a set-aside file, the marker, a temporary name and
//   anything else in the folder stay.
// - Only while the newest copy, for whose sake it goes, still has the bytes that were saved, read in that same access, and
//   the folder's marker still has this install's number. Otherwise the clearing out ends there.
// - Only when nothing in it is missing from the new snapshot, row by row (`PhoneBackupComparison`). A copy that has
//   something more, that can't be opened or whose app files had seen other damage (`damage`) stays for good, and isn't
//   looked into again (`WrittenCopy.stays`). So do all copies from before a restore: the phone's answers can be the older
//   ones then.
// - A copy that is only in the cloud now isn't downloaded for this. It stays until it is on the phone again.
// - At most `mostPerBackup` copies are looked into after one backup.
import Foundation
import RingTime

public enum PhoneBackupClearing {
    public static let mostPerBackup = 3

    /// What became of the copies looked into.
    public struct Cleared: Hashable, Sendable {
        /// Gone from the folder.
        public var removed: [WrittenCopy] = []
        /// To be left alone from now on.
        public var staying: [WrittenCopy] = []

        public init(removed: [WrittenCopy] = [], staying: [WrittenCopy] = []) {
            self.removed = removed
            self.staying = staying
        }
    }

    /// Clears out after `saved`. `written` is the list from before that backup; `damage` the mark it was made with.
    public static func run(in access: PhoneBackupFolderAccess, after saved: PhoneBackupSaved, owner: String, written: [WrittenCopy],
                           today: RingDay, damage: String, comparison: PhoneBackupComparison,
                           keep: PhoneBackupKeep = .standard) -> Cleared {
        var cleared = Cleared()
        let newest = saved.written
        guard let newestDay = RingDay(iso: newest.day), let newestDigest = newest.fileSHA256, !newestDigest.isEmpty,
              let listing = try? access.list() else { return cleared }
        let names = listing.map(\.name)
        func isStillOurs() -> Bool {
            PhoneBackupFolder.verdict(names: names, marker: access.readMarker(listed: names), owner: owner)
                == .ready(writeMarker: false, folder: newest.folder)
        }
        let all = written.filter { $0.folder != newest.folder || $0.day != newest.day } + [newest]
        let past = PhoneBackupRetention.pastTheirPlace(listing: listing, written: all, folder: newest.folder, today: today, keep: keep)
        var looked = 0
        for copy in past where copy.stays != true && copy != newest {
            guard looked < mostPerBackup else { break }
            guard let day = RingDay(iso: copy.day), let digest = copy.fileSHA256, !digest.isEmpty, copy.damage == damage else {
                cleared.staying.append(copy)
                continue
            }
            let name = PhoneBackupName(day: day).fileName
            guard access.isOnThisPhone(name) else { continue }
            looked += 1
            switch comparison.look(into: name, digest: digest, in: access) {
            case .notReadNow: continue
            case .hasMore: cleared.staying.append(copy)
            case .held:
                guard isStillOurs() else { return cleared }
                do {
                    try access.remove(name, expecting: digest, while: PhoneBackupName(day: newestDay).fileName, has: newestDigest)
                    cleared.removed.append(copy)
                } catch is PhoneBackupFileChanged {
                    cleared.staying.append(copy)
                } catch is PhoneBackupKeeperChanged {
                    return cleared
                } catch {}   // The next backup tries again.
            }
        }
        return cleared
    }
}
