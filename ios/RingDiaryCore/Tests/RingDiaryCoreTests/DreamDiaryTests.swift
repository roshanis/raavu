import XCTest
@testable import RingDiaryCore

final class DreamDiaryTests: XCTestCase {
    private let wake = 7 * 60 + 30
    private var utc: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(secondsFromGMT: 0)!
        return c
    }

    private func at(_ day: Int, _ hour: Int, _ minute: Int, _ second: Int = 0) -> Date {
        utc.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute, second: second))!
    }

    private func dream(_ id: String, day: String? = nil, text: String = "A blue door", recorded: Bool = false) -> Dream {
        Dream(id: id, day: day ?? String(id.prefix(10)), minute: 435, text: text, recorded: recorded)
    }

    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("dreams-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private func asks(_ minute: Int, wake: Int? = nil, enabled: Bool = true, night: Bool = false,
                      skipped: String = "") -> Bool {
        DreamDiary.asks(enabled: enabled, atNight: night, minute: minute, wakeMinute: wake ?? self.wake,
                        skippedDay: skipped, day: "2026-12-24")
    }

    func testTodayAsksAroundTheWakeUpTimeOnly() {
        for minute in [330, 450, 690] { XCTAssertTrue(asks(minute), "\(minute)") }
        for minute in [329, 691, 900, 1380, 120] { XCTAssertFalse(asks(minute), "\(minute)") }
        XCTAssertFalse(asks(450, enabled: false))
        XCTAssertFalse(asks(450, enabled: false, night: true))
    }

    func testAtNightOnlyWhenThatIsOn() {
        for minute in [1290, 1439, 0, 180] {
            XCTAssertTrue(asks(minute, night: true), "\(minute)")
            XCTAssertFalse(asks(minute), "\(minute)")
        }
        XCTAssertFalse(asks(1289, night: true))
        XCTAssertFalse(asks(800, night: true))
    }

    func testAWakeUpTimeInTheAfternoonOrJustAfterMidnight() {
        XCTAssertTrue(asks(15 * 60, wake: 14 * 60))
        XCTAssertFalse(asks(8 * 60, wake: 14 * 60))
        XCTAssertTrue(asks(23 * 60 + 30, wake: 30))
        XCTAssertFalse(asks(21 * 60, wake: 30))
    }

    func testIDontRememberCountsForThatDayOnly() {
        XCTAssertFalse(asks(450, skipped: "2026-12-24"))
        XCTAssertTrue(asks(450, skipped: "2026-12-23"))
    }

    func testADreamBelongsToTheMorningAfterIt() {
        func day(_ h: Int, _ m: Int, wake: Int? = nil) -> String {
            DreamDiary.day(.init(at(24, h, m), calendar: utc), wakeMinute: wake ?? self.wake)
        }
        XCTAssertEqual(day(3, 0), "2026-12-24")
        XCTAssertEqual(day(7, 30), "2026-12-24")
        XCTAssertEqual(day(11, 0), "2026-12-24")
        XCTAssertEqual(day(23, 30), "2026-12-25")
        XCTAssertEqual(day(9, 0, wake: 14 * 60), "2026-12-24")
        XCTAssertEqual(DreamDiary.day(.init(at(31, 23, 0), calendar: utc), wakeMinute: wake), "2027-01-01")
    }

    func testTheStampIsThePhonesOwnTimeAndComesBack() {
        var tokyo = utc
        tokyo.timeZone = TimeZone(secondsFromGMT: 9 * 3600)!
        let told = DreamDiary.Told(at(23, 22, 15, 2), calendar: tokyo)
        XCTAssertEqual(told.stamp, "2026-12-24-071502")
        XCTAssertEqual(DreamDiary.Told(stamp: told.stamp), told)
        XCTAssertEqual(DreamDiary.Told(stamp: told.stamp + "-2"), told)
        for bad in ["", "2026-12-24", "2026-13-24-071502", "2026-12-24-246000", "2026-12-24-7150", "2026-12-24-071502-x"] {
            XCTAssertNil(DreamDiary.Told(stamp: bad), bad)
        }
    }

    func testAddEditAndDelete() {
        var log = DreamLog()
        log.add(dream("2026-12-24-071502", text: "  A blue door\n"))
        log.add(dream("2026-12-24-071502", text: "The same moment"))
        log.add(dream("2026-12-24-071600", text: " \n "))
        log.add(dream("2026-12-23-071600", text: "", recorded: true))
        XCTAssertEqual(log.dreams.map(\.text), ["A blue door", ""])
        XCTAssertEqual(log.days, ["2026-12-24", "2026-12-23"])
        XCTAssertEqual(log.freeID(.init(at(24, 7, 15, 2), calendar: utc)), "2026-12-24-071502-2")
        XCTAssertEqual(log.freeID(.init(at(24, 7, 15, 3), calendar: utc)), "2026-12-24-071503")
        log.setText("  ", id: "2026-12-24-071502")
        XCTAssertEqual(log.dreams(on: "2026-12-24").first?.text, "A blue door")
        log.setText("At sea", id: "2026-12-23-071600")
        log.setText(" ", id: "2026-12-23-071600")
        XCTAssertEqual(log.dreams(on: "2026-12-23").first?.text, "")
        log.setText(String(repeating: "a", count: 9_000), id: "2026-12-23-071600")
        XCTAssertEqual(log.dreams(on: "2026-12-23").first?.text.count, DreamDiary.longestText)
        log.remove(id: "2026-12-24-071502")
        XCTAssertEqual(log.days, ["2026-12-23"])
    }

    func testALostRecordingComesBackOnItsDate() {
        let log = DreamLog(dreams: [dream("2026-12-24-071502", recorded: true)])
        let files = ["ring.db", "dreams.json", "dream-2026-12-24-071502.m4a", "dream-2026-12-20-031500.m4a",
                     "dream-../../ring.m4a", "dream-2026-12-20.m4a", "dream-2026-12-20-031500.txt"]
        let all = log.withLostRecordings(files: files)
        XCTAssertEqual(all.days, ["2026-12-24", "2026-12-20"])
        XCTAssertEqual(all.dreams.last, Dream(id: "2026-12-20-031500", day: "2026-12-20", minute: 195, text: "", recorded: true))
        XCTAssertEqual(all.withLostRecordings(files: files), all)
        XCTAssertEqual(DreamRecording.file(id: "2026-12-20-031500"), files[3])
    }

    func testTheFileKeepsEverythingAndADamagedOneIsNeverLost() throws {
        let url = try folder().appendingPathComponent(DreamFile.name)
        XCTAssertEqual(DreamFile.read(url), .none)
        let log = DreamLog(dreams: [dream("2026-12-24-071502", text: "Ein \"blaues\" Tor 🌊\nund Meer"),
                                    dream("2026-12-24-071503", text: "", recorded: true)])
        try DreamFile.save(log, to: url, was: .none)
        XCTAssertEqual(DreamFile.read(url), .log(log))

        let newer = Data(#"{"dreams":[],"kind":"ring-diary-dreams","schema":2}"#.utf8)
        try newer.write(to: url)
        let was = DreamFile.read(url)
        XCTAssertEqual(was, .damaged(newer))
        try DreamFile.save(log, to: url, was: was)
        XCTAssertEqual(try Data(contentsOf: url.appendingPathExtension("damaged")), newer)
        XCTAssertEqual(DreamFile.read(url), .log(log))
        XCTAssertThrowsError(try DreamFile.save(log, to: url, was: .unreadable))
    }

    func testOneBadDreamKeepsTheWholeFile() {
        for id in ["../../ring", "2026-12-24-071502.m4a", "2026-12-24-071502-99999999999", ""] {
            let bad = #"{"dreams":[{"day":"2026-12-24","id":"\#(id)","minute":3,"recorded":true,"text":""}],"kind":"ring-diary-dreams","schema":1}"#
            XCTAssertNil(DreamFile.decode(Data(bad.utf8)), id)
        }
    }

    func testTheNoticeComesAtTheWakeUpTimeOnceADay() {
        let early = DreamNotice.dates(now: at(24, 5, 0), wakeMinute: wake, done: [], calendar: utc)
        XCTAssertEqual(early.count, 7)
        XCTAssertEqual(early.first, at(24, 7, 30))
        XCTAssertEqual(DreamNotice.dates(now: at(24, 7, 30), wakeMinute: wake, done: [], calendar: utc).first, at(25, 7, 30))
        XCTAssertEqual(DreamNotice.dates(now: at(24, 5, 0), wakeMinute: wake, done: ["2026-12-24"], calendar: utc).first,
                       at(25, 7, 30))
        XCTAssertEqual(DreamNotice.id(early[0], calendar: utc), "dream-2026-12-24")
    }

    func testWording() {
        XCTAssertEqual(DreamWording.length(42.9), "0:42")
        XCTAssertEqual(DreamWording.length(125), "2:05")
        XCTAssertEqual(DreamWording.saved(1), "1 dream saved")
        XCTAssertNil(DreamWording.night(asleepMinutes: nil))
        XCTAssertTrue(DreamWording.night(asleepMinutes: 432)!.hasPrefix("Asleep for 7"))
        let words = [DreamWording.kept, DreamWording.switchNote, DreamWording.empty, DreamWording.nightNote]
        for word in words { XCTAssertFalse(word.lowercased().contains("health"), word) }
    }
}
