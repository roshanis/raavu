import Foundation
import XCTest
@testable import RingDiaryCore

/// The synthetic today.json written by tools/make_today_fixture.py (demo data, never a real ring).
private func fixture() throws -> Data {
    let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/today-demo.json")
    return try Data(contentsOf: url)
}

private let chicago = TimeZone(identifier: "America/Chicago")!

private func calendar(_ tz: TimeZone = chicago) -> Calendar {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = tz
    return c
}

private func at(_ text: String, _ tz: TimeZone = chicago) -> Date {
    WallClock.date(text, timeZone: tz)!
}

final class TodaySummaryTests: XCTestCase {
    func test_S1_rejectsOutOfRangeScoresEvenOnAnOlderDay() throws {
        var summary = try TodaySummary.decode(fixture())
        for key in [\TodaySummary.Day.sleep, \.readiness, \.activity] {
            for value in [-1, 101, Int.max] {
                summary.days[0][keyPath: key] = value
                XCTAssertThrowsError(try TodaySummary.decode(JSONEncoder().encode(summary)))
            }
            for value in [0, 100, nil] as [Int?] {
                summary.days[0][keyPath: key] = value
                XCTAssertEqual(try TodaySummary.decode(JSONEncoder().encode(summary)), summary)
            }
        }
    }

    func testDecodesWhatTheMacWrites() throws {
        let s = try TodaySummary.decode(fixture())
        XCTAssertEqual(s.schema, 1)
        XCTAssertEqual(s.day, "2026-11-13")
        XCTAssertEqual(s.generatedAt, "2026-11-13T09:00")
        XCTAssertEqual(s.days.count, 7)
        XCTAssertEqual(s.latest?.date, "2026-11-13")
        XCTAssertEqual(s.days.map(\.date), s.days.map(\.date).sorted())
        XCTAssertNil(s.note)
        XCTAssertEqual(s.battery.label, s.battery.percent.map { "\($0)%" })
        for d in s.days {
            for v in [d.sleep, d.readiness, d.activity].compactMap({ $0 }) {
                XCTAssertTrue((0...100).contains(v))
            }
            XCTAssertNotNil(d.insights.sleep)
        }
    }

    func testDecodesANoteAndEmptyDay() throws {
        let json = """
        {"schema": 1, "kind": "ring-diary-today", "generated_at": "2026-11-15T08:02", "day": "2026-11-15",
         "last_sync": null, "battery": {"percent": null, "label": "unknown"},
         "note": {"day": "2026-11-15", "text": "Your ring's sleep record last night was 7h 10m.",
                  "author": "claude", "newer_data": false},
         "days": [{"date": "2026-11-15", "sleep": null, "readiness": null, "activity": null,
                   "calibrating": true, "steps": null, "asleep_minutes": null, "sleep_window": null,
                   "insights": {"sleep": null, "readiness": null, "activity": null}}]}
        """
        let s = try TodaySummary.decode(Data(json.utf8))
        XCTAssertEqual(s.note?.writtenByClaude, true)
        XCTAssertEqual(Wording.noteAuthor(s.note!), "Written on your Mac")
        XCTAssertNil(s.latest?.sleep)
        XCTAssertNil(s.lastSync)
    }

