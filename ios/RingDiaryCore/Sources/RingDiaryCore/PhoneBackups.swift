import Foundation

/// What the phone remembers about its backups in the folder its owner chose (Ring tab > Settings > Your backups):
/// when the last one was saved, when the last try failed, when the folder was chosen, and each copy this
/// install wrote. Kept as JSON in the app's settings storage. Every field may be missing, so `{}` (or
/// anything that does not decode) is the state before the first backup.
///
/// A backup is saved when the person chooses a folder or taps Back up now, and with "Back up once a day" on, by itself after
/// a sync (`PhoneBackupPolicy.byItself`). Only then are this install's own old copies cleared out (RingKit's
/// `PhoneBackupClearing`).
public struct PhoneBackupState: Codable, Equatable, Sendable {
    /// One copy this install wrote: the marker's folder number, the day in its name ("YYYY-MM-DD"), its
    /// size right after the write, and optionally the SHA-256 of the verified SQLite snapshot. The same
    /// fields as RingKit's `WrittenCopy`.
    public struct Copy: Codable, Hashable, Sendable {
        public var folder: String
        public var day: String
        public var bytes: Int64
        public var contentSHA256: String?
        /// Digest of the actual file, including any encryption. Absent on older records.
        public var fileSHA256: String?
        /// The mark of what damage the app's own files had seen by then (`SavedEntries.damage`), "" without any. Absent on
        /// records from before 0.7.1, whose copies hold none of these files.
        public var damage: String?
        /// The id of the key that locked it, in hex. Absent on records from before 0.7.6.
        public var keyID: String?
        /// True for a copy that is never replaced or cleared out (`WrittenCopy.stays`). Absent otherwise.
        public var stays: Bool?

        public init(folder: String, day: String, bytes: Int64, contentSHA256: String? = nil, fileSHA256: String? = nil,
                    damage: String? = nil, keyID: String? = nil, stays: Bool? = nil) {
            self.folder = folder
            self.day = day
            self.bytes = bytes
            self.contentSHA256 = contentSHA256
            self.fileSHA256 = fileSHA256
            self.damage = damage
            self.keyID = keyID
            self.stays = stays
        }
    }

    public var lastBackupAt: Date?
    /// The day in the last backup's name.
    public var lastBackupDay: String?
    public var lastFailureAt: Date?
    /// When the folder in use was chosen.
    public var chosenAt: Date?
    /// The copies this install wrote, in every folder it used, oldest day first. Also the ones it found in an earlier install's
    /// folder and has to leave alone (`recordingAdopted`).
    public var written: [Copy]
    /// The id of the key in use, in hex: of the first copy saved, or of the one that was brought back. Without a saved recovery
    /// code new copies are locked with it too (RingKit's `BackupKeyChoice`). A copy saved with another key while this one
    /// was gone doesn't change it: somebody can have its code.
    public var keyID: String?

    /// At most this many copies are remembered; the oldest days go first.
    public static let maxWritten = 400

    public init(lastBackupAt: Date? = nil, lastBackupDay: String? = nil, lastFailureAt: Date? = nil,
                chosenAt: Date? = nil, written: [Copy] = [], keyID: String? = nil) {
        self.lastBackupAt = lastBackupAt
        self.lastBackupDay = lastBackupDay
        self.lastFailureAt = lastFailureAt
        self.chosenAt = chosenAt
        self.written = written
        self.keyID = keyID
    }

    private enum CodingKeys: String, CodingKey {
        case lastBackupAt, lastBackupDay, lastFailureAt, chosenAt, written, keyID
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        lastBackupAt = try c.decodeIfPresent(Date.self, forKey: .lastBackupAt)
        lastBackupDay = try c.decodeIfPresent(String.self, forKey: .lastBackupDay)
        lastFailureAt = try c.decodeIfPresent(Date.self, forKey: .lastFailureAt)
        chosenAt = try c.decodeIfPresent(Date.self, forKey: .chosenAt)
        written = try c.decodeIfPresent([Copy].self, forKey: .written) ?? []
        keyID = try c.decodeIfPresent(String.self, forKey: .keyID)
    }

    /// The stored state; an empty state when nothing is stored or it does not decode.
    public static func decode(_ data: Data?) -> PhoneBackupState {
        guard let data, let state = try? JSONDecoder().decode(PhoneBackupState.self, from: data) else {
            return PhoneBackupState()
        }
        return state
    }

    /// The state as stored.
    public func encoded() -> Data {
        (try? JSONEncoder().encode(self)) ?? Data("{}".utf8)
    }

