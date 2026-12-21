import XCTest
@testable import RingDiaryCore

/// 0.6.0 retired the Apple-worded morning note. A 0.5.x phone's switch and tries are removed at start; Ask's
/// own switch and every other setting stay.
final class RetiredAppleNoteTests: XCTestCase {
    private var suite = ""
    private var defaults: UserDefaults!

    override func setUp() {
        suite = "RetiredAppleNoteTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
    }

    func testBothOldKeysGoAndAskAndOtherSettingsStay() {
        for askOn in [true, false] {
            defaults.set(true, forKey: "appleNote.on")
            defaults.set(Data("{\"day\":\"2026-12-01\",\"text\":\"model words\"}".utf8), forKey: "appleNote.state")
            defaults.set(askOn, forKey: AskModelUse.switchKey)
            defaults.set(true, forKey: "ringsync.morning-reminder")
            RetiredSettings.removeAll(from: defaults)
            XCTAssertNil(defaults.object(forKey: "appleNote.on"))
            XCTAssertNil(defaults.object(forKey: "appleNote.state"))
            XCTAssertEqual(defaults.object(forKey: AskModelUse.switchKey) as? Bool, askOn)
            XCTAssertEqual(defaults.object(forKey: "ringsync.morning-reminder") as? Bool, true)
        }
    }

    func testASecondRunIsHarmless() {
        defaults.set(true, forKey: AskModelUse.switchKey)
        RetiredSettings.removeAll(from: defaults)
        RetiredSettings.removeAll(from: defaults)
        XCTAssertEqual(defaults.object(forKey: AskModelUse.switchKey) as? Bool, true)
        XCTAssertNil(defaults.object(forKey: "appleNote.on"))
    }

    func testAskAsksTheModelOnlyWhenOnAndAvailable() {
        let all: [AppleModelAvailability] = [.available, .needsNewerSystem, .deviceNotEligible, .notEnabled,
                                             .notReady, .unknown]
        for a in all {
            XCTAssertEqual(AskModelUse.asksModel(switchOn: true, availability: a), a == .available, "\(a)")
            XCTAssertFalse(AskModelUse.asksModel(switchOn: false, availability: a), "\(a)")
            XCTAssertEqual(AskModelUse.switchDisabled(switchOn: false, availability: a), a != .available, "\(a)")
            XCTAssertFalse(AskModelUse.switchDisabled(switchOn: true, availability: a), "\(a)")
        }
    }

    /// The whole path with a made-up model: an unavailable one is never asked; an available one is asked for a
    /// question off the list, and its suggestion is shown as a question to tap.
    func testAskWithAMadeUpModel() async {
        let off = "Is tea in the afternoon a problem for my nights?"
        for (availability, expectAsked) in [(AppleModelAvailability.available, true), (.notReady, false),
                                            (.notEnabled, false)] {
            var asked = 0
            let got = await AskQuestions.resolve(off, tapped: nil,
                                                 apple: AskModelUse.asksModel(switchOn: true, availability: availability),
                                                 sort: { _ in asked += 1; return .query(.tag(.lateCaffeine)) },
                                                 stillWanted: { true })
            XCTAssertEqual(asked, expectAsked ? 1 : 0, "\(availability)")
            XCTAssertEqual(got, .notOnList(suggestion: expectAsked ? .tag(.lateCaffeine) : nil), "\(availability)")
        }
    }

    /// The phone's note is the plain one, with the phone's author; a day with no score has no note.
    func testThePhonesNoteIsPlain() {
        let note = TodaySummary.Note.phonePlain(day: "2026-12-20", text: "Slept 7h 10m.", hasScore: true)
        XCTAssertEqual(note?.text, "Slept 7h 10m.")
        XCTAssertEqual(note?.author, TodaySummary.Note.phoneAuthor)
        XCTAssertEqual(note.map(Wording.noteAuthor), "From this phone")
        XCTAssertEqual(note?.writtenByClaude, false)
        XCTAssertNil(TodaySummary.Note.phonePlain(day: "2026-12-20", text: "Slept 7h 10m.", hasScore: false))
        XCTAssertNil(TodaySummary.Note.phonePlain(day: "2026-12-20", text: nil, hasScore: true))
        XCTAssertNil(TodaySummary.Note.phonePlain(day: "2026-12-20", text: "", hasScore: true))
    }
}