    func testRefusesOtherFilesAndNewerFormats() {
        XCTAssertThrowsError(try TodaySummary.decode(Data("not json".utf8))) { e in
            guard case SummaryError.unreadable = e else { return XCTFail("\(e)") }
        }
        XCTAssertThrowsError(try TodaySummary.decode(Data(#"{"schema": 1}"#.utf8))) { e in
            XCTAssertEqual(e as? SummaryError, .notASummary)
        }
        XCTAssertThrowsError(try TodaySummary.decode(Data(#"{"schema": 2, "kind": "ring-diary-today"}"#.utf8))) { e in
            XCTAssertEqual(e as? SummaryError, .newerFormat(2))
        }
        XCTAssertThrowsError(try TodaySummary.decode(Data(#"{"schema": 1, "kind": "ring-diary-today"}"#.utf8))) { e in
            guard case SummaryError.unreadable = e else { return XCTFail("\(e)") }
        }
    }

    func testIgnoresFieldsANewerMacAdds() throws {
        var obj = try JSONSerialization.jsonObject(with: fixture()) as! [String: Any]
        obj["something_new"] = 1
        let s = try TodaySummary.decode(JSONSerialization.data(withJSONObject: obj))
        XCTAssertEqual(s.days.count, 7)
    }
}

final class WordingTests: XCTestCase {
    func testBands() {
        XCTAssertEqual(Wording.band(nil), .none)
        XCTAssertEqual(Wording.band(85), .good)
        XCTAssertEqual(Wording.band(84), .fair)
        XCTAssertEqual(Wording.band(70), .fair)
        XCTAssertEqual(Wording.band(69), .low)
    }

    func testNumbers() {
        XCTAssertEqual(Wording.duration(minutes: 430), gapped("7 h 10 m"))
        XCTAssertEqual(Wording.duration(minutes: 65), gapped("1 h 05 m"))
        XCTAssertNil(Wording.duration(minutes: nil))
        XCTAssertEqual(Wording.steps(0), "0")
        XCTAssertEqual(Wording.steps(999), "999")
        XCTAssertEqual(Wording.steps(1000), "1,000")
        XCTAssertEqual(Wording.steps(12899), "12,899")
        XCTAssertEqual(Wording.steps(1234567), "1,234,567")
    }

    func testShortDay() {
        let en = Locale(identifier: "en_US_POSIX")
        XCTAssertEqual(WallClock.shortDay("2026-11-13", locale: en), "Fri 13")
        XCTAssertEqual(WallClock.shortDay("2026-11-01", locale: en), "Sun 1")
        XCTAssertEqual(WallClock.shortDay("nonsense", locale: en), "nonsense")
    }

    func testClock() {
        XCTAssertEqual(WallClock.clock("2026-11-13T08:02"), "08:02")
        XCTAssertEqual(WallClock.clock("2026-11-13 08:02"), "08:02")
        XCTAssertNil(WallClock.clock("2026-11-13"))
        XCTAssertNil(WallClock.clock(nil))
    }

    func testNoMedicalWords() throws {
        let words = ["diagnos", "disease", "illness", "treat", "symptom", "medical advice", "doctor"]
        var texts = [Wording.notMedical.replacingOccurrences(of: "Not a medical device", with: "")]
        texts += Wording.Band.allValues.map(\.rawValue)
        texts += [Freshness.olderBy(days: 1).message!, Freshness.olderBy(days: 3).message!]
        texts += [AppExpiry.message(.expired)!]
        for t in texts {
            for w in words { XCTAssertFalse(t.lowercased().contains(w), "\(t) contains \(w)") }
        }
    }
}

extension Wording.Band {
    static var allValues: [Wording.Band] { [.good, .fair, .low, .none] }
}

final class FreshnessTests: XCTestCase {
    func testTodayAndOlder() throws {
        let s = try TodaySummary.decode(fixture())
        XCTAssertEqual(Freshness.of(s, now: at("2026-11-13T23:59"), calendar: calendar()), .today)
        XCTAssertEqual(Freshness.of(s, now: at("2026-11-14T00:01"), calendar: calendar()), .olderBy(days: 1))
        XCTAssertEqual(Freshness.of(s, now: at("2026-11-16T09:00"), calendar: calendar()), .olderBy(days: 3))
        XCTAssertTrue(Freshness.olderBy(days: 1).message!.contains("yesterday"))
        XCTAssertNil(Freshness.today.message)
    }

    func testAcrossTheClockChange() throws {
        var s = try TodaySummary.decode(fixture())
        s.day = "2026-11-01"   // the day the clocks went back in Chicago
        XCTAssertEqual(Freshness.of(s, now: at("2026-11-02T08:00"), calendar: calendar()), .olderBy(days: 1))
    }
}

final class AppExpiryTests: XCTestCase {
    /// A made-up profile: binary bytes around an XML property list, as in a signed file.
    private func profile(expiring text: String) -> Data {
        let plist = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0"><dict>
        <key>AppIDName</key><string>Example</string>
        <key>ExpirationDate</key><date>\(text)</date>
        </dict></plist>
        """
        var d = Data([0x30, 0x82, 0x01, 0x00, 0x06, 0x09])
        d.append(Data(plist.utf8))
        d.append(Data([0x00, 0xA0, 0x82, 0xFF]))
        return d
    }

    func testReadsTheExpirationDate() {
        let exp = AppExpiry.expirationDate(profile: profile(expiring: "2026-11-21T14:30:00Z"))
        XCTAssertEqual(exp, ISO8601DateFormatter().date(from: "2026-11-21T14:30:00Z"))
    }

    func testNoProfile() {
        XCTAssertNil(AppExpiry.expirationDate(profile: Data()))
        XCTAssertNil(AppExpiry.expirationDate(profile: Data("<?xml no end".utf8)))
        XCTAssertEqual(AppExpiry.status(expiration: nil), .noProfile)
        XCTAssertNil(AppExpiry.message(.noProfile))
    }

    func testStatusAndMessages() {
        let cal = calendar()
        let exp = at("2026-11-21T08:30")
        XCTAssertEqual(AppExpiry.status(expiration: exp, now: at("2026-11-15T09:00"), calendar: cal),
                       .worksUntil(exp, daysLeft: 6))
        XCTAssertEqual(AppExpiry.status(expiration: exp, now: at("2026-11-21T08:30"), calendar: cal), .expired)
        let en = Locale(identifier: "en_GB")
        let ok = AppExpiry.message(.worksUntil(exp, daysLeft: 6), calendar: cal, locale: en)!
        XCTAssertTrue(ok.hasPrefix("Works until "), ok)
        XCTAssertTrue(ok.contains("21") && ok.contains("08:30"), ok)   // the day and the time
        // Always the 24-hour clock, even where the locale prefers 12-hour times.
        let us = AppExpiry.message(.worksUntil(exp, daysLeft: 6), calendar: cal, locale: Locale(identifier: "en_US"))!
        XCTAssertTrue(us.contains("08:30") && !us.contains("AM"), us)
        let soon = AppExpiry.message(.worksUntil(exp, daysLeft: 1), calendar: cal, locale: en)!
        XCTAssertTrue(soon.hasPrefix("Stops opening after "), soon)
        XCTAssertTrue(soon.contains("08:30"), soon)
        let today = AppExpiry.message(.worksUntil(exp, daysLeft: 0), calendar: cal, locale: en)!
        XCTAssertTrue(today.hasPrefix("Stops opening after "), today)
        XCTAssertTrue(AppExpiry.message(.expired)!.contains("installing again"))
    }
}

final class NoteTextTests: XCTestCase {
    func testNoteAuthorLines() {
        func author(_ code: String) -> String {
            Wording.noteAuthor(TodaySummary.Note(day: "2026-11-19", text: "A note.", author: code, newerData: false))
        }
        XCTAssertEqual(author("claude"), "Written on your Mac")
        XCTAssertEqual(author("plain"), "Plain note from your Mac")
        XCTAssertEqual(author("something-newer"), "Plain note from your Mac")
        XCTAssertEqual(author(TodaySummary.Note.phoneAuthor), "From this phone")
        XCTAssertEqual(author(TodaySummary.Note.phoneClaudeAuthor), "Worded by Claude from this phone's facts")
        XCTAssertEqual(TodaySummary.Note.phoneClaudeAuthor, "phone-claude")
        XCTAssertFalse(TodaySummary.Note(day: "2026-11-19", text: "A note.", author: TodaySummary.Note.phoneClaudeAuthor,
                                         newerData: false).writtenByClaude)
        // No longer written since 0.6.0, still named for an older summary that has it.
        XCTAssertEqual(TodaySummary.Note.phoneAppleAuthor, "phone-apple")
        XCTAssertEqual(author(TodaySummary.Note.phoneAppleAuthor), "Worded on this phone by Apple Intelligence")
        XCTAssertEqual(author("phone-apple"), "Worded on this phone by Apple Intelligence")  // as stored by 0.5.x
        XCTAssertFalse(TodaySummary.Note(day: "2026-11-19", text: "A note.", author: TodaySummary.Note.phoneAppleAuthor,
                                         newerData: false).writtenByClaude)
    }

    /// The phone's own texts (spec 3.11), exactly.
    func testPhoneReasonTexts() {
        let texts: [String: String] = [
            "internal_error": "Something went wrong in this app's note code, so the plain note is shown.",
            "model_not_set": "This copy of the app has no note model set, so nothing was sent. Your Mac sets it when it installs the app.",
            "key_missing": "No key is saved on this iPhone, so nothing was sent.",
            "key_rejected": "Anthropic did not accept the key, so the plain note is shown. Paste a new key on the Ring tab, or switch the Claude note off.",
            "key_refused": "Anthropic refused this request for this key or account, so the plain note is shown. Check the account at platform.claude.com.",
            "key_needs_workspace": "This key can be used in more than one workspace. Make a new key at platform.claude.com, choose one workspace for it, and paste it on the Ring tab.",
            "credit_needed": "Your Anthropic credit has run out or needs attention, so the plain note is shown.",
            "model_unavailable": "Claude did not accept the note's model setting, so the plain note is shown. Your Mac can set a new one at the next install.",
            "usage_limit": "Anthropic's limit for this key was reached, so the plain note is shown.",
            "no_network": "This iPhone could not reach Claude, so the plain note is shown.",
            "interrupted": "The app left the screen while Claude was answering, so the plain note is shown.",
            "started": "The request did not finish, so the plain note is shown.",
            "recomputed": "The data for this day changed after Claude worded the note, so the plain note is shown.",
            "too_many_tests": "You have tried the test 5 times today. Try again tomorrow.",
        ]
        for (code, text) in texts { XCTAssertEqual(Wording.noteReason(code), text, code) }
    }

    /// The Mac's texts, kept where the code means the same on the phone (note_facts.py REASON_TEXT).
    func testKeptMacReasonTexts() {
        XCTAssertEqual(Wording.noteReason("none"), "Nothing was sent to Claude for this note.")
        XCTAssertEqual(Wording.noteReason("nothing_to_send"),
                       "Last night's sleep record was missing, under 3 hours or over 16 hours, so nothing was sent.")
        XCTAssertEqual(Wording.noteReason("body_signals"), "Today's note uses fixed wording, so nothing was sent.")
        XCTAssertEqual(Wording.noteReason("service_busy"), "Claude was busy, so the plain note is shown.")
        XCTAssertEqual(Wording.noteReason("timeout"), "Claude took too long, so the plain note is shown.")
        XCTAssertEqual(Wording.noteReason("empty_reply"), "Claude's reply was empty.")
        XCTAssertEqual(Wording.noteReason("odd_reply"), "Claude's reply could not be read.")
        XCTAssertEqual(Wording.noteReason("error_reply"), "Claude reported a problem.")
        XCTAssertEqual(Wording.noteReason("declined"), "Claude did not write a note that met the rules.")
        XCTAssertEqual(Wording.noteReason("check_words"),
                       "Claude's wording did not pass the safety check \"word list\", so the plain note is shown.")
        XCTAssertEqual(Wording.noteCheckNames.count, 14)
        // No text for a used reply or for a code this version does not know.
        XCTAssertNil(Wording.noteReason("ok"))
        XCTAssertNil(Wording.noteReason("a_newer_code"))
        // The Mac's own codes are not the phone's.
        XCTAssertNil(Wording.noteReason("logged_out"))
        XCTAssertNil(Wording.noteReason("not_installed"))
    }

    /// Every code the phone can record has a text.
    func testEveryPhoneCodeHasAText() {
        var codes = ["none", "nothing_to_send", "body_signals", "model_not_set", "key_missing", "started", "recomputed",
                     "too_many_tests", "internal_error"]
        codes += ["timeout", "no_network", "interrupted"]
        codes += ClaudeNote.statusReasons.values
        codes += ["key_needs_workspace", "credit_needed", "error_reply", "odd_reply", "declined", "empty_reply"]
        codes += Wording.noteCheckNames.keys
        for code in codes { XCTAssertNotNil(Wording.noteReason(code), code) }
    }

    func testActionableReasons() {
        let actionable = ["key_missing", "key_rejected", "key_refused", "key_needs_workspace", "credit_needed",
                          "model_unavailable", "model_not_set"]
        for code in actionable { XCTAssertTrue(Wording.noteReasonIsActionable(code), code) }
        for code in ["none", "ok", "timeout", "no_network", "usage_limit", "service_busy", "started", "recomputed",
                     "check_words", "interrupted", "internal_error", "nothing_to_send", "body_signals"] {
            XCTAssertFalse(Wording.noteReasonIsActionable(code), code)
        }
    }

    func testReasonTextsHaveNoEmDashAndNoMedicalWords() {
        let words = ["diagnos", "disease", "illness", "treat", "symptom", "medical", "doctor", "clinical",
                     "accura", "precise"]
        var texts = Array(Wording.noteReasonTexts.values)
        texts += Wording.noteCheckNames.keys.compactMap { Wording.noteReason($0) }
        texts.append("Worded by Claude from this phone's facts")
        XCTAssertEqual(texts.count, 23 + 14 + 1)
        for text in texts {
            XCTAssertFalse(text.contains("\u{2014}") || text.contains("\u{2013}"), text)
            let lower = " " + text.lowercased() + " "
            for w in words { XCTAssertFalse(lower.contains(w), "\(text) contains \(w)") }
            for w in [" he ", " she ", " his ", " her ", " him "] { XCTAssertFalse(lower.contains(w), "\(text): \(w)") }
        }
    }
}
