// RingDiaryCore: the texts of Ring tab > Settings > "Your data" (docs/EXPORT.md, "All your days in one file").
public enum AllDaysWording {
    public static let sectionHeader = "Your data"
    /// The row in Settings and the page's title.
    public static let title = "All your days in one file"
    public static let entryFooter = "A file with every day since your first, for any spreadsheet."
    /// The page's paragraphs.
    public static let about = [
        "One row for each day since your first: sleep, night readings, steps, scores, Daily tags and Morning check-ins. What every column means is written in the file.",
        "It is a plain CSV file. Numbers, Excel and Google Sheets open it, and you can read it without Raavu.",
        "The single readings through the day are not in it. They are in your backups. Your dreams are not in it either.",
        "The file is made on this iPhone and leaves it only when you share it.",
    ]
    public static let button = "Share the file"
    public static let privacyFooter = "Privacy mode is on. Turn it off in Ring tab > Settings > Display to make the file."
    public static let making = "Making the file\u{2026}"
    public static let busy = "Your ring is syncing. Try again when the sync ends."
    public static let empty = "There are no readings on this iPhone yet."
    public static let failed = "The file could not be made. Try again."
    /// When the tags or check-ins can't be read, no file is made: it would look as if there were none.
    public static let unreadable = "Your tags or check-ins can't be read, so the file would be missing them. Restart your iPhone and try again."

    /// "Making the file… 60 of 400 days".
    public static func progress(_ done: Int, of days: Int) -> String { "\(making) \(done) of \(days) days" }

    /// Every text, for the tests' word scan.
    public static var all: [String] {
        [sectionHeader, title, entryFooter, button] + about + [privacyFooter, making, busy, empty, failed, unreadable, progress(60, of: 400)]
    }
}
