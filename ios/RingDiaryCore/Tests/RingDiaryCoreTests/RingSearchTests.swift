import XCTest
@testable import RingDiaryCore

final class RingSearchTests: XCTestCase {
    /// What the app does with it: a search that takes a while, and a list that only an awaited one may fill.
    @MainActor private final class Screen {
        var search = RingSearch()
        var list: [String] = []

        func find(_ rings: [String], after delay: Duration) -> Task<Void, Never> {
            let asked = search.begin()
            return Task {
                try? await Task.sleep(for: delay)
                if search.isAwaited(asked) { list = rings }
            }
        }

        func leave() {
            search.leave()
            list = []
        }
    }

    @MainActor func testASearchThatEndsAfterTheScreenWasLeftShowsNothing() async {
        let screen = Screen()
        let first = screen.find(["R09 one"], after: .milliseconds(20))
        screen.leave()
        await first.value
        XCTAssertEqual(screen.list, [])

        // Left after the result: gone too.
        await screen.find(["R09 one"], after: .zero).value
        XCTAssertEqual(screen.list, ["R09 one"])
        screen.leave()
        XCTAssertEqual(screen.list, [])
    }

    @MainActor func testOnlyTheNewestSearchCounts() async {
        let screen = Screen()
        let old = screen.find(["R09 old"], after: .milliseconds(20))
        screen.leave()
        await screen.find(["R09 new"], after: .zero).value
        await old.value
        XCTAssertEqual(screen.list, ["R09 new"])
    }
}
