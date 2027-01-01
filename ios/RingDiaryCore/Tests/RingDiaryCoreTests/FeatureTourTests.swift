import XCTest
@testable import RingDiaryCore

final class FeatureTourTests: XCTestCase {
    private func feature(_ id: String, since: String? = nil) -> Feature {
        Feature(id: id, title: id, line: "", place: "", symbol: "", since: since)
    }

    /// The tour's pages hold every entry, once.
    func testTheTourShowsEveryEntryOnce() {
        XCTAssertEqual(FeatureTour.pages.flatMap(\.features), FeatureTour.all)
        XCTAssertEqual(Set(FeatureTour.all.map(\.id)).count, FeatureTour.all.count)
        XCTAssertEqual(Set(FeatureTour.all.map(\.title)).count, FeatureTour.all.count)
        XCTAssertEqual(Set(FeatureTour.pages.map(\.title)).count, FeatureTour.pages.count)
        XCTAssertEqual(FeatureTour.position(0), "1 of \(FeatureTour.pages.count)")
        // A page kept by the app is always one there is, also after an update with fewer pages.
        XCTAssertEqual([-1, 0, 2, 99].map(FeatureTour.page), [0, 0, 2, FeatureTour.pages.count - 1])
    }

    func testEveryEntryIsShortAndSaysWhereItIs() {
        for page in FeatureTour.pages { XCTAssertTrue((1...5).contains(page.features.count), "\(page.title) is too long for one screen") }
        for feature in FeatureTour.all {
            XCTAssertFalse(feature.symbol.isEmpty, feature.id)
            XCTAssertFalse(feature.place.isEmpty, feature.id)
            XCTAssertLessThanOrEqual(feature.title.count, 30, feature.title)
            XCTAssertLessThanOrEqual(feature.line.count, 90, feature.line)
            XCTAssertTrue(feature.line.hasSuffix("."), feature.line)
            for word in ["Mac", "\u{2014}", "diagnos", "Oura"] {
                XCTAssertFalse([feature.title, feature.line, feature.place].joined(separator: " ").contains(word), "\(word): \(feature.id)")
            }
        }
    }

    /// The names the app itself uses, so the list and the screens agree.
    func testTheNamesAreTheAppsOwn() {
        let titles = FeatureTour.all.map(\.title)
        for name in [ExperimentsLine.title, DreamWording.title] { XCTAssertTrue(titles.contains(name), name) }
        XCTAssertTrue(FeatureTour.all.contains { $0.place.hasSuffix(DreamWording.switchTitle) })
        XCTAssertTrue(titles.contains { $0.contains(AppLockWording.switchTitle) })
        XCTAssertTrue(FeatureTour.all.contains { $0.line.hasPrefix(NearbyWording.entry) })
        XCTAssertTrue(FeatureTour.all.contains { $0.id == "daily-backups" && $0.line.contains("With \"\(PhoneBackupWording.daily)\" on") })
        let display = FeatureTour.all.first { $0.id == "display" }?.line ?? ""
        for look in AmbientLook.Look.allCases { XCTAssertTrue(display.contains(look.label), look.label) }
    }

    /// After an update, someone who uses Raavu sees what it brought, and nothing twice.
    func testNewsIsWhatWasNotShownYet() {
        let before = [feature("old"), feature("a", since: "0.7.1")]
        let after = before + [feature("b", since: "0.7.2"), feature("c", since: "0.7.5"), feature("d", since: "0.7.10")]
        // A phone from before Raavu kept this: everything since 0.7.1, the newest first, and never the older features.
        XCTAssertEqual(FeatureTour.unseen(seen: nil, in: after).map(\.id), ["d", "c", "b", "a"])
        let seen = FeatureTour.noted(seen: nil, in: before)
        XCTAssertEqual(FeatureTour.unseen(seen: seen, in: before), [])
        XCTAssertEqual(FeatureTour.unseen(seen: seen, in: after).map(\.id), ["d", "c", "b"])
        XCTAssertEqual(FeatureTour.unseen(seen: FeatureTour.noted(seen: seen, in: after), in: after), [])
        // Back to the older version for a while, and forward again.
        let back = FeatureTour.noted(seen: FeatureTour.noted(seen: seen, in: after), in: before)
        XCTAssertEqual(FeatureTour.unseen(seen: back, in: after), [])
        // An entry written later for something that was always there is no news.
        XCTAssertEqual(FeatureTour.unseen(seen: seen, in: before + [feature("also old")]), [])
        // Two of the same version keep the list's order.
        XCTAssertEqual(FeatureTour.unseen(seen: [], in: [feature("x", since: "1.0"), feature("y", since: "1.0")]).map(\.id), ["x", "y"])
    }

    /// Someone new has had the tour, so the news stays away until the next feature.
    func testSomeoneNewSeesTheTourAndNoNews() {
        XCTAssertEqual(FeatureTour.unseen(seen: FeatureTour.noted(seen: nil)), [])
        XCTAssertFalse(FeatureTour.unseen(seen: nil).isEmpty)
    }

    func testTheExampleSaysThatItIsMadeUpAndAddsUp() {
        XCTAssertTrue(ExampleMorning.label.contains("made up"))
        XCTAssertEqual(ExampleMorning.comparedWithYou, "Compared with you: 4 above your usual")
        for score in [ExampleMorning.readiness, ExampleMorning.sleep, ExampleMorning.activity, ExampleMorning.usualReadiness] {
            XCTAssertTrue((0...100).contains(score))
        }
        XCTAssertEqual(ExampleMorning.night.count, Set(ExampleMorning.night.map(\.id)).count)
        for row in ExampleMorning.night { XCTAssertTrue(row.usual.hasPrefix("Usually "), row.usual) }
        XCTAssertEqual(ExampleMorning.night[1].spoken, "Example: Resting heart rate, 56 bpm. Usually 57 bpm.")
    }
}