    /// A backup was saved at `at` as the copy `copy` of `day`. An earlier entry for the same folder and
    /// day (the copy it took the place of) is dropped.
    public func recordingSuccess(at: Date, day: String, copy: Copy) -> PhoneBackupState {
        var next = self
        next.lastBackupAt = at
        next.lastBackupDay = day
        next.lastFailureAt = nil
        next.keyID = keyID ?? copy.keyID
        next.written.removeAll { $0.folder == copy.folder && $0.day == copy.day }
        next.written.append(copy)
        if next.written.count > Self.maxWritten {
            // A stable sort, so entries of the same day keep their order; the oldest days go first.
            let sorted = next.written.enumerated().sorted { ($0.element.day, $0.offset) < ($1.element.day, $1.offset) }
                .map(\.element)
            next.written = Array(sorted.suffix(Self.maxWritten))
        }
        return next
    }

    /// A backup could not be saved at `at`. The rest stays as it was.
    public func recordingFailure(at: Date) -> PhoneBackupState {
        var next = self
        next.lastFailureAt = at
        return next
    }

    /// This install's last saved copy: the entry of `written` for `lastBackupDay` (the newest one, if that
    /// day has entries for more than one folder). Nil before the first backup in the folder in use, because
    /// choosing a folder clears `lastBackupDay`.
    public var lastCopy: Copy? {
        guard let day = lastBackupDay else { return nil }
        return written.last { $0.day == day }
    }

    /// A folder was chosen at `at`: the times start again for it; the list of copies written stays (each
    /// entry carries its own folder number, so it can never match another folder).
    public func recordingChosen(at: Date) -> PhoneBackupState {
        var next = self
        next.chosenAt = at
        next.lastBackupAt = nil
        next.lastBackupDay = nil
        next.lastFailureAt = nil
        return next
    }

    /// An earlier install's folder was taken over at `at`, after the person brought back a copy in it. `todays` is the copy of
    /// today that it already holds. This phone didn't make that one, so it stays: it is on record so that this phone's own copy
    /// of today can set it aside (RingKit's `PhoneBackupSave`). `keyID` is the key that opened the copy they brought back:
    /// theirs, whatever newer one another phone added.
    public func recordingAdopted(at: Date, todays: Copy?, keyID: String?) -> PhoneBackupState {
        var next = recordingChosen(at: at)
        next.keyID = keyID ?? self.keyID
        if let todays {
            next.written.removeAll { $0.folder == todays.folder && $0.day == todays.day }
            next.written.append(todays)
        }
        return next.recordingRestore()
    }

    /// Old copies were cleared out of `folder`: those of the days `removed` are gone, those of the days `staying` are left
    /// alone from now on.
    public func recordingCleared(folder: String, removed: [String], staying: [String]) -> PhoneBackupState {
        var next = self
        next.written.removeAll { $0.folder == folder && removed.contains($0.day) }
        for i in next.written.indices where next.written[i].folder == folder && staying.contains(next.written[i].day) {
            next.written[i].stays = true
        }
        return next
    }

    /// A backup was restored on this phone, whatever became of it. From here on its answers can be older than those in the
    /// copies written so far, so none of these is ever replaced or cleared out.
    public func recordingRestore() -> PhoneBackupState {
        var next = self
        for i in next.written.indices { next.written[i].stays = true }
        return next
    }

    /// Whether the last copy in the folder in use opens with the key `keyID`; true before the first one.
    public func lastCopyOpens(with keyID: String) -> Bool { lastCopy.map { $0.keyID == keyID } ?? true }

    /// Whether a copy this install wrote needs another key than `keyID`.
    public func hasCopies(notOpenedWith keyID: String) -> Bool { written.contains { $0.keyID != keyID } }
}

/// When a backup may run: "Back up now" and the first backup right after a folder is chosen (`backUpNow`), and one by
/// itself after a sync (`byItself`). All need the app in front, nothing else running on the ring's data, a folder, and some
/// ring data on the phone.
public enum PhoneBackupPolicy {
    /// What a tap on Back up now, or the first backup right after a folder is chosen, does with the
    /// values as they are at that moment.
    public enum BackUpNow: Equatable, Sendable {
        /// Save a backup now.
        case backUp
        /// No backup now, and the person is told why with this problem line: never a silent refusal.
        case explain(PhoneBackupWording.Problem)
        /// No backup and no line: the app is not in front (nobody is looking), or there is no folder (the
        /// section shows its off state).
        case notNow
    }

