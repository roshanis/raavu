// RingDiaryCore: the texts of Ring tab > Settings > "Report for your doctor" row and page (docs/IPHONE.md,
// "Report for your doctor"). The report's own texts are in RingKit's RingReport (ReportWording).

public enum DoctorReportWording {
    public static let sectionHeader = "Your doctor"
    public static let entry = "Report for your doctor"
    public static let entryFooter =
        "A PDF and a FHIR file of your ring's numbers, to bring to an appointment. Made on this iPhone and "
        + "shared only where you choose."

    public static let pageTitle = "Report for your doctor"
    public static let intro =
        "Choose how many days to include. The report shows what your ring recorded, with any sleep times "
        + "you corrected, averages, and how each number is made. It is made on this iPhone and goes only where you share it."
    public static let lengthLabel = "Days in the report"
    public static let nameLabel = "Name on the report (optional)"
    public static let nameFooter = "The name is printed on the report only. Raavu does not keep it."

    public static let previewHeader = "In this report"
    public static let loading = "Reading your ring's data\u{2026}"
    public static let busy = "Your ring is syncing. The report will be ready when the sync ends."
    public static let failed = "The report could not be made. Try again."
    public static let empty = "Your ring has no readings in these days yet."
    public static let noReadings = "No readings"
    public static let retry = "Try again"

    public static let shareButton = "Share report"
    public static let making = "Making the report\u{2026}"
    public static let writeFailed = "The files could not be made. Try again."
    /// Under the share buttons while Privacy mode is on (P2): the preview is covered and nothing is shared.
    public static let privacyFooter = "Privacy mode is on. Turn it off in Ring tab > Settings > Display to see or share the report."
    public static let filesFooter =
        "Two files: a PDF to read, and a FHIR file (the health record standard) that some clinic systems "
        + "can import. Raavu is a wellness app, not a medical device."

    /// "Days with data: 21 of 30".
    /// The plain data export on the same page (docs/EXPORT.md).
    public static let dataButton = "Share plain data"
    public static let dataMaking = "Making the files\u{2026}"
    public static let dataFooter =
        "The same days as plain numbers, one row per day, in a JSON and a CSV file, for a spreadsheet or an AI tool "
        + "you choose. No name, ring name or device details are in them. Before you give health numbers to an "
        + "online service, check what it keeps."

    public static func coverage(_ withData: Int, of days: Int) -> String {
        "Days with data: \(withData) of \(days)"
    }

    /// "26 days, average 7 h 13 min" (or "1 day, …").
    public static func metricLine(days: Int, average: String) -> String {
        "\(days) \(days == 1 ? "day" : "days"), average \(average)"
    }

    /// Every text, for the tests' word scan.
    public static var all: [String] {
        [sectionHeader, entry, entryFooter, pageTitle, intro, lengthLabel, nameLabel, nameFooter, previewHeader,
         loading, busy, failed, empty, noReadings, retry, shareButton, making, writeFailed, privacyFooter, filesFooter,
         dataButton, dataMaking, dataFooter,
         coverage(3, of: 30), metricLine(days: 1, average: "x"), metricLine(days: 2, average: "x")]
    }
}
