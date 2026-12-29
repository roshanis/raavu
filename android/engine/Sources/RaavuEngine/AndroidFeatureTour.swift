import Foundation
import RingDiaryCore

/// Android 0.7.5 feature tour and Settings > About > "What Raavu can do" list.
///
/// Mirrors `RingDiaryCore.FeatureTour`'s 4-page structure, reusing shared entries verbatim where
/// they apply on Android 0.7.5 and omitting every feature left out of Android 0.7.5 (morning
/// check-in, daily tags, experiments, Ask Raavu, widgets, reminders, dream diary, Apple Health,
/// App lock, doctor report, all-days export, Ring nearby, and setup check).
public enum AndroidFeatureTour {
    public struct Page: Equatable, Sendable, Identifiable {
        public let title: String
        public let features: [Feature]
        public var id: String { title }

        public init(title: String, features: [Feature]) {
            self.title = title
            self.features = features
        }
    }

    private static func shared(_ id: String) -> Feature {
        guard let item = FeatureTour.all.first(where: { $0.id == id }) else {
            preconditionFailure("Missing shared FeatureTour entry: \(id)")
        }
        return item
    }

    public static let pages: [Page] = [
        Page(title: "Every morning", features: [
            shared("scores"),
            shared("explainers"),
            shared("bedtime"),
        ]),
        Page(title: "Trends and sleep", features: [
            shared("trends"),
            Feature(
                id: "sleep-times",
                title: "Correct the sleep times",
                line: "Trim a night the ring began while you were still awake or ended after you got up. What the ring recorded stays stored.",
                place: "Today > Last night",
                symbol: "clock",
                since: "0.7.5"
            ),
            Feature(
                id: "sleep-need",
                title: "Your sleep need",
                line: "Keep Automatic or set your own sleep need for Sleep debt and Tonight's bedtime.",
                place: "Ring tab > Settings > Mornings",
                symbol: "bed.double",
                since: "0.7.5"
            ),
        ]),
        Page(title: "Make Today yours", features: [
            shared("display"),
            Feature(
                id: "day-order",
                title: "Follows your day",
                line: "Cards reorder for morning, day, evening and night, or stay in the same order all day.",
                place: "Ring tab > Settings > Display",
                symbol: "sun.horizon",
                since: "0.7.5"
            ),
        ]),
        Page(title: "Your data and your ring", features: [
            Feature(
                id: "privacy",
                title: "Privacy mode",
                line: "Hide your scores and readings on Today and Trends, and block screenshots and app-switcher previews, until you turn it off.",
                place: "Ring tab > Settings > Display",
                symbol: "eye.slash",
                since: "0.7.5"
            ),
            shared("backups"),
            Feature(
                id: "ring-logging",
                title: "Overnight logging",
                line: "Choose how often your ring records heart rate and whether it records blood oxygen and stress.",
                place: "Ring tab",
                symbol: "waveform.path.ecg"
            ),
        ]),
    ]

    public static let all: [Feature] = pages.flatMap(\.features)

    public static func page(stored: Int) -> Int {
        min(max(stored, 0), pages.count - 1)
    }

    public static func position(_ page: Int) -> String {
        "\(self.page(stored: page) + 1) of \(pages.count)"
    }

    public static func unseen(seen: [String]?, in features: [Feature] = all) -> [Feature] {
        FeatureTour.unseen(seen: seen, in: features)
    }

    public static func noted(seen: [String]?, in features: [Feature] = all) -> [String] {
        FeatureTour.noted(seen: seen, in: features)
    }
}
