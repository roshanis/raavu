// RingDiaryCore: Help and feedback on the Settings page, and every address the app opens. Check setup makes the text to send,
// and two links say where to; two more, under About, are the privacy policy and the terms.
// Raavu has no network code: a tap hands the link to the mail app or the browser, and nothing opens before it.
import Foundation

public enum HelpWording {
    public static let title = "Help and feedback"

    public static let emailTitle = "Email us"
    /// The company's public address, for everyone who uses Raavu. It is the one real address allowed in the repository
    /// (AGENTS.md, "Content rules"; tests/test_repo_privacy.py names it).
    public static let email = "info@missiontheorylabs.com"
    /// Only the subject is filled in: what a person writes, and whether they add the result of Check setup, is up to them.
    public static let emailLink = URL(string: "mailto:\(email)?subject=Raavu")!

    public static let websiteTitle = "Website"
    public static let website = "missiontheorylabs.com"
    public static let websiteLink = URL(string: "https://\(website)")!

    /// Under About (#293).
    public static let privacyTitle = "Privacy policy"
    public static let privacy = "\(website)/privacy"
    public static let privacyLink = URL(string: "https://\(privacy)")!
    public static let termsTitle = "Terms of use"
    public static let terms = "\(website)/terms"
    public static let termsLink = URL(string: "https://\(terms)")!

    /// Under the section.
    public static let footer = "Need help? Tap Check setup first and send us its result. It holds no readings, names or ids. "
        + "The links open your mail app or your browser, and Raavu itself sends nothing. "
        + "TestFlight testers can also send feedback from the TestFlight app."
}
