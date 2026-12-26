// RingDiaryCore: the title shown after history is added from a backup file.
// A phone backup and the Mac's backup go through the same import, so the title names the source.
import Foundation

public enum HistoryImportWording {
    public enum Source: Sendable, Equatable {
        /// Ring tab > Settings > Your Mac > Import (the Mac's newest daily backup).
        case macBackup
        /// Ring tab > Settings > Your backups > Restore from a backup (a ring-phone- file).
        case phoneBackup
    }

    /// The title after an import. `added` is the count already formatted for display. `entries` is what became of the
    /// backup's tags, check-ins and experiments.
    public static func title(added: String, alreadyImported: Bool, from source: Source,
                             entries: [SavedEntries.Restored] = []) -> String {
        let old = entries.allSatisfy { if case .added(let n) = $0.outcome { return n.new == 0 && n.unread == 0 } else { return false } }
        switch (source, alreadyImported) {
        case (.macBackup, true):
            return "Your Mac's newest backup is already here. Nothing new to add."
        case (.macBackup, false):
            return "Added \(added) readings from your Mac's backup."
        case (.phoneBackup, true):
            return old ? "That backup is already here. Nothing new to add." : "The readings in that backup are already here."
        case (.phoneBackup, false):
            return "Added \(added) readings from the backup."
        }
    }
}
