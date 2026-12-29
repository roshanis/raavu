import Foundation

/// Every text for sending the ring's sleep and steps to Apple Health and for showing an Apple Watch's workouts: the
/// card on the Settings page, the note about steps, the Remove confirmation, the two usage texts and the About sentence. Wellness
/// wording only. Times are as `ClockText` shows them; a day is written with
/// `DashboardWording.longDay`.
public enum HealthWording {
    // MARK: the card

    public static let sectionHeader = "Apple Health"
    public static let toggle = "Send to Apple Health"
    public static let footerOff =
        "Sends your ring's sleep and steps to the Health app on this iPhone. Nothing is sent until you turn on Send to Apple Health."
    /// `after`: the last day that is left alone (since Delete all my data or a new install), while that is one of the last 30.
    public static func footerOn(after day: String? = nil, locale: Locale = .current) -> String {
        let days = day.map { "for the days after \(DashboardWording.longDay($0, locale: locale))" } ?? "for the last 30 days and from now on"
        return "Sends each night's sleep stages and the ring's steps for every 15 minutes to Health on this iPhone, \(days). It sends while Raavu is open, so Health shows new data after you open the app. Health may keep a copy in your iCloud, as your Health settings say."
    }
    /// Instead of the switch, where Apple Health is not available.
    public static let notAvailable = "Apple Health isn't available on this device."

    // MARK: the note about steps

    /// The note's title, before Apple's own screen on the first switch-on (`HealthSwitch`).
    public static let stepsNoteTitle = "Steps in Health"
    public static let stepsNoteBody =
        "Health also counts steps from your Apple Watch and iPhone. When more than one counted at the same time, Health uses the one higher in its list, and Raavu starts at the top. To keep your Watch's or iPhone's count first, open Health, tap Browse, then Activity, then Steps, then Data Sources & Access, tap Edit and drag Apple Watch or iPhone above Raavu. The ring's steps then count mostly for times the others counted none. If you want only sleep in Health, leave Steps off on the next screen."
    public static let stepsNoteContinue = "Continue"
    public static let stepsNoteCancel = "Cancel"
    /// The card's way back to the same note.
    public static let aboutStepsLabel = "About steps in Health"

    // MARK: status lines

    /// "Sent to Health at 07:45" when `lastRun` is on the same day as `now` in `calendar`, otherwise
    /// "Sent to Health on Sat 14 Nov at 07:45" (the day in the order of `locale`). Nil `lastRun`: the
    /// line for nothing sent yet.
    public static func sentLine(lastRun: Date?, now: Date, calendar: Calendar,
                                locale: Locale = .current) -> String {
        guard let lastRun else { return notSentYet }
        let parts = calendar.dateComponents([.hour, .minute], from: lastRun)
        let clock = AutoSyncPolicy.clock((parts.hour ?? 0) * 60 + (parts.minute ?? 0))
        if calendar.isDate(lastRun, inSameDayAs: now) {
            return "Sent to Health at \(clock)"
        }
        let day = String(WallClock.isoMinute(lastRun, timeZone: calendar.timeZone).prefix(10))
        return "Sent to Health on \(DashboardWording.longDay(day, locale: locale)) at \(clock)"
    }

    public static let notSentYet = "Not sent yet. It sends the next time you open Raavu."
    /// While every day so far is left alone (`leftAloneLine` says up to when).
    public static let nothingToSendYet = "Nothing to send yet."
    public static let sendingNow = "Sending to Health…"

    /// Which of the two kinds Health allows Raavu to write; nil when neither.
    public static func sendingLine(sleep: Bool, steps: Bool) -> String? {
        switch (sleep, steps) {
        case (true, true): return "Sending sleep and steps."
        case (true, false): return "Sending sleep only."
        case (false, true): return "Sending steps only."
        case (false, false): return nil
        }
    }

    /// Since Delete all my data or a new install, up to and including `day`.
    public static func leftAloneLine(through day: String, locale: Locale = .current) -> String {
        "Raavu leaves everything in Health up to \(DashboardWording.longDay(day, locale: locale)) as it is, because it can be from before you installed the app or deleted your data. Only later days are sent."
    }

