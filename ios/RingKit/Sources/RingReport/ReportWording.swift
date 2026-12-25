// RingReport: the fixed texts of the report. Plain words, no judgement of the numbers, and none of
// the words the app never uses (ReportWordingTests scans every text here).

public enum ReportWording {
    /// The report's title.
    public static let title = "Ring report"

    /// The wellness note on the first page and in the FHIR file.
    public static let wellnessNote =
        "Raavu is a wellness app, not a medical device. These numbers come from a consumer smart ring "
        + "(Colmi R09) and have not been checked against medical equipment. Readings can be missing or wrong, "
        + "for example when the ring was loose, off the finger or charging."

    /// Under the wellness note: what the report is for.
    public static let purpose =
        "This report was made on the person's own iPhone, from their own ring, to bring to a conversation "
        + "with their doctor. It shows what the ring recorded, with any sleep times the person corrected in the "
        + "app; it does not interpret it. Do not use it to make decisions about your health on its own."

    /// The short wellness line in the footer of every page, so a page printed or shared on its own
    /// still says what the numbers are.
    public static let footerNote = "Wellness data from a consumer smart ring. Not a medical device."

    /// The line about the halves comparison under the summary table.
    public static let halvesNote =
        "Change compares the average of the first half of the period with the second half. A difference "
        + "counts only when it is at least 30 min of sleep, 3 bpm, 5 ms, 1% SpO2, 0.3 \u{00B0}C or "
        + "1,000 steps. This is a rough allowance, not a statistical test."

    /// The line about the FHIR file.
    public static let fhirNote =
        "The same day-by-day numbers are also in a FHIR file (the health record standard, version R4), "
        + "for systems that can import it."

    /// "Made on 22 Nov 2026 by the Raavu iPhone app."
    public static func madeLine(_ made: String) -> String {
        "Made on \(made) by the Raavu iPhone app."
    }

    /// "21 Oct 2026 to 19 Nov 2026 (30 days)".
    public static func periodLine(from: String, to: String, days: Int) -> String {
        "\(from) to \(to) (\(days) days)"
    }

    /// "Days with data: 21 of 30".
    public static func coverageLine(_ withData: Int, of days: Int) -> String {
        "Days with data: \(withData) of \(days)"
    }

    /// "Usual bedtime 23:10 and wake time 06:55 (the middle of 28 nights)."
    public static func sleepTimesLine(bedtime: String, wake: String, nights: Int) -> String {
        "Usual bedtime \(bedtime) and wake time \(wake) (the middle of \(nights) \(nights == 1 ? "night" : "nights"))."
    }

    /// Every fixed text, for the word scan.
    public static var all: [String] {
        [title, wellnessNote, purpose, footerNote, halvesNote, fhirNote, madeLine("1 Jan 2026"),
         periodLine(from: "a", to: "b", days: 30), coverageLine(1, of: 30),
         sleepTimesLine(bedtime: "23:00", wake: "07:00", nights: 2)]
            + ReportMetric.allCases.flatMap { [$0.title, $0.howMade] }
            + ReportMetric.allCases.flatMap { m in
                [HalvesChange.tooFewDays, .aboutTheSame, .higher, .lower].map { $0.text(m) }
            }
    }
}
