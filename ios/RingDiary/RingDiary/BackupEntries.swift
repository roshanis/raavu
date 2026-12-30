import Foundation
import RingDiaryCore
import RingKit

/// The app's own files that go with a backup (Ring tab > Settings > Your backups): the tags, check-ins and experiments of
/// RingDiaryCore's `SavedEntries`, and RingKit's corrected sleep times. Dreams and settings don't.
enum BackupEntries {
    static func files(in folder: URL) throws -> [String: Data] {
        try SavedEntries.files(in: folder, others: [SleepTimes.fileName])
    }

    static func damage(in folder: URL) -> String {
        let times = SleepTimes.damagedBytes(at: folder.appendingPathComponent(SleepTimes.fileName))
        return SavedEntries.damage(in: folder, others: [SleepTimes.fileName: times])
    }

    static func holdsAll(of earlier: [String: Data], in new: [String: Data], changedSince: Bool = false) -> Bool {
        SavedEntries.holdsAll(of: earlier, in: new, changedSince: changedSince, others: [
            SleepTimes.fileName: { SleepTimes.holdsAll(of: $0, in: $1, changedSince: changedSince) },
        ])
    }
}
