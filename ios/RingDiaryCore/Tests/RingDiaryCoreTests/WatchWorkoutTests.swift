// Workouts from an Apple Watch on the Activity card (issue 222): which day they belong to and their words. Made-up data.
import XCTest
@testable import RingDiaryCore

final class WatchWorkoutTests: XCTestCase {
    private func calendar(_ zone: String) -> Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: zone)!
        return c
    }

    private func date(_ iso: String) -> Date { ISO8601DateFormatter().date(from: iso)! }

    private func workout(_ id: String = "a", _ start: String = "2026-11-14T13:05:00Z", _ end: String = "2026-11-14T13:52:00Z",
                         seconds: Double = 2820, average: Double? = 118.4, highest: Double? = 150.6) -> WatchWorkout {
        WatchWorkout(id: id, kind: .strength, start: date(start), end: date(end), seconds: seconds, averageHR: average, highestHR: highest)
    }

    func testADayIsMidnightToMidnightOnThePhone() throws {
        let chicago = calendar("America/Chicago")
        let day = try XCTUnwrap(WatchWorkout.interval(of: "2026-11-14", calendar: chicago))
        XCTAssertEqual([day.start, day.end], [date("2026-11-14T06:00:00Z"), date("2026-11-15T06:00:00Z")])
        // 25 and 23 hours when the clocks change, and a day without a midnight starts at 01:00.
        XCTAssertEqual(WatchWorkout.interval(of: "2026-11-01", calendar: chicago)?.duration, 25 * 3600)
        XCTAssertEqual(WatchWorkout.interval(of: "2026-03-08", calendar: chicago)?.duration, 23 * 3600)
        XCTAssertEqual(WatchWorkout.interval(of: "2026-04-24", calendar: calendar("Africa/Cairo"))?.start, date("2026-04-23T22:00:00Z"))
        // The phone's calendar can be another one than the Gregorian that the days are written in.
        var buddhist = Calendar(identifier: .buddhist)
        buddhist.timeZone = chicago.timeZone
        XCTAssertEqual(WatchWorkout.interval(of: "2026-11-14", calendar: buddhist), day)
        XCTAssertNil(WatchWorkout.interval(of: "soon", calendar: chicago))
    }

    func testAWorkoutIsOnTheDayItBegan() throws {
        let chicago = calendar("America/Chicago")
        let late = workout("late", "2026-11-15T05:30:00Z", "2026-11-15T06:40:00Z")   // 23:30 to 00:40
        let midnight = workout("midnight", "2026-11-15T06:00:00Z", "2026-11-15T06:30:00Z")
        let all = [midnight, late, workout("b"), workout("a")]
        let days = try ["2026-11-14", "2026-11-15"].map { try XCTUnwrap(WatchWorkout.interval(of: $0, calendar: chicago)) }
        let found = all.map { (device: String?("Watch6,1"), workout: $0) }
        XCTAssertEqual(WatchWorkout.shown(on: days[0], of: found).map(\.id), ["a", "b", "late"])
        XCTAssertEqual(WatchWorkout.shown(on: days[1], of: found).map(\.id), ["midnight"])
    }

    /// Health hands over every workout of the day; only a watch's are shown, however its name is written.
    func testOnlyWorkoutsRecordedOnAWatchAreShown() throws {
        let day = try XCTUnwrap(WatchWorkout.interval(of: "2026-11-14", calendar: calendar("America/Chicago")))
        let devices = ["Watch6,1", "watch2,4", "iPhone16,2", "iPad14,1", "Apple Watch", "", nil]
        let found = devices.map { (device: $0, workout: workout($0 ?? "none")) }
        XCTAssertEqual(WatchWorkout.shown(on: day, of: found).map(\.id), ["Watch6,1", "watch2,4"])
    }

    /// The card asks Health only with the switch on and the card in sight, and holds nothing it shouldn't.
    func testWhenTheCardAsksHealthAndWhatItHolds() async {
        final class Health: @unchecked Sendable {
            var asked: [String] = []
            var answer: [WatchWorkout]?
        }
        let health = Health()
        func after(_ card: WatchWorkoutsOnCard, _ day: String, on: Bool = true, inSight: Bool = true) async -> WatchWorkoutsOnCard {
            await card.after(.init(day: day, isOn: on, inSight: inSight)) { health.asked.append($0); return health.answer }
        }
        health.answer = [workout()]
        var card = await after(WatchWorkoutsOnCard(), "2026-11-14", on: false)
        card = await after(card, "2026-11-14", inSight: false)   // behind App lock, or the app in the background
        XCTAssertEqual(health.asked, [])
        XCTAssertEqual(card.workouts(on: "2026-11-14"), [])
        card = await after(card, "2026-11-14")
        XCTAssertEqual(health.asked, ["2026-11-14"])
        XCTAssertEqual(card.workouts(on: "2026-11-14"), [workout()])
        XCTAssertEqual(card.workouts(on: "2026-11-13"), [], "another day never shows them")
        // The cover comes and goes: nothing is asked behind it, and the list stays.
        card = await after(card, "2026-11-14", inSight: false)
        XCTAssertEqual(card.workouts(on: "2026-11-14"), [workout()])
        XCTAssertEqual(health.asked.count, 1)
        // Off, and on again with a read that fails: the list from before is gone.
        let off = await after(card, "2026-11-14", on: false)
        XCTAssertEqual(off, WatchWorkoutsOnCard())
        health.answer = nil
        let failedAfterOff = await after(off, "2026-11-14"), failed = await after(card, "2026-11-14")
        XCTAssertEqual(failedAfterOff.workouts(on: "2026-11-14"), [])
        XCTAssertEqual(failed.workouts(on: "2026-11-14"), [])
        XCTAssertEqual(health.asked.count, 3)
    }

    func testTheWords() {
        let chicago = TimeZone(identifier: "America/Chicago")!, gap = Wording.unitGap
        XCTAssertEqual(WatchWorkoutWording.name(.strength), "Strength training")
        XCTAssertEqual(WatchWorkoutWording.name(.other), "Workout")
        XCTAssertEqual(Set(WatchWorkout.Kind.allCases.map(WatchWorkoutWording.name)).count, WatchWorkout.Kind.allCases.count)
        XCTAssertEqual(WatchWorkoutWording.time(workout(), timeZone: chicago), "07:05 – 07:52 · 47\(gap)m")
        // Paused for a while: the minutes are the watch's own count.
        XCTAssertEqual(WatchWorkoutWording.time(workout(seconds: 1790), timeZone: chicago), "07:05 – 07:52 · 30\(gap)m")
        XCTAssertEqual(WatchWorkoutWording.time(workout(seconds: 4000), timeZone: chicago), "07:05 – 07:52 · 1\(gap)h\(gap)07\(gap)m")
        for odd in [Double.nan, .infinity, -1, 1e12] {
            XCTAssertEqual(WatchWorkoutWording.time(workout(seconds: odd), timeZone: chicago), "07:05 – 07:52")
        }
    }

    func testHeartRateIsLeftOutWithoutAReading() {
        let gap = Wording.unitGap
        XCTAssertEqual(WatchWorkoutWording.heartRate(workout()), "Heart rate 118\(gap)bpm on average, 151 at the highest")
        XCTAssertEqual(WatchWorkoutWording.heartRate(workout(highest: nil)), "Heart rate 118\(gap)bpm on average")
        XCTAssertEqual(WatchWorkoutWording.heartRate(workout(average: nil)), "Heart rate 151\(gap)bpm at the highest")
        for none in [nil, 0, .nan, .infinity, 1e300] as [Double?] {
            XCTAssertNil(WatchWorkoutWording.heartRate(workout(average: none, highest: none)))
        }
    }
}
