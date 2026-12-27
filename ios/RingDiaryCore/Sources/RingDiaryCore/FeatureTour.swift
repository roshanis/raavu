// RingDiaryCore: everything Raavu can do, one entry each. New people see all of it once, at the end of setup. People who
// use Raavu already see what is new once, after an update. The list itself stays in Settings.
//
// A change that adds something a person can see or use adds its entry here, and its line under "Added" in CHANGELOG.md
// names the entry (`<!-- tour: its-id -->`); tests/test_feature_tour.py fails until both are there.
import Foundation

public struct Feature: Equatable, Sendable, Identifiable {
    /// Kept in the app's settings once it was shown, so an id is never changed or used for something else.
    public let id: String
    public let title: String
    /// One plain sentence or two: what it does for the person.
    public let line: String
    /// Where to find it, said in the list and in "New in Raavu"; nil when `line` says it.
    public let place: String?
    /// Its SF Symbol.
    public let symbol: String
    /// The version that brought it; nil for everything from before 0.7.1.
    public let since: String?

    public init(id: String, title: String, line: String, place: String?, symbol: String, since: String? = nil) {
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
            Feature(id: "bedtime", title: "Tonight's bedtime",
                    line: "In the evening, Raavu suggests a bedtime from your own sleep need.",
                    place: "Today, in the evening", symbol: "bed.double"),
        ]),
        Page(title: "Get to know your days", features: [
            Feature(id: "tags", title: "Daily tags",
                    line: "Note a late meal, travel or a workout with one tap.",
                    place: "Today", symbol: "tag"),
            Feature(id: "experiments", title: "Experiments and habits",
                    line: "See what late coffee, more steps or an earlier bedtime change for you.",
                    place: "Today and Trends", symbol: "testtube.2", since: "0.7.1"),
            Feature(id: "ask", title: "Ask Raavu",
                    line: "Ask about your last 30 days, such as your average sleep last week.",
                    place: "The sparkles button on Today", symbol: "sparkles"),
            Feature(id: "trends", title: "Trends",
                    line: "Your last 7 or 30 days, and a short summary of last week.",
                    place: "Trends", symbol: "chart.line.uptrend.xyaxis"),
            Feature(id: "step-sparkle", title: "A sparkle for a big step day",
                    line: "It shows when you go well past the day's step target.",
                    place: "The Activity card on Today", symbol: "figure.walk", since: "0.7.2"),
        ]),
        Page(title: "Turn on what you like", features: [
            Feature(id: "widget", title: "Widgets",
                    line: "Your scores on the Home Screen or the Lock Screen.",
                    place: "Touch and hold the Home Screen, then add Raavu", symbol: "square.grid.2x2"),
            Feature(id: "reminders", title: "Reminders",
                    line: "A morning reminder and a weekly summary. Both are off until you turn them on.",
                    place: "Ring tab > Settings > Notifications", symbol: "bell"),
            Feature(id: "dreams", title: "Dream diary",
                    line: "Write down or record a dream when you wake up. Off until you turn it on.",
                    place: "Ring tab > Settings > Ask about dreams", symbol: "moon.stars"),
            Feature(id: "display", title: "Your own look",
                    line: "Pick the colours and units, or hide stress and calories.",
                    place: "Ring tab > Settings > Display", symbol: "slider.horizontal.3"),
        ]),
        Page(title: "Your data is yours", features: [
            Feature(id: "privacy", title: "Privacy mode and App lock",
                    line: "Hide your numbers, or open Raavu only with Face ID, Touch ID or your passcode.",
                    place: "Ring tab > Settings > Display", symbol: "lock"),
            Feature(id: "backups", title: "Your backups",
                    line: "Keep a locked copy of your history in a folder you choose.",
                    place: "Ring tab > Settings > Your backups", symbol: "externaldrive"),
            Feature(id: "health", title: "Apple Health",
                    line: "Send your sleep and steps to Health, if you want to.",
                    place: "Ring tab > Settings > Apple Health", symbol: "heart"),
            Feature(id: "files", title: "Reports and files",
                    line: "Make a report for your doctor, or one file with all your days.",
                    place: "Ring tab > Settings", symbol: "doc.text"),
            Feature(id: "this-list", title: title,
                    line: "The list of every feature is in Ring tab > Settings > About.",
                    place: nil, symbol: "list.bullet", since: "0.7.2"),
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

    // MARK: words

    public static let title = "What Raavu can do"
    public static let next = "Next"
    public static let skip = "Skip"
    public static func position(_ page: Int) -> String { "\(page + 1) of \(pages.count)" }

    public static let newsTitle = "New in Raavu"
    public static let seeAll = "See everything Raavu can do"
}