    /// The decision, in this order: no folder or the app not in front, nothing; a ring sync (or another
    /// job on the ring's data) running, the `busy` line; no ring data on this phone yet, the `noData`
    /// line; otherwise a backup.
    public static func backUpNow(foreground: Bool, busy: Bool, hasFolder: Bool, hasData: Bool) -> BackUpNow {
        guard hasFolder, foreground else { return .notNow }
        if busy { return .explain(.busy) }
        if !hasData { return .explain(.noData) }
        return .backUp
    }

    /// After a failed try a backup by itself waits this long.
    public static let pauseAfterFailure: TimeInterval = 3600

    /// Whether a backup may run by itself now, at the end of a sync: with the switch on, and only when none was made today
    /// (by itself or by a tap, also one that found nothing new). One that the saved recovery code doesn't open isn't enough.
    /// It says nothing when it doesn't run. `synced`: that sync didn't fail. One that failed would use up the day's backup
    /// without most of the day's readings, so it counts only when there was none yesterday either: somebody whose syncs all
    /// break off gets one every other day. `codeKeyID`: of the saved code, in hex. `codeKeyMissing`: that key is gone, so nothing
    /// could be saved.
    public static func byItself(on: Bool, synced: Bool, foreground: Bool, busy: Bool, hasFolder: Bool, hasData: Bool,
                                codeKeyID: String?, codeKeyMissing: Bool, state: PhoneBackupState, now: Date,
                                calendar: Calendar = .current) -> Bool {
        guard on, foreground, !busy, hasFolder, hasData, !codeKeyMissing else { return false }
        if !synced, let last = state.lastBackupAt, let yesterday = calendar.date(byAdding: .day, value: -1, to: calendar.startOfDay(for: now)),
           last >= yesterday { return false }
        if codeKeyID.map(state.lastCopyOpens) ?? true {
            let today = String(WallClock.isoMinute(now, timeZone: calendar.timeZone).prefix(10))
            if state.lastBackupDay == today { return false }
            if let last = state.lastBackupAt, calendar.isDate(last, inSameDayAs: now) { return false }
        }
        // A failure "later" than now is from before the clock was set back.
        if let failed = state.lastFailureAt, failed <= now, now.timeIntervalSince(failed) < pauseAfterFailure { return false }
        return true
    }

    /// Today says so when the last backup is older than this many days.
    public static let overdueDays = 14

    /// How many whole days ago the last backup was, or the folder in use was chosen when nothing has been saved in it, once
    /// that is more than `overdueDays`. Nil before, and without a folder.
    public static func overdue(hasFolder: Bool, state: PhoneBackupState, now: Date) -> Int? {
        guard hasFolder, let since = state.lastBackupAt ?? state.chosenAt else { return nil }
        let days = Int(now.timeIntervalSince(since) / 86_400)
        return days > overdueDays ? days : nil
    }

    /// Whether this install's last copy has left the phone.
    public enum Upload: Equatable, Sendable, CaseIterable {
        /// It is uploaded, or the folder isn't in iCloud, or it can't be said.
        case nothingToSay
        /// iCloud has it on its list.
        case waiting
        /// iCloud reports an error that has not been overcome.
        case failed
    }

    /// From what iCloud says about the file of `lastCopy`'s name in the folder in use: its size now (nil when it is not
    /// there), whether an upload error is set, and whether it is uploaded (nil when unknown, as in a folder that is not in
    /// iCloud). Only while the file is still that copy (same size). The line never stops a backup.
    public static func upload(lastCopy: PhoneBackupState.Copy?, fileBytes: Int64?, uploadError: Bool,
                              isUploaded: Bool?) -> Upload {
        guard let lastCopy, let fileBytes, fileBytes == lastCopy.bytes, isUploaded != true else { return .nothingToSay }
        return uploadError ? .failed : isUploaded == false ? .waiting : .nothingToSay
    }

    /// Whether old copies may go for the sake of `lastCopy`, the one from before a new one, which has everything that is in them
    /// (RingKit's `PhoneBackupClearing`). From the answers about its file: it is there and, unless the folder is only on this
    /// phone (`isInCloud` false), it is uploaded. A full iCloud takes no new copies but still takes deletions, so day by day it
    /// would lose the ones it has. An answer that is missing is a no.
    public static func clearsOut(lastCopy: PhoneBackupState.Copy?, fileBytes: Int64?, isInCloud: Bool?, uploadError: Bool,
                                 isUploaded: Bool?) -> Bool {
        guard let lastCopy, fileBytes == lastCopy.bytes else { return false }
        return isInCloud == false || (isUploaded == true && !uploadError)
    }
}

