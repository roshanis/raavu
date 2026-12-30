// RingDiaryCore: what Raavu can do, one entry each. New people see all of them once, at the end of setup. People who use
// Raavu already see what is new once, after an update. The list itself stays in Settings.
//
// A change that adds something a person can see or use adds its entry here, and its line under "Added" in CHANGELOG.md
// names the entry (`<!-- tour: its-id -->`); tests/test_feature_tour.py fails until both are there. It reads the changelog
// only: whether a change belongs under "Added" is for the review.
import Foundation

public struct Feature: Equatable, Sendable, Identifiable {
    /// Kept in the app's settings once it was shown, so an id is never changed or used for something else.
    public let id: String
    public let title: String
    /// One plain sentence or two: what it does for the person.
    public let line: String
    /// Where to find it, said in the list and in "New in Raavu".
    public let place: String
    /// Its SF Symbol.
    public let symbol: String
    /// The version that brought it; nil for everything from before 0.7.1.
    public let since: String?

    public init(id: String, title: String, line: String, place: String, symbol: String, since: String? = nil) {
        self.id = id
        self.title = title
        self.line = line
        self.place = place
        self.symbol = symbol
        self.since = since
    }
}

public enum FeatureTour {
    public struct Page: Equatable, Sendable, Identifiable {
        public let title: String
        public let features: [Feature]
        public var id: String { title }
    }

    public static let pages: [Page] = [
        Page(title: "Every morning", features: [
            Feature(id: "scores", title: "Three daily scores",
                    line: "Readiness, Sleep and Activity, and how each compares with your usual.",
                    place: "Today", symbol: "sun.max"),
            Feature(id: "explainers", title: "What a number means",
                    line: "Tap a score or a reading to see what it is and how to read yours.",
                    place: "Today", symbol: "info.circle"),
            Feature(id: "check-in", title: "Morning check-in",
                    line: "Say how you feel in one tap, before or after you see your scores.",
                    place: "Today", symbol: "text.bubble"),
            Feature(id: "dreams", title: "Dream diary",
                    line: "Write down or record a dream when you wake up. Off until you turn it on.",
                    place: "Raavu's Settings > Ask about dreams", symbol: "moon.stars"),
            Feature(id: "bedtime", title: "Tonight's bedtime",
                    line: "In the evening, Raavu suggests a bedtime from your own sleep need.",
                    place: "Today, in the evening", symbol: "bed.double"),
        ]),
        Page(title: "Get to know your days", features: [
            Feature(id: "tags", title: "Daily tags",
                    line: "Note a late meal, travel or a workout with one tap.",
                    place: "Today", symbol: "tag"),
            Feature(id: "experiments", title: "Experiments and habits",
                    line: "Compare days with late coffee, more steps or an earlier bedtime with your other days.",
                    place: "Today and Trends", symbol: "testtube.2", since: "0.7.1"),
            Feature(id: "ask", title: "Ask Raavu",
                    line: "Ask about your last 30 days, such as your average sleep last week.",
                    place: "The sparkles button on Today", symbol: "sparkles"),
            Feature(id: "trends", title: "Trends",
                    line: "The last 7 or 30 days with readings, and a short summary of last week.",
                    place: "Trends", symbol: "chart.line.uptrend.xyaxis"),
            Feature(id: "fly-again", title: "Starlings and butterflies",
                    line: "Tap Today's first number, at night the moon, to skip them. Hold it to see them again.",
                    place: "Today", symbol: "bird", since: "0.7.4"),
        ]),
        Page(title: "Turn on what you like", features: [
            Feature(id: "widget", title: "Widgets",
                    line: "Your scores on the Home Screen or the Lock Screen.",
                    place: "Touch and hold the Home Screen or the Lock Screen", symbol: "square.grid.2x2"),
            Feature(id: "reminders", title: "Reminders",
                    line: "A morning reminder and a weekly summary. Both are off until you turn them on.",
                    place: "Raavu's Settings > Notifications", symbol: "bell"),
            Feature(id: "raised-heart-rate", title: "Minutes of raised heart rate",
                    line: "An estimate on the Activity card, with your heart rate read every 5 or 10 minutes.",
                    place: "Ring tab > Sensor logging settings", symbol: "heart.text.square", since: "0.7.3"),
            Feature(id: "watch-workouts", title: "Apple Watch workouts",
                    line: "See your watch's workouts on the day you did them. Off until you turn it on.",
                    place: "Raavu's Settings > Apple Health", symbol: "applewatch", since: "0.7.3"),
            Feature(id: "display", title: "Your own look",
                    line: "Pick your units and the Ambient or Plain look, or hide stress and calories.",
                    place: "Raavu's Settings > Display", symbol: "slider.horizontal.3"),
        ]),
        Page(title: "Your data", features: [
            Feature(id: "privacy", title: "Privacy mode and App lock",
                    line: "Hide your numbers, or open Raavu only with Face ID, Touch ID or your passcode.",
                    place: "Raavu's Settings > Display", symbol: "lock"),
            Feature(id: "backups", title: "Your backups",
                    line: "Keep a locked copy of your history in a folder you choose.",
                    place: "Raavu's Settings > Your backups", symbol: "externaldrive"),
            Feature(id: "health", title: "Apple Health",
                    line: "Send your sleep and steps to Health, if you want to.",
                    place: "Raavu's Settings > Apple Health", symbol: "heart"),
            Feature(id: "files", title: "Reports and files",
                    line: "Make a report for your doctor, or one file with all your days.",
                    place: "Raavu's Settings", symbol: "doc.text"),
            Feature(id: "policy", title: "\(HelpWording.privacyTitle) and terms",
                    line: "What happens to your data, and the rules for using Raavu. They open in your browser.",
                    place: "Raavu's Settings > About", symbol: "hand.raised", since: "0.7.6"),
        ]),
        Page(title: "Your ring, and help", features: [
            Feature(id: "wearing", title: FirstSetup.wearTitle,
                    line: "Which finger, which way round and how snug.",
                    place: "Ring tab", symbol: "hand.point.up.left", since: "0.7.6"),
            Feature(id: "cancel-connecting", title: "Cancel while a ring connects",
                    line: "Tapped the wrong ring, or it takes too long? It isn't saved, and you can pick again.",
                    place: "Ring tab, after you tap a ring", symbol: "xmark.circle", since: "0.7.6"),
            Feature(id: "ring-help", title: "Finding your ring",
                    line: "Ring nearby shows if you get closer to it.",
                    place: "Ring tab", symbol: "dot.radiowaves.left.and.right"),
            Feature(id: "charge-reminder", title: ChargeNotice.switchLabel,
                    line: "In the evening, when your ring is probably low. Off until you turn it on.",
                    place: "Raavu's Settings > Notifications", symbol: "battery.25percent", since: "0.7.6"),
            Feature(id: "settings", title: "Settings on every tab",
                    line: "Reminders, units, backups and more, one tap away.",
                    place: "The gear at the top of Today, Trends and the Ring tab", symbol: "gearshape", since: "0.7.6"),
            Feature(id: "help", title: HelpWording.title,
                    line: "Check your setup, write to us or open our website.",
                    place: "Raavu's Settings > \(HelpWording.title)", symbol: "questionmark.circle", since: "0.7.6"),
        ]),
    ]

