// RingDiaryCore: what About says about this release: its version, its date and what is new, in plain words.
// A release pull request updates `current` together with MARKETING_VERSION and the CHANGELOG.md heading;
// tests/test_release_notes.py fails until all three agree.
import Foundation

public struct ReleaseNotes: Equatable, Sendable {
    public let version: String
    /// The release's date, "yyyy-MM-dd", as in its CHANGELOG.md heading. iOS doesn't tell an app when it was released.
    public let day: String
    /// What is new for the person using the app, most important first.
    public let changes: [String]

    public static let current = ReleaseNotes(
        version: "0.7.1",
        day: "2026-12-26",
        changes: [
            "Experiments and habits has a line of its own near the top of Today. Tap it to see them or start one.",
            "An experiment answers in up to three steps, and counts on until you finish it. Its answer stays.",
            "Test your steps or bedtime with nothing to tag, or use \"Try a habit\" for something you do every day.",
            "While one on a tag runs, Daily tags asks how much or how late. There are four new tags, too.",
            "Your backups hold your tags, morning check-ins and experiments too. Tap Back up now once to add them.",
            "The tree ring picture is gone from Trends. Your nights and tags are as they were.",
        ])

    public static let versionLabel = "Version"
    public static let releasedLabel = "Released"
    public static let changesTitle = "What's new"

    /// The notes to show in an app of this version: none when they were written for another one, so a date or a
    /// list never stands beside the wrong version.
    public static func shown(appVersion: String, notes: ReleaseNotes = .current) -> ReleaseNotes? {
        notes.version == appVersion ? notes : nil
    }

    /// "0.6.0 (202612230500)": the version and the build, as TestFlight shows them.
    public static func versionText(app: String, build: String) -> String { "\(app) (\(build))" }

    /// The date in the phone's own language and order ("December 23, 2026"), the same day in every time zone.
    /// Nil when `day` isn't a date, also when Foundation would move it to a real one (February 29 to March 1).
    public func dayText(locale: Locale = .current) -> String? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let reader = DateFormatter()
        reader.calendar = calendar
        reader.timeZone = calendar.timeZone
        reader.locale = Locale(identifier: "en_US_POSIX")
        reader.dateFormat = "yyyy-MM-dd"
        guard let date = reader.date(from: day), reader.string(from: date) == day else { return nil }
        let writer = DateFormatter()
        writer.locale = locale
        writer.calendar = calendar
        writer.timeZone = calendar.timeZone
        writer.dateStyle = .long
        writer.timeStyle = .none
        return writer.string(from: date)
    }
}
