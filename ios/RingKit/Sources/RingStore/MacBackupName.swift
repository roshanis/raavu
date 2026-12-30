// RingStore: the names of the Mac's dated backups. Source of truth: backup_db.sh, which writes
// "ring-YYYY-MM-DD.db.gz" (and earlier versions wrote "ring-YYYY-MM-DD.db"), one file per day, moved into place
// from a temporary ".ring-YYYY-MM-DD.db.gz.<process id>.tmp".
//
// The app no longer imports them by itself (until 0.7.6 it did). It knows their names so that this phone's own
// backups never go into a folder that holds them (`PhoneBackupFolder`). One can still be picked in Restore from a backup.
import RingTime

enum MacBackupName {
    /// Whether `listedName` is exactly "ring-YYYY-MM-DD.db.gz" or "ring-YYYY-MM-DD.db" with a real date, or iCloud
    /// Drive's stand-in for one that isn't downloaded yet (".ring-YYYY-MM-DD.db(.gz).icloud"). Temporary copies, other
    /// names and paths are not.
    static func matches(_ listedName: String) -> Bool {
        var core = Substring(listedName)
        if core.hasPrefix("."), core.hasSuffix(".icloud") { core = core.dropFirst().dropLast(".icloud".count) }
        guard core.hasPrefix("ring-") else { return false }
        if core.utf8.count == 21, core.hasSuffix(".db.gz") { return RingDay(iso: String(core.dropFirst(5).dropLast(6))) != nil }
        if core.utf8.count == 18, core.hasSuffix(".db") { return RingDay(iso: String(core.dropFirst(5).dropLast(3))) != nil }
        return false
    }
}
