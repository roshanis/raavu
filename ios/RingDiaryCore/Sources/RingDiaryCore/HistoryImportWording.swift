// RingDiaryCore: the title shown after a backup is restored.
import Foundation

public enum HistoryImportWording {
    /// The title after Ring tab > Settings > Your backups > Restore from a backup. `added` is the count already formatted
    /// for display. `entries` is what became of the backup's tags, check-ins and experiments.
    public static func title(added: String, alreadyImported: Bool, entries: [SavedEntries.Restored] = []) -> String {
        guard alreadyImported else { return "Added \(added) readings from the backup." }
        let old = entries.allSatisfy { if case .added(let n) = $0.outcome { return n.new == 0 && n.unread == 0 } else { return false } }
        return old ? "That backup is already here. Nothing new to add." : "The readings in that backup are already here."
    }
}