/// Every text of Ring tab > Settings > Your backups. Wellness wording only.
public enum PhoneBackupWording {
    public static let sectionHeader = "Your backups"

    // MARK: off

    public static let chooseFolder = "Choose a folder for backups"
    public static let footerOff =
        "Raavu can keep a copy of this phone's ring history, with your tags, morning check-ins, experiments and corrected sleep times, in a folder you choose. Dreams and settings aren't in it. A copy that is only on this iPhone is lost with it, so choose a folder that is also kept somewhere else. Each copy is locked first. Nothing is copied until you choose a folder."

    // MARK: the alert before the folder picker

    public static let alertTitle = "Keep backups in a folder?"
    public static let alertChoose = "Choose a folder"
    public static let alertCancel = "Cancel"

    /// The copy's size in MB (1,000,000 bytes), rounded up, at least 1.
    public static func megabytes(_ bytes: Int64) -> Int64 {
        guard bytes > 0 else { return 1 }
        return max(1, (bytes + 999_999) / 1_000_000)
    }

    /// The alert's message, with the size of the phone's database now. `daily`: whether one a day will be on.
    public static func alertMessage(databaseBytes: Int64, daily: Bool) -> String {
        let when = daily
            ? "once when you choose it, then once a day after a sync, and each time you tap Back up now. With the daily one on, it also deletes its own old copies: the newest 7 stay, and one a week for the 8 weeks before them. You can turn that off."
            : "once when you choose it, and each time you tap Back up now. \"Back up once a day\" stays off until you turn it on, so Raavu deletes no copy there."
        return "Raavu will save a locked copy of your ring history, tags, morning check-ins, experiments and corrected sleep times in the folder you choose: \(when) Each copy is about \(megabytes(databaseBytes)) MB. With iCloud Keychain on, the key also reaches your next iPhone. Raavu then shows you a recovery code, which opens the copies without it. If the folder belongs to a cloud service, that service uploads the copies, and may use mobile data. Make a new folder that only you use: anyone you share it with can see the files."
    }

    // MARK: on

    public static let folderLabel = "Folder"
    public static let lastBackupLabel = "Last backup"
    public static let notYet = "Not yet"
    public static let saving = "Saving a backup…"
    public static let backUpNow = "Back up now"
    public static let chooseAnother = "Choose another folder"
    public static let stop = "Stop backups"
    public static let stopTitle = "Stop backups?"
    public static let stopMessage = "Copies already in the folder stay there. You can delete them in the Files app."
    public static let stopConfirm = "Stop backups"
    public static let stopCancel = "Cancel"
    private static let whatIsIn =
        "Each copy holds this phone's ring history, with your tags, morning check-ins, experiments and corrected sleep times. Dreams and settings aren't in it."
    private static let locked = "The copies are locked: Raavu opens them with the key in your keychain or with your recovery code."
    /// With "Back up once a day" off. The finer rules are in docs/IPHONE.md.
    public static let footerOn =
        "\(whatIsIn) A second copy on the same day replaces the first only if everything in the first is in the second too. Raavu deletes nothing else in this folder. \(locked)"
    /// With "Back up once a day" on (promise D10).
    public static let footerOnDaily =
        "\(whatIsIn) Raavu deletes a copy only if this phone made it and everything in it is also in a newer one that stays, apart from answers you have changed since. \(locked)"

    public static let daily = "Back up once a day"
    public static let dailyNote =
        "After a sync, while Raavu is open. Raavu then clears out its old copies: the newest 7 stay, and one a week for the 8 weeks before them."

    /// The quiet line on Today (`PhoneBackupPolicy.overdue`). `saved`: there is a backup in the folder in use.
    public static func overdue(days: Int, saved: Bool) -> String {
        saved ? "Your last backup was \(days) days ago. You can make a new one in Ring tab > Settings > Your backups."
            : "Nothing has been saved yet in the backups folder you chose \(days) days ago. Open Ring tab > Settings > Your backups."
    }

