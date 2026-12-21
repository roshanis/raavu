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
            defaults.set(askOn, forKey: "ask.appleIntelligence")  // the key 0.5.x saved, spelled out
            defaults.set(true, forKey: "ringsync.morning-reminder")
            RetiredSettings.removeAll(from: defaults)
            XCTAssertNil(defaults.object(forKey: "appleNote.on"))
            XCTAssertNil(defaults.object(forKey: "appleNote.state"))
            XCTAssertEqual(defaults.object(forKey: "ask.appleIntelligence") as? Bool, askOn)
            XCTAssertEqual(AskModelUse.switchKey, "ask.appleIntelligence")  // the app still reads the same key
            XCTAssertEqual(defaults.object(forKey: "ringsync.morning-reminder") as? Bool, true)
        }
    }

    func testASecondRunIsHarmless() {
        defaults.set(true, forKey: "ask.appleIntelligence")
        defaults.set(true, forKey: "appleNote.on")
        RetiredSettings.removeAll(from: defaults)   // first launch of 0.6.0
        RetiredSettings.removeAll(from: defaults)   // the next launch
        XCTAssertEqual(defaults.object(forKey: "ask.appleIntelligence") as? Bool, true)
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

    /// Ask's model call with a made-up model below the availability check, as the app's AskWriter uses it.
    func testTheSuggestionAsksTheModelOnceOnlyWhenOnAndReady() async {
        let long = String(repeating: "x", count: 500)
        for (on, availability, calls, reason) in [
            (true, AppleModelAvailability.available, 1, "ok"), (false, .available, 0, "off"),
            (true, .notReady, 0, "model_unavailable"), (true, .notEnabled, 0, "model_unavailable"),
            (true, .deviceNotEligible, 0, "model_unavailable"),
        ] {
            var prompts: [String] = []
            let got = await AskModelUse.suggestion(for: long, switchOn: on, availability: availability,
                                                   model: { prompts.append($0); return "late_caffeine" },
                                                   reason: { _ in "error" })
            XCTAssertEqual(prompts.count, calls, "\(on) \(availability)")
            XCTAssertEqual(got.reason, reason, "\(on) \(availability)")
            if calls == 1 {
                XCTAssertEqual(prompts.first?.count, 300)
                XCTAssertEqual(got.sorted, .query(.tag(.lateCaffeine)), "\(on) \(availability)")
            } else {
                XCTAssertNil(got.sorted)
            }
        }
        struct Boom: Error {}
        let failed = await AskModelUse.suggestion(for: "q", switchOn: true, availability: .available,
                                                  model: { _ in throw Boom() }, reason: { _ in "timeout" })
        XCTAssertNil(failed.sorted)
        XCTAssertEqual(failed.reason, "timeout")
    }

    /// Today's summary as the phone builds it: the plain note with the phone as author when today has a
    /// score, none when it hasn't.
    func testThePhonesSummaryCarriesThePlainNote() {
        func day(_ date: String, sleep: Int?) -> TodaySummary.Day {
            TodaySummary.Day(date: date, sleep: sleep, readiness: nil, activity: nil, calibrating: false,
                             steps: 1200, asleepMinutes: nil, sleepWindow: nil,
                             insights: .init(sleep: nil, readiness: nil, activity: nil))
        }
        let scored = TodaySummary.phone(day: "2026-12-20", midnight: "2026-12-20T00:00", lastSync: "2026-12-20T07:42",
                                        battery: 81, days: [day("2026-12-19", sleep: 70), day("2026-12-20", sleep: 82)],
                                        noteText: "Your ring's sleep record last night was 7h 10m.")
        XCTAssertTrue(scored.hasToday)
        XCTAssertEqual(scored.summary?.note?.text, "Your ring's sleep record last night was 7h 10m.")
        XCTAssertEqual(scored.summary?.note?.author, TodaySummary.Note.phoneAuthor)
        XCTAssertEqual(scored.summary?.note?.day, "2026-12-20")
        XCTAssertEqual(scored.summary?.generatedAt, "2026-12-20T07:42")
        XCTAssertEqual(scored.summary?.battery.label, "81%")
        let unscored = TodaySummary.phone(day: "2026-12-20", midnight: "2026-12-20T00:00", lastSync: nil, battery: nil,
                                          days: [day("2026-12-19", sleep: 70), day("2026-12-20", sleep: nil)],
                                          noteText: "Some words.")
        XCTAssertFalse(unscored.hasToday)
        XCTAssertNotNil(unscored.summary)
        XCTAssertNil(unscored.summary?.note)
        XCTAssertEqual(unscored.summary?.generatedAt, "2026-12-20T00:00")
        let nothing = TodaySummary.phone(day: "2026-12-20", midnight: "2026-12-20T00:00", lastSync: nil, battery: nil,
                                         days: [day("2026-12-20", sleep: nil)], noteText: "Some words.")
        XCTAssertNil(nothing.summary)
    }
}