    public static let all: [Feature] = pages.flatMap(\.features)

    /// What a person who uses Raavu already hasn't been shown yet, the newest version's first. `seen`: the ids kept in the
    /// app's settings (`noted`); nil on a phone that used Raavu before it kept them, which was shown none of this.
    /// What came before 0.7.1 is never news, so an entry written later for something old isn't either.
    public static func unseen(seen: [String]?, in features: [Feature] = all) -> [Feature] {
        let known = Set(seen ?? [])
        let news = features.filter { $0.since != nil && !known.contains($0.id) }
        return news.enumerated().sorted { a, b in
            switch (a.element.since ?? "").compare(b.element.since ?? "", options: .numeric) {
            case .orderedSame: return a.offset < b.offset
            case let order: return order == .orderedDescending
            }
        }.map(\.element)
    }

    /// The ids to keep once the tour or "New in Raavu" was shown: all of them, and those kept before, so going back to an
    /// older version for a while shows nothing twice.
    public static func noted(seen: [String]?, in features: [Feature] = all) -> [String] {
        Set(seen ?? []).union(features.map(\.id)).sorted()
    }

    /// The page to go on at, from what the app's settings hold (0 when nothing does). An update can have changed the pages.
    public static func page(stored: Int) -> Int { min(max(stored, 0), pages.count - 1) }

    // MARK: words

    public static let title = "What Raavu can do"
    /// Under the tour's last page and "New in Raavu".
    public static let staysIn = "The full list is in Raavu's Settings > About."
    public static let next = "Next"
    public static let skip = "Skip"
    public static func position(_ page: Int) -> String { "\(page + 1) of \(pages.count)" }

    public static let newsTitle = "New in Raavu"
    public static let seeAll = "See what else Raavu can do"
}
