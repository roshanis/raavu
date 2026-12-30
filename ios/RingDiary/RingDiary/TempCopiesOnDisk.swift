import Foundation
import RingDiaryCore

/// Removes the app's own temporary copies of the ring database that a backup or a restore left behind
/// when the app was stopped midway (`TempCopies.leftovers` picks the names). Only folders directly in the
/// app's temporary folder, named with one of the prefixes and a random id, are removed; nothing else.
enum TempCopiesOnDisk {
    /// Every kind: once per launch, before any backup or restore can start (promise D5).
    /// "mac-import-": the import of a Mac's backups, until 0.7.6, may have been stopped midway just before the update.
    static let allPrefixes = [PhoneBackupFiles.snapshotFolderPrefix, "mac-import-"]
        + TempCopies.restorePrefixes

    /// Once per launch: every leftover copy, the report for your doctor's share files (each share removes
    /// its own; this catches those of an app stopped while sharing), and a list of experiments that never took the old
    /// one's place because the app was stopped while saving it.
    static func removeAtLaunch() {
        removeLeftovers(prefixes: allPrefixes)
        DoctorReportFiles.removeAll()
        if let list = try? ExperimentStore.url() { ExperimentFile.removeStaged(beside: list) }
    }

    /// A name in the temporary folder that holds the person's data: a leftover copy, or the doctor report's
    /// share folder. Delete all my data checks that none is left.
    static func isOurs(_ name: String) -> Bool {
        name == DoctorReportFiles.folder.lastPathComponent
            || !TempCopies.leftovers(in: [name], prefixes: allPrefixes).isEmpty
    }

    static func removeLeftovers(prefixes: [String]) {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory
        guard let names = try? fm.contentsOfDirectory(atPath: tmp.path) else { return }
        for name in TempCopies.leftovers(in: names, prefixes: prefixes) {
            try? fm.removeItem(at: tmp.appendingPathComponent(name, isDirectory: true))
        }
    }
}