    /// The line when `n` step counts or nights were left out around a clock change; nil when none.
    public static func clockSkipLine(_ n: Int) -> String? {
        n > 0 ? "Some times around a clock change were left out." : nil
    }

    public static let notAllowed =
        "Health didn't allow Raavu to write sleep or steps. You can change that in the Health app: tap your picture, then Apps, then Raavu."
    public static let failed = "Couldn't send to Health this time. It tries again the next time you open Raavu."

    // MARK: removing

    public static let removeButton = "Remove what Raavu sent to Health"
    public static let removeConfirmTitle = "Remove from Health?"
    public static let removeConfirmMessage =
        "This removes the sleep and steps Raavu sent to the Health app on this iPhone, and stops sending. Your ring's data in Raavu stays."
    /// The destructive button of the confirmation.
    public static let removeConfirmButton = "Remove"
    public static let removeCancelButton = "Cancel"

    /// "Removed 12 entries from Health. Sending is off."; "1 entry" for one.
    public static func removed(_ n: Int) -> String {
        "Removed \(n) \(n == 1 ? "entry" : "entries") from Health. Sending is off."
    }

    /// After a removal in which a delete or a ledger change failed (added in part 3b). Sending is off all
    /// the same; the button stays while Health allows writing, so it can be tapped again.
    public static let removeFailed =
        "Couldn't remove everything from Health this time. Try again, or delete it in the Health app."

    /// After a removal that could only delete the entries Raavu has a record of.
    public static let olderMayRemain =
        "Raavu could only remove the entries it has a record of. Older ones, from before an earlier deletion or reinstall, may still be in Health."

    /// After a removal in which Health found nothing of a kind; nil when it found some of each kind it could look for.
    public static func foundNone(_ removal: HealthRemoval) -> String? {
        let what: String
        switch (removal.foundNoSleep, removal.foundNoSteps) {
        case (true, true): what = "sleep or steps"
        case (true, false): what = "sleep"
        case (false, true): what = "steps"
        case (false, false): return nil
        }
        return "Health found no \(what) from Raavu to remove. If you still see some there, delete it in the Health app."
    }

    /// While Health refuses Raavu at least one kind (added in part 3b): Remove cannot delete that kind,
    /// so the card says how to remove it (design 3.9).
    public static let removeLimit =
        "Raavu can only remove what Health still lets it write. To remove the rest, allow it again in the Health app (tap your picture, then Apps, then Raavu) and tap Remove, or delete it in Health."

    // MARK: workouts from an Apple Watch (`WatchWorkout`)

    public static let workoutsToggle = "Show Apple Watch workouts"
    public static let workoutsNote =
        "Shows the workouts recorded on your Apple Watch on the Activity card of the day they began. Each time you open that card, Raavu reads that day's workouts from Health, leaves out those from other devices and keeps no copy. They change no score."
    /// While the switch is on: Health doesn't tell Raavu whether it may read.
    public static let workoutsMissing =
        "If a workout is missing, check in the Health app that Raavu may read workouts and heart rate: tap your picture, then Apps, then Raavu."

    // MARK: elsewhere

    /// NSHealthUpdateUsageDescription.
    public static let updateUsage =
        "Raavu writes your ring's sleep and steps to the Health app on this iPhone, only after you turn this on in Raavu's settings."
    /// NSHealthShareUsageDescription.
    public static let shareUsage =
        "After you turn this on in Raavu's settings, Raavu reads a day's workouts and their heart rate from Health when you open that day's Activity card, and shows the ones recorded on your Apple Watch. It keeps no copy."
    /// The About card's sentence after the one about the internet (`PhoneBackupWording.aboutInternet`).
    public static let aboutSentence =
        "If you turn on Apple Health, Raavu also writes sleep and steps to the Health app on this iPhone. If you turn on Apple Watch workouts, it reads workouts and their heart rate from there."
}
