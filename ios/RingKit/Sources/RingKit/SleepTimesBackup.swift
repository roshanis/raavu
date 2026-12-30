// SleepTimes in Your backups (issue 298): `sleep-times.json` goes with the copy like the tags and check-ins. RingDiaryCore's
// `SavedEntries` puts the files together and asks here about this one.
import Foundation
import RingTime

extension SleepTimes {
    /// How many corrected nights of a backup were new here, the same here, and kept as they are here.
    public struct Added: Equatable, Sendable {
        public var new = 0
        public var same = 0
        public var kept = 0

        public init(new: Int = 0, same: Int = 0, kept: Int = 0) {
            self.new = new
            self.same = same
            self.kept = kept
        }
    }

    /// The corrected nights in a backup's file; nil when this version can't read it.
    public static func inBackup(_ data: Data) -> SleepTimes? { try? parse(data) }

    /// Adds the nights of a backup that have no correction here. One that has stays as it is here.
    public mutating func add(_ backup: SleepTimes) -> Added {
        var counts = Added()
        for (day, correction) in backup.nights {
            switch self[day] {
            case nil:
                self[day] = correction
                counts.new += 1
            case correction?: counts.same += 1
            case _?: counts.kept += 1
            }
        }
        return counts
    }

    /// Whether the file `new` of a backup has every corrected night that the file `earlier` has, with the same times, or, with
    /// `changedSince`, with any (as in `SavedEntries.holdsAll`). False when one of them can't be read.
    public static func holdsAll(of earlier: Data, in new: Data, changedSince: Bool = false) -> Bool {
        guard let was = inBackup(earlier), let now = inBackup(new) else { return false }
        return was.nights.allSatisfy { day, times in now[day].map { changedSince || $0 == times } ?? false }
    }

    /// The bytes of a file at `url` that this version can't read, which the next correction keeps beside the new file; nil
    /// when there is nothing wrong with it.
    public static func damagedBytes(at url: URL) -> Data? {
        do {
            _ = try read(url)
            return nil
        } catch FileError.damaged(let bytes) {
            return bytes
        } catch {
            return Data()
        }
    }
}
