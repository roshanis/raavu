// RingStore: clearing out this install's own old backups, once it saves them by itself (issue 298, step 4).
// Nothing else in Raavu removes a file from the folder the person chose.
//
// Rules:
// - Only right after a backup was saved, or was skipped because nothing had changed.
// - Only for the sake of a newer copy that stays in the folder, the keeper. It is the copy from before that backup, and the
//   app names one only when it has left the phone, if the folder is in iCloud: the copy just saved never has. So nothing
//   goes that is then only on this phone.
// - Only a copy that has no place any more (`PhoneBackupRetention.pastTheirPlace`): not one of the newest, not its week's.
// - Only a copy this install wrote itself, proven by its bytes: the SHA-256 on record is checked again inside the same
//   exclusive access as the removal. An earlier install's copies, a set-aside file, the marker, a temporary name and
//   anything else in the folder stay.
// - Only while the keeper still has the bytes that were saved, read in that same access, and the folder's marker still has
//   this install's number. Otherwise the clearing out ends there.
// - Only when the keeper opens with the same key, and nothing in the old copy is missing from it, row by row
//   (`PhoneBackupComparison`). A copy with another key may be the one that a recovery code somebody kept opens. That one, a
//   copy that has something more, that can't be opened or whose app files had seen other damage (`WrittenCopy.damage`)
//   stays for good, and isn't looked into again (`WrittenCopy.stays`). So do all copies from before a restore: the phone's
//   answers can be the older ones then.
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

    /// Clears out for the sake of `keeper`. `written` is the list with the backup just saved, `work` a folder of the app's own
    /// for private copies, `keys` every key this phone holds, and `filesHeld` as in `PhoneBackupComparison`.
    public static func run(in access: PhoneBackupFolderAccess, keeper: WrittenCopy, owner: String, written: [WrittenCopy],
                           today: RingDay, work: URL, keys: [Data], sealer: BackupSealer,
                           filesHeld: @escaping (_ earlier: [String: Data], _ new: [String: Data]) -> Bool,
                           keep: PhoneBackupKeep = .standard) -> Cleared {
        var cleared = Cleared()
        guard let keeperDay = RingDay(iso: keeper.day), let keeperDigest = keeper.fileSHA256, !keeperDigest.isEmpty,
              let listing = try? access.list() else { return cleared }
        let names = listing.map(\.name)
        func isStillOurs() -> Bool {
            PhoneBackupFolder.verdict(names: names, marker: access.readMarker(listed: names), owner: owner)
                == .ready(writeMarker: false, folder: keeper.folder)
        }
        let past = PhoneBackupRetention.pastTheirPlace(listing: listing, written: written, folder: keeper.folder, today: today, keep: keep)
            .filter { $0.stays != true && $0.day < keeper.day }
        let keeperName = PhoneBackupName(day: keeperDay).fileName
        let own = work.appendingPathComponent("keeper-" + UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: own) }
        guard !past.isEmpty, access.isOnThisPhone(keeperName),
              let comparison = PhoneBackupComparison(keeper: keeperName, digest: keeperDigest, in: access, own: own, keys: keys,
                                                     sealer: sealer, filesHeld: filesHeld) else { return cleared }
        var looked = 0
        for copy in past {
            guard looked < mostPerBackup else { break }
            guard let day = RingDay(iso: copy.day), let digest = copy.fileSHA256, !digest.isEmpty, copy.damage == keeper.damage else {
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
                    try access.remove(name, expecting: digest, while: keeperName, has: keeperDigest)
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