    /// "Not yet"; "Today 07:45"; "Yesterday 07:45"; otherwise "17 Nov 07:45" (the day in the order of
    /// `locale`, the time as `ClockText` shows it). Days are those of `calendar`.
    public static func lastBackup(_ at: Date?, now: Date, calendar: Calendar = .current,
                                  locale: Locale = .current) -> String {
        guard let at else { return notYet }
        let zone = calendar.timeZone
        let iso = WallClock.isoMinute(at, timeZone: zone)
        let clock = WallClock.shown(iso) ?? ""
        let day = String(iso.prefix(10))
        if day == String(WallClock.isoMinute(now, timeZone: zone).prefix(10)) { return "Today \(clock)" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
           day == String(WallClock.isoMinute(yesterday, timeZone: zone).prefix(10)) {
            return "Yesterday \(clock)"
        }
        return "\(DashboardWording.shortDate(day, locale: locale)) \(clock)"
    }

    // MARK: problems

    /// The problem lines, one at a time, under "Last backup".
    public enum Problem: Equatable, Sendable, CaseIterable {
        /// The folder in use cannot be reached.
        case noAccess
        /// The folder the person has just picked cannot be reached.
        case noAccessPicked
        /// The copy could not be written.
        case notSaved
        /// The folder's marker is still in iCloud.
        case notReadable
        /// The Mac's backups folder was chosen.
        case macFolder
        /// A folder with another phone's or an earlier install's backups was chosen.
        case otherOwnerFirst
        /// The folder in use now holds another install's backups.
        case otherOwnerLater
        /// Today's file in the folder is not this phone's copy.
        case todayTaken
        /// A ring sync was running.
        case busy
        /// The phone has no ring data yet, so there is nothing to back up.
        case noData
        /// The key that locks the copies could not be read or made (#128); nothing was saved.
        case noKey
        /// The tags, check-ins or experiments are there and could not be read (`SavedEntries.Unreadable`); nothing was saved.
        case noEntries

        /// The form of this line for a folder the person has just picked rather than the folder in use: it
        /// names no button that may not be on screen and never blames the folder in use.
        public var forFolderJustPicked: Problem {
            switch self {
            case .noAccess: return .noAccessPicked
            case .otherOwnerLater: return .otherOwnerFirst
            default: return self
            }
        }
    }

    public static func problem(_ problem: Problem) -> String {
        switch problem {
        case .noAccess:
            return "Raavu can't reach your backups folder. Tap Choose another folder and pick it again."
        case .noAccessPicked:
            return "Raavu can't reach that folder. Choose the folder again, or make a new one."
        case .notSaved:
            return "The last backup couldn't be saved. Check that the folder is still there and has space, then tap Back up now again."
        case .notReadable:
            return "Raavu couldn't read this folder yet. It may still be downloading from iCloud. Try again in a minute, with the phone online."
        case .macFolder:
            return "This is your Mac's backups folder. Make a new folder for this phone's backups and choose that one."
        case .otherOwnerFirst:
            return "This folder already holds Raavu backups from another phone or an earlier install, so nothing was saved there. If they're yours, tap Restore from this folder. If not, make a new folder for this phone's backups and choose that one."
        case .otherOwnerLater:
            return "Another phone or a new install is now saving backups in this folder, so this phone stopped. Choose another folder for this phone."
        case .todayTaken:
            return "Today's copy in this folder came from another phone or an earlier install, so it was left as it is. Tap Back up now again tomorrow."
        case .busy:
            return "A ring sync is running. Try again when it's done."
        case .noData:
            return "There's nothing to back up yet. Back up now works after this phone's first ring sync."
        case .noKey:
            return "Raavu couldn't read the key that locks your backups, so nothing was saved. Unlock this iPhone and tap Back up now again."
        case .noEntries:
            return "Raavu couldn't read your tags, check-ins or experiments, so nothing was saved. Restart this iPhone and tap Back up now again."
        }
    }

    /// The line under "Last backup" while the last copy is only on this phone (`PhoneBackupPolicy.upload`). It never stops
    /// a backup.
    public static func upload(_ state: PhoneBackupPolicy.Upload) -> String? {
        switch state {
        case .nothingToSay: return nil
        case .waiting: return "The last copy is still uploading. Until then it is only on this iPhone."
        case .failed: return "The last copy couldn't be uploaded, so it is only on this iPhone. Check that iCloud Drive is on and has space."
        }
    }

    /// The line after a backup that kept today's earlier copy, under `name`, instead of replacing it.
    public static func kept(_ name: String) -> String {
        "An earlier backup was kept as \(name), and the new copy was saved."
    }

    // MARK: About

    /// The About sentence in Ring tab > Settings about the internet: a backups folder may belong to a cloud service.
    public static let aboutInternet =
        "It never sends anything over the internet itself. If your backups folder belongs to a cloud service, such as iCloud Drive, that service uploads the copies, locked."
}
