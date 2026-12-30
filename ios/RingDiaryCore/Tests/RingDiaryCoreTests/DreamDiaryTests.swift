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
                      skipped: String = "", left: String = "") -> Bool {
        DreamDiary.asks(enabled: enabled, atNight: night, minute: minute, wakeMinute: wake ?? self.wake,
                        skippedDay: skipped, leftDay: left, day: "2026-12-24")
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

    func testAQuestionThatLeftComesBackTheNextMorning() {
        XCTAssertFalse(asks(450, left: "2026-12-24"))
        XCTAssertTrue(asks(450, left: "2026-12-23"))
        // Left in the morning: away until the next one. In the night Raavu may be opened again after another dream.
        for minute in [330, 450, 690] { XCTAssertTrue(DreamDiary.staysAway(minute: minute, wakeMinute: wake), "\(minute)") }
        for minute in [1290, 0, 329] { XCTAssertFalse(DreamDiary.staysAway(minute: minute, wakeMinute: wake), "\(minute)") }
        // Leaving is no answer: the notification still comes, unlike after "I don't remember".
        XCTAssertNotEqual(DreamDiary.leftDayKey, DreamDiary.skippedDayKey)
    }

    func testTheQuestionLeavesAfterThirtySecondsInSight() {
        var stay = DreamStay()
        XCTAssertNil(stay.left(at: 100), "nobody has seen it yet")
        stay.count(true, at: 100)
        XCTAssertEqual(stay.left(at: 100), 30)
        stay.count(true, at: 105)   // said twice
        XCTAssertEqual(stay.left(at: 110), 20)
        // Another tab, the lock screen or an open editor: the time stops, and goes on where it was.
        stay.count(false, at: 110)
        XCTAssertNil(stay.left(at: 500))
        stay.count(false, at: 500)
        stay.count(true, at: 600)
        XCTAssertEqual(stay.left(at: 600), 20)
        XCTAssertEqual(stay.left(at: 620), 0)
        XCTAssertEqual(stay.left(at: 700), 0)
    }

    /// "Also at night", minute by minute: asked all along, for the same day, and the morning begins once, 2 hours before the
    /// wake-up time. That change is what gives the morning's question its own 30 seconds.
    func testTheNightTurnsIntoTheMorningOnce() {
        for wake in AutoSyncPolicy.wakeChoices {
            var days = Set<String>()
            for ahead in stride(from: 600, to: -240, by: -1) {
                let minute = ((wake - ahead) % 1440 + 1440) % 1440, evening = ahead > wake
                XCTAssertTrue(asks(minute, wake: wake, night: true), "\(ahead) before \(wake)")
                XCTAssertEqual(DreamDiary.staysAway(minute: minute, wakeMinute: wake), ahead <= 120, "\(ahead) before \(wake)")
                days.insert(DreamDiary.day(.init(at(evening ? 23 : 24, minute / 60, minute % 60), calendar: utc), wakeMinute: wake, atNight: true))
            }
            XCTAssertEqual(days, ["2026-12-24"], "\(wake)")
        }
    }

    func testAnOpenSheetLeavesTheQuestionTheTimeItHad() {
        var stay = DreamStay()
        stay.count(true, at: 0)
        stay.count(false, at: 5)
        stay.count(true, at: 65)
        XCTAssertEqual(stay.left(at: 65), 25)
    }

    func testATapOnTheQuestionGivesItThirtySecondsMore() {
        var stay = DreamStay()
        stay.count(true, at: 0)
        stay.startAfresh(at: 29)
        XCTAssertEqual(stay.left(at: 29), 30)
        XCTAssertEqual(stay.left(at: 58), 1)
        // Tapped, then written: the time stands still until the editor closes, and all of it is there again.
        stay.count(false, at: 58)
        stay.startAfresh(at: 300)
        XCTAssertNil(stay.left(at: 300))
        stay.count(true, at: 300)
        XCTAssertEqual(stay.left(at: 310), 20)
    }

    func testADreamBelongsToTheMorningAfterIt() {
        func day(_ h: Int, _ m: Int, wake: Int? = nil, atNight: Bool = true) -> String {
            DreamDiary.day(.init(at(24, h, m), calendar: utc), wakeMinute: wake ?? self.wake, atNight: atNight)
        }
        XCTAssertEqual(day(3, 0), "2026-12-24")
        XCTAssertEqual(day(7, 30), "2026-12-24")
        XCTAssertEqual(day(11, 0), "2026-12-24")
        XCTAssertEqual(day(23, 30), "2026-12-25")
        XCTAssertEqual(day(9, 0, wake: 14 * 60), "2026-12-24")
        XCTAssertEqual(DreamDiary.day(.init(at(31, 23, 0), calendar: utc), wakeMinute: wake, atNight: true), "2027-01-01")
        // Without "Also at night" Today doesn't ask at 23:30, so a dream added in the diary then is about the day behind.
        XCTAssertEqual(day(23, 30, atNight: false), "2026-12-24")
        XCTAssertEqual(day(23, 30, wake: 30, atNight: false), "2026-12-25")
    }

    /// Whenever the question stands, on either side of midnight, the dream goes to the morning it asks about.
    func testTheQuestionAndTheDiaryAgreeOnTheDay() {
        for atNight in [false, true] {
            for wake in stride(from: 0, to: 1440, by: 30) {
                for minute in stride(from: 0, to: 1440, by: 15) where asks(minute, wake: wake, night: atNight) {
                    let day = DreamDiary.day(.init(at(24, minute / 60, minute % 60), calendar: utc), wakeMinute: wake, atNight: atNight)
                    let ahead = ((wake - minute) % 1440 + 1440) % 1440   // to the next wake-up
                    let tomorrow = ahead > 0 && ahead <= (atNight ? 600 : 120) && minute + ahead >= 1440
                    XCTAssertEqual(day, tomorrow ? "2026-12-25" : "2026-12-24", "\(minute) before \(wake)")
                }
            }
        }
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
        // Too long is refused, never cut.
        let longest = String(repeating: "a", count: DreamDiary.longestText)
        log.setText(longest, id: "2026-12-23-071600")
        log.setText(longest + "b", id: "2026-12-23-071600")
        log.add(dream("2026-12-23-081600", text: longest + "b"))
        XCTAssertEqual(log.dreams(on: "2026-12-23").map(\.text), [longest])
        XCTAssertTrue(DreamDiary.fits(" \(longest)\n"))
        XCTAssertFalse(DreamDiary.fits(longest + "b"))
        log.remove(id: "2026-12-24-071502")
        XCTAssertEqual(log.days, ["2026-12-23"])
    }

    func testALostRecordingComesBackOnItsDate() {
        let log = DreamLog(dreams: [dream("2026-12-24-071502", recorded: true)])
        let files = ["ring.db", "dreams.json", "dream-2026-12-24-071502.m4a", "dream-2026-12-20-031500.m4a",
                     "dream-../../ring.m4a", "dream-2026-12-20.m4a", "dream-2026-12-20-031500.txt"]
        var asked: [String] = []
        func found(_ log: DreamLog, finished: Bool = true) -> (log: DreamLog, broken: [String]) {
            log.withLostRecordings(files: files, day: { DreamDiary.day($0, wakeMinute: wake, atNight: true) },
                                   finished: { asked.append($0); return finished })
        }
        let all = found(log).log
        XCTAssertEqual(asked, [files[3]], "only a recording the diary doesn't know")
        XCTAssertEqual(all.days, ["2026-12-24", "2026-12-20"])
        XCTAssertEqual(all.dreams.last, Dream(id: "2026-12-20-031500", day: "2026-12-20", minute: 195, text: "", recorded: true))
        XCTAssertEqual(found(all).log, all)
        // Closed in the middle of a recording: the file is there and nothing can play it.
        XCTAssertEqual(found(log, finished: false).log, log)
        XCTAssertEqual(found(log, finished: false).broken, [files[3]])
        XCTAssertEqual(DreamRecording.file(id: "2026-12-20-031500"), files[3])
    }

    /// The recording also ends because the person leaves: the message waits for the next page, and goes once seen.
    func testTheMessageWaitsForAPage() {
        var notice = RecordingNotice()
        notice.pageAppeared()
        notice.pageGone()
        notice.settle()
        notice.raise("lost")   // half a second after the page went
        notice.settle()
        XCTAssertEqual(notice.text, "lost")
        notice.pageAppeared()
        XCTAssertEqual(notice.text, "lost")
        notice.pageGone()
        notice.pageAppeared()   // the question only moved to another place on Today
        notice.settle()
        XCTAssertEqual(notice.text, "lost")
        notice.pageGone()
        notice.settle()
        XCTAssertNil(notice.text)

        notice.pageAppeared()
        notice.raise("cut short")   // seen at once
        notice.pageGone()
        notice.settle()
        XCTAssertNil(notice.text)
    }

    /// Only what plays counts as saved, and what is missing is said.
    func testWhatBecomesOfARecording() {
        func outcome(_ ran: Double, _ length: Double?, _ complete: Bool = true, finished: Bool = true) -> DreamRecording.Outcome {
            DreamRecording.outcome(ran: ran, finished: finished, length: length, complete: complete)
        }
        XCTAssertEqual(outcome(0.6, 0.5), .tap)
        XCTAssertEqual(outcome(42, 41.8), .keep)
        XCTAssertEqual(outcome(300, 300), .keep)
        XCTAssertEqual(outcome(42, 0), .lost)
        XCTAssertEqual(outcome(42, nil, finished: false), .lost)
        XCTAssertEqual(outcome(0.6, nil, false, finished: false), .lost, "it failed, so it was no tap by mistake")
        XCTAssertEqual(outcome(42, nil), .cutShort, "a whole file stays, also when iOS can't open it at that moment")
        XCTAssertEqual(outcome(42, 41.8, false), .cutShort)
        XCTAssertEqual(outcome(42, 12), .cutShort)
    }

    /// The index of an .m4a is written when a recording ends.
    func testAFileIsFinishedWithItsIndex() {
        func box(_ name: String, _ body: [UInt8] = [], size: UInt32? = nil) -> Data {
            var out = Data()
            withUnsafeBytes(of: (size ?? UInt32(8 + body.count)).bigEndian) { out.append(contentsOf: $0) }
            out.append(contentsOf: Array(name.utf8))
            out.append(contentsOf: body)
            return out
        }
        let head = box("ftyp", [1, 2, 3, 4])
        let sound = box("mdat", Array("moov".utf8))
        let index = box("moov", [0, 0, 0, 8])
        /// A box whose length stands behind its name, in 8 bytes.
        let long = box("mdat", [0, 0, 0, 0, 0, 0, 0, 18, 1, 2], size: 1)
        let huge = box("mdat", [UInt8](repeating: 255, count: 8), size: 1)
        let toTheEnd = box("mdat", [1, 2], size: 0)

        var whole: [Data] = [head + sound + index, head + index + sound, head + long + index]
        whole.append(head + sound + box("moov", [1], size: 0))
        whole.append(head + index + sound.dropLast())   // plays up to where it breaks off
        for file in whole {
            XCTAssertTrue(DreamRecording.isFinished(file))
            let slice = (Data([9, 9]) + file).dropFirst(2)
            XCTAssertTrue(DreamRecording.isFinished(slice))
        }
        var cut: [Data] = [Data(), Data([0, 0]), head, head + sound, head + toTheEnd, head + index.dropLast(), head + huge]
        cut.append(head + box("mdat", size: 3) + index)
        cut.append(head + box("mdat", size: 1))
        cut.append(head + sound + box("moov"))   // an index of nothing
        cut.append(head + index)                 // no sound
        cut.append(head + box("mdat") + index)
        for (n, file) in cut.enumerated() { XCTAssertFalse(DreamRecording.isFinished(file), "\(n)") }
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
        XCTAssertEqual([1, 2].map(DreamWording.inDiary), ["1 dream in the diary", "2 dreams in the diary"])
        XCTAssertNil(DreamWording.night(asleepMinutes: nil))
        XCTAssertTrue(DreamWording.night(asleepMinutes: 432)!.hasPrefix("Asleep for 7"))
        XCTAssertTrue(DreamWording.switchNote.contains("goes away after \(Int(DreamStay.longest)) seconds on the screen, but not with VoiceOver"))
        XCTAssertTrue(DreamWording.switchNote.contains("With this on, you can also add a dream in Trends"), "Trends has no diary before that")
        let words = [DreamWording.kept, DreamWording.switchNote, DreamWording.empty, DreamWording.nightNote]
        for word in words { XCTAssertFalse(word.lowercased().contains("health"), word) }
    }
}
