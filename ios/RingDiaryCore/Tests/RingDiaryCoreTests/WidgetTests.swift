// The home screen widget's rules (Widget.swift). Synthetic data only, fixed instants, and calendars in
// Europe/London, America/Los_Angeles, America/Chicago and UTC: never the system clock or the system time
// zone.
import Foundation
import XCTest
@testable import RingDiaryCore

private let london = TimeZone(identifier: "Europe/London")!
private let losAngeles = TimeZone(identifier: "America/Los_Angeles")!
private let chicago = TimeZone(identifier: "America/Chicago")!
private let utcZone = TimeZone(identifier: "UTC")!
private let en = Locale(identifier: "en_GB")

private func cal(_ tz: TimeZone) -> Calendar {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = tz
    return c
}

/// A wall-clock minute in `tz`, "2026-11-19T07:30".
private func at(_ text: String, _ tz: TimeZone = london) -> Date {
    WallClock.date(text, timeZone: tz)!
}

private func utc(_ text: String) -> Date {
    ISO8601DateFormatter().date(from: text)!
}

/// The synthetic widget.json of the design's example (made-up scores, never a real ring).
private func widgetFixture() throws -> Data {
    let primary = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/widget-demo.json")
    let url = TestPaths.resolve(primary: primary,
                                repoRelative: "ios/RingDiaryCore/Tests/RingDiaryCoreTests/Fixtures/widget-demo.json")
    return try Data(contentsOf: url)
}

private func row(_ date: String, _ readiness: Int?, _ sleep: Int?, calibrating: Bool = false, nights: Int? = nil,
                 night: Bool = true) -> WidgetSnapshot.Day {
    WidgetSnapshot.Day(date: date, readiness: readiness, sleep: sleep, calibrating: calibrating,
                       calibrationNights: nights, night: night)
}

private func snapshot(wake: Int = 450, ringChosen: Bool = true, lastSync: Date?, lastFullSync: Date?,
                      nightEnd: Date? = nil, appExpires: Date? = nil,
                      days: [WidgetSnapshot.Day]) -> WidgetSnapshot {
    WidgetSnapshot(writtenAt: lastSync ?? utc("2026-11-01T12:00:00Z"), ringChosen: ringChosen, wakeMinute: wake,
                   lastSync: lastSync, lastFullSync: lastFullSync, appExpires: appExpires, nightEnd: nightEnd,
                   days: days)
}

private func summaryDay(_ date: String, sleep: Int?, readiness: Int?, calibrating: Bool = false,
                        window: Bool = true) -> TodaySummary.Day {
    TodaySummary.Day(date: date, sleep: sleep, readiness: readiness, activity: 61, calibrating: calibrating,
                     steps: 4321, asleepMinutes: window ? 415 : nil,
                     sleepWindow: window ? ["\(date)T00:10", "\(date)T07:05"] : nil,
                     insights: TodaySummary.Insights(sleep: nil, readiness: nil, activity: nil))
}

private func summary(_ days: [TodaySummary.Day]) -> TodaySummary {
    TodaySummary(generatedAt: "2026-11-19T07:40", day: "2026-11-19", lastSync: nil,
                 battery: TodaySummary.Battery(percent: nil, label: "unknown"), note: nil, days: days)
}

private func make(_ s: TodaySummary?, nights: Int? = nil, nightEnd: Date? = nil, read: Bool = true,
                  previous: WidgetSnapshot? = nil, wake: Int = 450, ringChosen: Bool = true, lastSync: Date? = nil,
                  lastFullSync: Date? = nil, appExpires: Date? = nil, now: Date,
                  tz: TimeZone = london) -> WidgetSnapshot {
    WidgetSnapshot.make(summary: s, todayReadinessNights: nights, nightEnd: nightEnd, read: read,
                        ringChosen: ringChosen, wakeMinute: wake, lastSync: lastSync, lastFullSync: lastFullSync,
                        appExpires: appExpires, previous: previous, now: now, calendar: cal(tz))
}

private func state(_ s: WidgetSnapshot?, _ t: Date, _ tz: TimeZone = london) -> WidgetState {
    WidgetDisplay.state(s, at: t, calendar: cal(tz))
}

private func scores(_ state: WidgetState, file: StaticString = #filePath, line: UInt = #line) -> WidgetScores? {
    guard case .scores(let s) = state else {
        XCTFail("not scores: \(state)", file: file, line: line)
        return nil
    }
    return s
}

private func label(_ state: WidgetState) -> WidgetScores.Label? {
    if case .scores(let s) = state { return s.label }
    return nil
}

/// `now` first, then the boundaries: after `now`, sorted, each once, none after 26 hours, and each at least
/// 5 minutes after the boundary before it. The first boundary may come any time after `now`.
private func checkEntries(_ dates: [Date], now: Date, file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertEqual(dates.first, now, file: file, line: line)
    XCTAssertEqual(dates, dates.sorted(), file: file, line: line)
    XCTAssertEqual(Set(dates).count, dates.count, file: file, line: line)
    let boundaries = dates.dropFirst()
    XCTAssertTrue(boundaries.allSatisfy { $0 > now }, file: file, line: line)
    for (a, b) in zip(boundaries, boundaries.dropFirst()) {
        XCTAssertGreaterThanOrEqual(b.timeIntervalSince(a), 5 * 60, file: file, line: line)
    }
    XCTAssertTrue(dates.allSatisfy { $0 <= now.addingTimeInterval(26 * 3600) }, file: file, line: line)
}

final class WidgetSnapshotTests: XCTestCase {
    func testFixtureDecodesAndEncodesToTheSameBytes() throws {
        let data = try widgetFixture()
        let s = try WidgetSnapshot.decode(data)
        XCTAssertEqual(s.schema, 1)
        XCTAssertEqual(s.kind, "ring-diary-widget")
        XCTAssertEqual(s.writtenAt, utc("2026-11-19T07:33:40Z"))
        XCTAssertEqual(s.lastSync, utc("2026-11-19T07:31:12Z"))
        XCTAssertEqual(s.lastFullSync, utc("2026-11-19T07:31:12Z"))
        XCTAssertEqual(s.nightEnd, utc("2026-11-19T07:05:00Z"))
        XCTAssertEqual(s.appExpires, utc("2026-11-24T19:05:00Z"))
        XCTAssertEqual(s.wakeMinute, 450)
        XCTAssertTrue(s.ringChosen)
        XCTAssertEqual(s.days, [row("2026-11-18", 81, 77), row("2026-11-19", 86, 90, calibrating: true, nights: 2)])
        // Sorted keys and ISO 8601 dates, byte for byte.
        XCTAssertEqual(String(decoding: try s.encoded(), as: UTF8.self), String(decoding: data, as: UTF8.self))
        XCTAssertEqual(try s.encoded(), data)
        // A nil value is left out, and the file reads back the same.
        var bare = s
        bare.lastSync = nil
        bare.appExpires = nil
        let text = String(decoding: try bare.encoded(), as: UTF8.self)
        XCTAssertFalse(text.contains("\"last_sync\""), text)
        XCTAssertFalse(text.contains("\"app_expires\""), text)
        XCTAssertEqual(try WidgetSnapshot.decode(bare.encoded()), bare)
    }

    func testExampleEncodesToTheFixture() throws {
        let now = utc("2026-11-19T07:33:40Z")
        XCTAssertEqual(try WidgetSnapshot.example(now: now, calendar: cal(london)).encoded(), try widgetFixture())
        // Moved to now's day, at the same wall-clock times in the calendar's zone (Los Angeles is UTC-8 in
        // January).
        let la = WidgetSnapshot.example(now: at("2027-01-05T12:00", losAngeles), calendar: cal(losAngeles))
        XCTAssertEqual(la.days.map(\.date), ["2027-01-04", "2027-01-05"])
        XCTAssertEqual(la.lastSync, utc("2027-01-05T15:31:12Z"))
        XCTAssertEqual(la.lastFullSync, utc("2027-01-05T15:31:12Z"))
        XCTAssertEqual(la.nightEnd, utc("2027-01-05T15:05:00Z"))
        XCTAssertEqual(la.appExpires, utc("2027-01-11T03:05:00Z"))
        XCTAssertEqual(la.writtenAt, at("2027-01-05T12:00", losAngeles))
        // At its own instant the example shows today's made-up scores.
        let shown = scores(state(WidgetSnapshot.example(now: now, calendar: cal(london)), now))
        XCTAssertEqual(shown?.label, .today)
        XCTAssertEqual(shown?.readiness, 86)
        XCTAssertEqual(shown?.sleep, 90)
    }

    func testDecodeRefusesOtherKindNewerSchemaAndJunk() throws {
        func refused(_ text: String) -> WidgetSnapshotError? {
            do {
                _ = try WidgetSnapshot.decode(Data(text.utf8))
                return nil
            } catch {
                return error as? WidgetSnapshotError
            }
        }
        XCTAssertEqual(refused(#"{"schema": 1, "kind": "ring-diary-today"}"#), .notASnapshot)
        XCTAssertEqual(refused(#"{"schema": 1}"#), .notASnapshot)
        XCTAssertEqual(refused(#"{"kind": "ring-diary-widget"}"#), .notASnapshot)
        XCTAssertEqual(refused(#"{"schema": 2, "kind": "ring-diary-widget"}"#), .newerFormat(2))
        XCTAssertEqual(refused("not json"), .unreadable)
        XCTAssertEqual(refused(""), .unreadable)
        XCTAssertEqual(refused(#"{"schema": 1, "kind": "ring-diary-widget"}"#), .unreadable)
        let fixture = String(decoding: try widgetFixture(), as: UTF8.self)
        XCTAssertEqual(refused(fixture.replacingOccurrences(of: #""wake_minute":450"#, with: #""wake_minute":"450""#)),
                       .unreadable)
        XCTAssertEqual(refused(fixture.replacingOccurrences(of: "07:33:40Z", with: "07:33")), .unreadable)
        // A key a newer app adds is ignored.
        let newer = fixture.replacingOccurrences(of: #""kind":"#, with: #""extra":1,"kind":"#)
        XCTAssertNil(refused(newer))
        XCTAssertEqual(try WidgetSnapshot.decode(Data(newer.utf8)), try WidgetSnapshot.decode(widgetFixture()))
    }

    func testMakeKeepsOnlyTodayAndYesterday() {
        // Seven days, written newest first: only yesterday and today are kept, oldest first.
        let week = (13...19).map { d in
            summaryDay("2026-11-\(d)", sleep: 60 + d, readiness: 70 + d, window: d != 18)
        }
        let now = at("2026-11-19T07:40")
        let w = make(summary(week.reversed()), nightEnd: at("2026-11-19T07:05"), wake: 420,
                     lastSync: at("2026-11-19T07:35"), lastFullSync: at("2026-11-19T07:35"),
                     appExpires: at("2026-11-24T19:05"), now: now)
        XCTAssertEqual(w.days, [row("2026-11-18", 88, 78, night: false), row("2026-11-19", 89, 79)])
        XCTAssertEqual(w.nightEnd, at("2026-11-19T07:05"))
        XCTAssertEqual(w.lastSync, at("2026-11-19T07:35"))
        XCTAssertEqual(w.lastFullSync, at("2026-11-19T07:35"))
        XCTAssertEqual(w.appExpires, at("2026-11-24T19:05"))
        XCTAssertEqual(w.wakeMinute, 420)
        XCTAssertTrue(w.ringChosen)
        XCTAssertEqual(w.writtenAt, now)
        XCTAssertEqual(w.schema, 1)
        XCTAssertEqual(w.kind, "ring-diary-widget")
        // The days are those of the calendar's zone: 07:00 UTC on 19 Nov is 23:00 on 18 Nov in Los Angeles.
        let la = make(summary(week), now: utc("2026-11-19T07:00:00Z"), tz: losAngeles)
        XCTAssertEqual(la.days.map(\.date), ["2026-11-17", "2026-11-18"])
        // Only yesterday in the summary: one row.
        let one = make(summary(Array(week.prefix(6))), now: now)
        XCTAssertEqual(one.days.map(\.date), ["2026-11-18"])
    }

    func testMakeKeepsPreviousDaysWhenNoReadWorked() {
        let previous = WidgetSnapshot.example(now: utc("2026-11-19T07:33:40Z"), calendar: cal(london))
        let now = at("2026-11-19T10:05")
        let w = make(nil, nightEnd: at("2026-11-19T09:00"), read: false, previous: previous, wake: 390,
                     ringChosen: false, lastSync: at("2026-11-19T10:00"), lastFullSync: at("2026-11-19T07:31"),
                     appExpires: at("2026-11-26T09:15"), now: now)
        XCTAssertEqual(w.days, previous.days)
        XCTAssertEqual(w.nightEnd, previous.nightEnd)
        XCTAssertEqual(w.wakeMinute, 390)
        XCTAssertFalse(w.ringChosen)
        XCTAssertEqual(w.lastSync, at("2026-11-19T10:00"))
        // The sync facts are the ones passed in, never the previous file's (07:31:12, and 19:05 on 24 Nov).
        XCTAssertEqual(w.lastFullSync, at("2026-11-19T07:31"))
        XCTAssertNotEqual(w.lastFullSync, previous.lastFullSync)
        XCTAssertEqual(w.appExpires, at("2026-11-26T09:15"))
        XCTAssertNotEqual(w.appExpires, previous.appExpires)
        XCTAssertEqual(w.writtenAt, now)
        // Even with a summary at hand, no read means the previous days.
        let withSummary = make(summary([summaryDay("2026-11-19", sleep: 10, readiness: 10)]), read: false,
                               previous: previous, now: now)
        XCTAssertEqual(withSummary.days, previous.days)
        // No read and no previous file: no days, no night end.
        let fresh = make(summary([summaryDay("2026-11-19", sleep: 10, readiness: 10)]),
                         nightEnd: at("2026-11-19T07:05"), read: false, now: now)
        XCTAssertEqual(fresh.days, [])
        XCTAssertNil(fresh.nightEnd)
        // A read that worked with no summary: the phone has nothing.
        let empty = make(nil, nightEnd: nil, read: true, previous: previous, now: now)
        XCTAssertEqual(empty.days, [])
        XCTAssertNil(empty.nightEnd)
    }

    func testMakeSetsCalibrationNightsOnlyOnTodayWhileCalibrating() {
        let now = at("2026-11-19T08:00")
        let both = summary([summaryDay("2026-11-18", sleep: 70, readiness: 72, calibrating: true),
                            summaryDay("2026-11-19", sleep: 71, readiness: 73, calibrating: true)])
        XCTAssertEqual(make(both, nights: 2, now: now).days.map(\.calibrationNights), [nil, 2])
        XCTAssertEqual(make(both, nights: 0, now: now).days.map(\.calibrationNights), [nil, 0])
        XCTAssertEqual(make(both, nights: 3, now: now).days.map(\.calibrationNights), [nil, 3])
        XCTAssertEqual(make(both, nights: 5, now: now).days.map(\.calibrationNights), [nil, 3])
        XCTAssertEqual(make(both, nights: -1, now: now).days.map(\.calibrationNights), [nil, 0])
        XCTAssertEqual(make(both, nights: nil, now: now).days.map(\.calibrationNights), [nil, nil])
        XCTAssertEqual(make(both, nights: 2, now: now).days.map(\.calibrating), [true, true])
        let calibrated = summary([summaryDay("2026-11-18", sleep: 70, readiness: 72, calibrating: true),
                                  summaryDay("2026-11-19", sleep: 71, readiness: 73)])
        XCTAssertEqual(make(calibrated, nights: 2, now: now).days.map(\.calibrationNights), [nil, nil])
    }

    func testSameContentIgnoresWrittenAt() throws {
        let a = WidgetSnapshot.example(now: utc("2026-11-19T07:33:40Z"), calendar: cal(london))
        var b = a
        b.writtenAt = a.writtenAt.addingTimeInterval(3600)
        XCTAssertTrue(a.sameContent(as: b))
        XCTAssertTrue(b.sameContent(as: a))
        XCTAssertNotEqual(a, b)
        let changes: [(inout WidgetSnapshot) -> Void] = [
            { $0.schema = 0 }, { $0.kind = "other" }, { $0.ringChosen = false }, { $0.wakeMinute = 390 },
            { $0.lastSync = nil }, { $0.lastFullSync = $0.lastFullSync?.addingTimeInterval(1) },
            { $0.appExpires = nil }, { $0.nightEnd = nil }, { $0.days.removeLast() },
            { $0.days[1].date = "2026-11-20" }, { $0.days[1].readiness = 85 }, { $0.days[1].sleep = nil },
            { $0.days[1].calibrating = false }, { $0.days[1].calibrationNights = 3 }, { $0.days[0].night = false },
        ]
        for (i, change) in changes.enumerated() {
            var c = a
            change(&c)
            XCTAssertFalse(a.sameContent(as: c), "change \(i)")
        }
        // Made from times with fractions of a second, a snapshot holds what its file holds, so the file read
        // back is the same content and nothing would be written again.
        let fresh = make(summary([summaryDay("2026-11-19", sleep: 80, readiness: 81)]),
                         nightEnd: utc("2026-11-19T07:05:00Z").addingTimeInterval(0.9),
                         lastSync: utc("2026-11-19T07:31:12Z").addingTimeInterval(0.75),
                         lastFullSync: utc("2026-11-19T07:31:12Z").addingTimeInterval(0.25),
                         appExpires: utc("2026-11-24T19:05:00Z").addingTimeInterval(0.5),
                         now: utc("2026-11-19T07:33:40Z").addingTimeInterval(0.6))
        XCTAssertEqual(fresh.lastSync, utc("2026-11-19T07:31:12Z"))
        let back = try WidgetSnapshot.decode(fresh.encoded())
        XCTAssertEqual(back, fresh)
        XCTAssertTrue(back.sameContent(as: fresh))
    }
}

final class WidgetDisplayTests: XCTestCase {
    func testNightInByFullPullAfterNightEnd() {
        let s = snapshot(lastSync: at("2026-11-19T06:10"), lastFullSync: at("2026-11-19T06:10"),
                         nightEnd: at("2026-11-19T05:45"), days: [row("2026-11-18", 81, 77), row("2026-11-19", 86, 90)])
        let t = at("2026-11-19T06:20")
        XCTAssertEqual(state(s, t), .scores(WidgetScores(label: .today, day: "2026-11-19", readiness: 86, sleep: 90,
                                                         calibrating: false, calibrationNights: nil, night: true,
                                                         syncedClock: "06:10", wakeClock: "07:30")))
        XCTAssertTrue(AutoSyncPolicy.forWake(450, calendar: cal(london))
            .lastNightSynced(PhoneSyncLog(lastFullSync: s.lastFullSync), now: t, nightEnd: s.nightEnd))
        // Without the night's end the same pull, before the wake time, does not count: yesterday's scores.
        var noEnd = s
        noEnd.nightEnd = nil
        XCTAssertEqual(scores(state(noEnd, t))?.label, .yesterday)
        // Nor does a night that ended after the pull.
        var later = s
        later.nightEnd = at("2026-11-19T06:15")
        XCTAssertEqual(scores(state(later, t))?.label, .yesterday)
    }

    func testNightStoredByIncompletePullDoesNotCount() {
        // A night is stored for today, but the last complete full pull was yesterday.
        let s = snapshot(lastSync: at("2026-11-19T06:00"), lastFullSync: at("2026-11-18T07:35"),
                         nightEnd: at("2026-11-19T05:45"), days: [row("2026-11-18", 81, 77), row("2026-11-19", 86, 90)])
        let before = scores(state(s, at("2026-11-19T06:30")))
        XCTAssertEqual(before?.label, .yesterday)
        XCTAssertEqual(before?.readiness, 81)
        XCTAssertEqual(before?.sleep, 77)
        XCTAssertEqual(before?.day, "2026-11-18")
        let after = state(s, at("2026-11-19T07:45"))
        XCTAssertEqual(after, .notInYet)
        XCTAssertEqual(WidgetWording.lines(after, locale: en), ["Last night isn't in yet", "Tap to load it"])
    }

    func testNightInByFullPullAfterWake() {
        let s = snapshot(lastSync: at("2026-11-19T07:31"), lastFullSync: at("2026-11-19T07:31"),
                         days: [row("2026-11-18", 81, 77), row("2026-11-19", 72, nil, night: false)])
        let shown = state(s, at("2026-11-19T07:40"))
        let today = scores(shown)
        XCTAssertEqual(today?.label, .today)
        XCTAssertEqual(today?.readiness, 72)
        XCTAssertNil(today?.sleep)
        XCTAssertEqual(today?.night, false)
        XCTAssertEqual(WidgetWording.footer(shown, nil, calendar: cal(london), locale: en), "No sleep recorded")
        // A pull a minute before the wake time is not the morning's.
        var early = s
        early.lastFullSync = at("2026-11-19T07:29")
        early.lastSync = at("2026-11-19T07:29")
        XCTAssertEqual(state(early, at("2026-11-19T07:40")), .notInYet)
        // No row for today at all: today's state with both scores empty.
        var noRow = s
        noRow.days.removeLast()
        let empty = scores(state(noRow, at("2026-11-19T07:40")))
        XCTAssertEqual(empty?.label, .today)
        XCTAssertEqual(empty?.day, "2026-11-19")
        XCTAssertNil(empty?.readiness)
        XCTAssertNil(empty?.sleep)
    }

    func testWidgetAgreesWithTheAppsRule() {
        let times = ["2026-11-19T00:30", "2026-11-19T01:05", "2026-11-19T05:50", "2026-11-19T06:20",
                     "2026-11-19T07:29", "2026-11-19T07:30", "2026-11-19T09:00", "2026-11-19T23:59",
                     "2026-11-20T00:10", "2026-11-20T07:31"]
        let pulls: [String?] = [nil, "2026-11-18T07:40", "2026-11-19T00:58", "2026-11-19T05:00", "2026-11-19T06:10",
                                "2026-11-19T07:29", "2026-11-19T07:30", "2026-11-19T08:00"]
        let ends: [String?] = [nil, "2026-11-18T06:50", "2026-11-19T00:55", "2026-11-19T05:45", "2026-11-19T07:45"]
        // The last sync, on its own: the same as the full pull, none, yesterday evening, or after the wake time.
        let syncs: [String?] = ["pull", nil, "2026-11-18T21:00", "2026-11-19T07:40"]
        var seen = Set<Bool>()
        var checked = 0
        for tz in [london, losAngeles] {
            let policy = AutoSyncPolicy.forWake(450, calendar: cal(tz))
            for t in times {
                for pull in pulls {
                    for end in ends {
                        for sync in syncs {
                            let full = pull.map { at($0, tz) }
                            let last = sync == "pull" ? full : sync.map { at($0, tz) }
                            let s = snapshot(lastSync: last, lastFullSync: full, nightEnd: end.map { at($0, tz) },
                                             days: [row("2026-11-18", nil, nil), row("2026-11-19", 70, 80)])
                            let now = at(t, tz)
                            let rule = policy.lastNightSynced(PhoneSyncLog(lastFullSync: full), now: now,
                                                              nightEnd: s.nightEnd)
                            seen.insert(rule)
                            checked += 1
                            XCTAssertEqual(label(state(s, now, tz)) == .today, rule,
                                           "\(tz.identifier) t \(t) pull \(pull ?? "none") end \(end ?? "none") "
                                           + "sync \(sync ?? "none")")
                        }
                    }
                }
            }
        }
        XCTAssertEqual(seen, [true, false])
        XCTAssertEqual(checked, 2 * 10 * 8 * 5 * 4)
    }

    func testSyncInTheNightShowsTodayLikeTheApp() {
        // Sync now at 01:00 ran a full pull that stored a night ending at 00:55.
        let night = snapshot(lastSync: at("2026-11-19T01:00"), lastFullSync: at("2026-11-19T01:00"),
                             nightEnd: at("2026-11-19T00:55"), days: [row("2026-11-18", 81, 77), row("2026-11-19", 64, 41)])
        let shown = state(night, at("2026-11-19T01:05"))
        let today = scores(shown)
        XCTAssertEqual(today?.label, .today)
        XCTAssertEqual(today?.day, "2026-11-19")
        XCTAssertEqual(today?.readiness, 64)
        XCTAssertEqual(today?.sleep, 41)
        XCTAssertEqual(WidgetWording.spoken(shown, nil, calendar: cal(london), locale: en),
                       "Raavu. Today. Readiness 64, low. Sleep 41, low. Synced 01:00.")
        // The morning's full pull reads the night again, and the snapshot it writes replaces the night's.
        let morning = snapshot(lastSync: at("2026-11-19T07:35"), lastFullSync: at("2026-11-19T07:35"),
                               nightEnd: at("2026-11-19T07:05"),
                               days: [row("2026-11-18", 81, 77), row("2026-11-19", 86, 90)])
        let later = scores(state(morning, at("2026-11-19T07:40")))
        XCTAssertEqual(later?.label, .today)
        XCTAssertEqual(later?.readiness, 86)
        XCTAssertEqual(later?.sleep, 90)
        XCTAssertEqual(later?.syncedClock, "07:35")
        // A night-time pull that stored no night for today still shows yesterday.
        var none = night
        none.nightEnd = nil
        XCTAssertEqual(scores(state(none, at("2026-11-19T01:05")))?.label, .yesterday)
    }

    func testBeforeAndAfterTheWakeTime() {
        let s = snapshot(wake: 450, lastSync: at("2026-11-18T21:00"), lastFullSync: at("2026-11-18T07:35"),
                         nightEnd: at("2026-11-18T06:50"),
                         days: [row("2026-11-18", 81, 77), row("2026-11-19", 70, nil, night: false)])
        let early = state(s, at("2026-11-19T06:59"))
        let yesterday = scores(early)
        XCTAssertEqual(yesterday?.label, .yesterday)
        XCTAssertEqual(yesterday?.day, "2026-11-18")
        XCTAssertEqual(yesterday?.readiness, 81)
        XCTAssertEqual(yesterday?.sleep, 77)
        XCTAssertEqual(WidgetWording.footer(early, nil, calendar: cal(london), locale: en),
                       "Last night syncs after 07:30")
        XCTAssertEqual(WidgetShare.openURL(day: yesterday?.day).absoluteString, "raavu://today?day=2026-11-18")
        XCTAssertEqual(scores(state(s, at("2026-11-19T07:29")))?.label, .yesterday)
        XCTAssertEqual(state(s, at("2026-11-19T07:30")), .notInYet)
        XCTAssertEqual(state(s, at("2026-11-19T12:00")), .notInYet)
    }

    func testYesterdayStillCalibratingBeforeTheWakeTime() {
        let s = snapshot(lastSync: at("2026-11-18T21:00"), lastFullSync: at("2026-11-18T07:35"),
                         days: [row("2026-11-18", 81, 77, calibrating: true)])
        let shown = state(s, at("2026-11-19T06:00"))
        let yesterday = scores(shown)
        XCTAssertEqual(yesterday?.label, .yesterday)
        XCTAssertEqual(yesterday?.calibrating, true)
        XCTAssertEqual(yesterday?.readiness, 81)
        XCTAssertEqual(yesterday?.sleep, 77)
        let spoken = WidgetWording.spoken(shown, nil, calendar: cal(london), locale: en)
        XCTAssertTrue(spoken.contains("Readiness 81, fair, calibrating: a rough estimate."), spoken)
        XCTAssertEqual(spoken, "Raavu. Yesterday. Readiness 81, fair, calibrating: a rough estimate. "
                       + "Sleep 77, fair. Last night syncs after 07:30.")
    }

    func testAWakeTimeOutsideTheChoicesFallsBackTo0730() {
        // 20:00 is not one of the wake times the Ring tab offers: the policy's 07:30 is used, as the app does.
        let s = snapshot(wake: 1200, lastSync: at("2026-11-18T21:00"), lastFullSync: at("2026-11-18T07:35"),
                         days: [row("2026-11-18", 81, 77)])
        let early = scores(state(s, at("2026-11-19T06:00")))
        XCTAssertEqual(early?.label, .yesterday)
        XCTAssertEqual(early?.wakeClock, "07:30")
        XCTAssertEqual(state(s, at("2026-11-19T08:00")), .notInYet)
        var empty = s
        empty.days = []
        XCTAssertEqual(state(empty, at("2026-11-19T06:00")), .waitingForMorning(wakeClock: "07:30"))
        XCTAssertEqual(WidgetDisplay.entryDates(s, now: at("2026-11-19T06:00"), calendar: cal(london)),
                       [at("2026-11-19T06:00"), at("2026-11-19T07:30"), at("2026-11-20T00:00"),
                        at("2026-11-20T07:30")])
    }

    func testAnEarlierWakeTimeOf0630() {
        for tz in [london, losAngeles] {
            let s = snapshot(wake: 390, lastSync: at("2026-11-18T21:00", tz), lastFullSync: at("2026-11-18T06:35", tz),
                             days: [row("2026-11-18", 81, 77)])
            let early = scores(state(s, at("2026-11-19T06:29", tz), tz))
            XCTAssertEqual(early?.label, .yesterday)
            XCTAssertEqual(early?.wakeClock, "06:30")
            XCTAssertEqual(state(s, at("2026-11-19T06:30", tz), tz), .notInYet)
            XCTAssertEqual(state(s, at("2026-11-19T07:29", tz), tz), .notInYet)
            // A morning pull at 06:31 counts; on a 07:30 phone it would not.
            var pulled = s
            pulled.lastFullSync = at("2026-11-19T06:31", tz)
            pulled.lastSync = pulled.lastFullSync
            XCTAssertEqual(label(state(pulled, at("2026-11-19T06:40", tz), tz)), .today)
            pulled.wakeMinute = 450
            XCTAssertEqual(label(state(pulled, at("2026-11-19T06:40", tz), tz)), .yesterday)
        }
    }

    func testNightOpenWritesActivityOnlyReadinessButYesterdayStays() {
        // Opening the app at 00:30 writes today's row: a Readiness from activity balance only, no night.
        let now = at("2026-11-19T00:30")
        let s = make(summary([summaryDay("2026-11-18", sleep: 77, readiness: 81),
                              summaryDay("2026-11-19", sleep: nil, readiness: 58, window: false)]),
                     lastSync: at("2026-11-18T21:00"), lastFullSync: at("2026-11-18T07:35"), now: now)
        XCTAssertEqual(s.days.last, row("2026-11-19", 58, nil, night: false))
        let shown = scores(state(s, now))
        XCTAssertEqual(shown?.label, .yesterday)
        XCTAssertEqual(shown?.readiness, 81)
        XCTAssertEqual(shown?.sleep, 77)
    }

    func testWaitingForMorningWhenYesterdayHasNoScores() {
        let s = snapshot(lastSync: at("2026-11-18T22:00"), lastFullSync: at("2026-11-18T07:35"),
                         days: [row("2026-11-18", nil, nil, night: false)])
        let shown = state(s, at("2026-11-19T06:00"))
        XCTAssertEqual(shown, .waitingForMorning(wakeClock: "07:30"))
        XCTAssertEqual(WidgetWording.lines(shown, locale: en), ["Last night syncs after 07:30"])
        XCTAssertEqual(WidgetWording.spoken(shown, nil, calendar: cal(london), locale: en),
                       "Raavu. Last night syncs after 07:30.")
        // No row for yesterday at all: the same.
        var noRows = s
        noRows.days = []
        XCTAssertEqual(state(noRows, at("2026-11-19T06:00")), .waitingForMorning(wakeClock: "07:30"))
        // A sync earlier today, before the wake time, too.
        var tonight = s
        tonight.lastSync = at("2026-11-19T00:20")
        XCTAssertEqual(state(tonight, at("2026-11-19T06:00")), .waitingForMorning(wakeClock: "07:30"))
    }

    func testStaleAfterADayWithoutSync() {
        let s = snapshot(lastSync: at("2026-11-16T08:00"), lastFullSync: at("2026-11-16T08:00"),
                         days: [row("2026-11-15", 80, 70), row("2026-11-16", 86, 90)])
        // The day as the app's day picker writes it, in the locale's order and punctuation ("Mon 16 Nov",
        // "Mon, 16 Nov").
        let day = DashboardWording.longDay("2026-11-16", locale: en)
        XCTAssertTrue(day.contains("Mon") && day.contains("16") && day.contains("Nov"), day)
        for t in ["2026-11-18T06:00", "2026-11-18T10:00", "2026-11-21T09:00"] {
            let shown = state(s, at(t))
            XCTAssertEqual(shown, .stale(sinceDay: "2026-11-16"), t)
            XCTAssertEqual(WidgetWording.lines(shown, locale: en),
                           ["Not synced since " + day, "Open Raavu with your ring nearby"])
            XCTAssertNil(WidgetWording.footer(shown, nil, calendar: cal(london), locale: en))
            XCTAssertNil(WidgetWording.smallHeader(shown, nil))
            XCTAssertEqual(WidgetWording.spoken(shown, nil, calendar: cal(london), locale: en),
                           "Raavu. Not synced since \(day). Open Raavu with your ring nearby.")
        }
        // A sync yesterday is not stale yet.
        XCTAssertEqual(scores(state(s, at("2026-11-17T06:00")))?.label, .yesterday)
        XCTAssertEqual(state(s, at("2026-11-17T10:00")), .notInYet)
    }

    func testNoRingAndOpenApp() {
        let now = utc("2026-11-19T07:33:40Z")
        let example = WidgetSnapshot.example(now: now, calendar: cal(london))
        XCTAssertEqual(state(nil, now), .openApp)
        XCTAssertEqual(WidgetWording.lines(.openApp, locale: en), ["Open Raavu to show your scores here"])
        XCTAssertEqual(WidgetWording.spoken(.openApp, nil, calendar: cal(london), locale: en),
                       "Raavu. Open Raavu to show your scores here.")
        var otherKind = example
        otherKind.kind = "ring-diary-today"
        XCTAssertEqual(state(otherKind, now), .openApp)
        var newer = example
        newer.schema = 2
        XCTAssertEqual(state(newer, now), .openApp)
        // No ring chosen, whatever the days hold.
        var noRing = example
        noRing.ringChosen = false
        XCTAssertEqual(state(noRing, now), .noRing)
        XCTAssertEqual(WidgetWording.lines(.noRing, locale: en), ["Scores appear here once this phone syncs your ring"])
        // No sync and no days.
        var nothing = example
        nothing.lastSync = nil
        nothing.lastFullSync = nil
        nothing.days = []
        XCTAssertEqual(state(nothing, now), .noRing)
        // Days but never a sync on this phone: yesterday's scores before the wake time, then no stale day to
        // name, so "No ring".
        var neverSynced = example
        neverSynced.lastSync = nil
        neverSynced.lastFullSync = nil
        XCTAssertEqual(scores(state(neverSynced, at("2026-11-19T06:00")))?.label, .yesterday)
        XCTAssertEqual(state(neverSynced, at("2026-11-19T10:00")), .noRing)
    }

    func testTravelWestKeepsNewestAsToday() {
        // Written in London on the morning of 19 Nov, drawn in Los Angeles where it is still 18 Nov.
        let s = snapshot(lastSync: utc("2026-11-19T07:35:00Z"), lastFullSync: utc("2026-11-19T07:35:00Z"),
                         nightEnd: utc("2026-11-19T07:05:00Z"),
                         days: [row("2026-11-18", 81, 77), row("2026-11-19", 86, 90)])
        let t = utc("2026-11-19T07:50:00Z")   // 23:50 on 18 Nov in Los Angeles
        let shown = scores(state(s, t, losAngeles))
        XCTAssertEqual(shown?.label, .today)
        XCTAssertEqual(shown?.day, "2026-11-19")
        XCTAssertEqual(shown?.readiness, 86)
        XCTAssertEqual(shown?.sleep, 90)
        XCTAssertEqual(shown?.syncedClock, "23:35")
    }

    func testEntryDatesAcrossSpringForward() {
        // London, 28 Mar 2027: clocks go forward at 01:00 GMT, so 07:30 that day is 06:30 UTC.
        let c = cal(london)
        let evening = utc("2027-03-27T20:00:00Z")
        let a = WidgetDisplay.entryDates(nil, now: evening, calendar: c)
        XCTAssertEqual(a, [evening, utc("2027-03-28T00:00:00Z"), utc("2027-03-28T06:30:00Z")])
        checkEntries(a, now: evening)
        // Just after that midnight: the day is 23 hours long, so the next midnight is at 23:00 UTC.
        let night = utc("2027-03-28T00:30:00Z")
        let b = WidgetDisplay.entryDates(nil, now: night, calendar: c)
        XCTAssertEqual(b, [night, utc("2027-03-28T06:30:00Z"), utc("2027-03-28T23:00:00Z")])
        checkEntries(b, now: night)
        // The wake time from the snapshot.
        let s = snapshot(wake: 390, lastSync: evening, lastFullSync: nil, days: [])
        XCTAssertEqual(WidgetDisplay.entryDates(s, now: evening, calendar: c),
                       [evening, utc("2027-03-28T00:00:00Z"), utc("2027-03-28T05:30:00Z")])
    }

    func testEntryDatesAcrossFallBack() {
        // London, 25 Oct 2026: clocks go back at 02:00 BST, so midnight that day is 23:00 UTC the day before,
        // and 07:30 is 07:30 UTC.
        let c = cal(london)
        let evening = utc("2026-10-24T19:00:00Z")   // 20:00 BST
        let a = WidgetDisplay.entryDates(nil, now: evening, calendar: c)
        XCTAssertEqual(a, [evening, utc("2026-10-24T23:00:00Z"), utc("2026-10-25T07:30:00Z")])
        checkEntries(a, now: evening)
        // Just after that midnight: the day is 25 hours long.
        let night = utc("2026-10-24T23:30:00Z")   // 00:30 BST
        let b = WidgetDisplay.entryDates(nil, now: night, calendar: c)
        XCTAssertEqual(b, [night, utc("2026-10-25T07:30:00Z"), utc("2026-10-26T00:00:00Z")])
        checkEntries(b, now: night)
        // After the wake time: tomorrow's wake time, and the 26-hour horizon.
        let morning = utc("2026-10-25T08:00:00Z")
        let d = WidgetDisplay.entryDates(nil, now: morning, calendar: c)
        XCTAssertEqual(d, [morning, utc("2026-10-26T00:00:00Z"), utc("2026-10-26T07:30:00Z")])
        checkEntries(d, now: morning)
    }

    func testEntryDatesDropTimesLessThanFiveMinutesApart() {
        let c = cal(london)
        let s = snapshot(wake: 450, lastSync: nil, lastFullSync: nil, days: [])
        // A boundary is never dropped for being close to now: the wake time 3 minutes ahead stays.
        let morning = at("2026-11-19T07:27")
        let a = WidgetDisplay.entryDates(s, now: morning, calendar: c)
        XCTAssertEqual(a, [morning, at("2026-11-19T07:30"), at("2026-11-20T00:00"), at("2026-11-20T07:30")])
        checkEntries(a, now: morning)
        // Every midnight within 26 hours: up to 01:57 on 21 Nov.
        let late = at("2026-11-19T23:57")
        let b = WidgetDisplay.entryDates(s, now: late, calendar: c)
        XCTAssertEqual(b, [late, at("2026-11-20T00:00"), at("2026-11-20T07:30"), at("2026-11-21T00:00")])
        checkEntries(b, now: late)
        // The app stops opening 2 minutes after the wake time: the later one is kept, the wake time dropped.
        var expiring = s
        expiring.appExpires = at("2026-11-23T07:32")
        let night = at("2026-11-23T00:10")
        let d = WidgetDisplay.entryDates(expiring, now: night, calendar: c)
        XCTAssertEqual(d, [night, at("2026-11-23T07:32"), at("2026-11-24T00:00")])
        checkEntries(d, now: night)
        // A run of close times keeps a well-spaced set that ends with the last one.
        let t = at("2026-11-19T12:00")
        let minutes = { (m: Double) in t.addingTimeInterval(m * 60) }
        XCTAssertEqual(WidgetDisplay.spaced([minutes(0), minutes(3), minutes(6), minutes(9)]), [minutes(3), minutes(9)])
        XCTAssertEqual(WidgetDisplay.spaced([minutes(0), minutes(4), minutes(8)]), [minutes(0), minutes(8)])
        XCTAssertEqual(WidgetDisplay.spaced([minutes(0), minutes(5)]), [minutes(0), minutes(5)])
        XCTAssertEqual(WidgetDisplay.spaced([]), [])
    }

    func testEntryDatesAcrossSpringForwardInChicago() {
        // Chicago, 8 Mar 2026: clocks go forward at 02:00 CST, so 07:30 that day is 12:30 UTC (CDT), while
        // 07:30 on 7 Mar is 13:30 UTC (CST). Now is one second before that wake time.
        let s = snapshot(wake: 450, lastSync: nil, lastFullSync: nil, appExpires: utc("2026-03-08T13:00:00Z"), days: [])
        let now = utc("2026-03-07T13:29:59Z")
        let a = WidgetDisplay.entryDates(s, now: now, calendar: cal(chicago))
        XCTAssertEqual(a, [now, utc("2026-03-07T13:30:00Z"), utc("2026-03-08T06:00:00Z"), utc("2026-03-08T12:30:00Z"),
                           utc("2026-03-08T13:00:00Z")])
        checkEntries(a, now: now)
    }
}

final class WidgetWordingTests: XCTestCase {
    private let c = cal(london)
    private let expires = at("2026-11-23T19:05")   // a Monday

    private func todayState() -> WidgetState {
        let s = snapshot(lastSync: at("2026-11-21T07:42"), lastFullSync: at("2026-11-21T07:42"),
                         days: [row("2026-11-20", 81, 77), row("2026-11-21", 86, 90)])
        return state(s, at("2026-11-21T08:00"))
    }

    func testExpiryLines() {
        let s = snapshot(lastSync: nil, lastFullSync: nil, appExpires: expires, days: [])
        XCTAssertNil(WidgetDisplay.expiry(s, at: at("2026-11-20T10:00"), calendar: c))   // 3 days left
        XCTAssertNil(WidgetDisplay.expiry(nil, at: at("2026-11-22T10:00"), calendar: c))
        XCTAssertEqual(WidgetDisplay.expiry(s, at: at("2026-11-21T00:00"), calendar: c), .soon(expires, daysLeft: 2))
        XCTAssertEqual(WidgetDisplay.expiry(s, at: at("2026-11-22T23:59"), calendar: c), .soon(expires, daysLeft: 1))
        XCTAssertEqual(WidgetDisplay.expiry(s, at: at("2026-11-23T19:04"), calendar: c), .soon(expires, daysLeft: 0))
        XCTAssertEqual(WidgetDisplay.expiry(s, at: expires, calendar: c), .expired)

        // The day and time as the app's own line writes them, in the locale's order and punctuation
        // ("Mon 23 Nov 19:05", "Mon, 23 Nov at 19:05"), always on the 24-hour clock.
        let when = AppExpiry.when(expires, calendar: c, locale: en)
        for part in ["Mon", "23", "Nov", "19:05"] { XCTAssertTrue(when.contains(part), when) }
        let us = AppExpiry.when(expires, calendar: c, locale: Locale(identifier: "en_US"))
        XCTAssertTrue(us.contains("19:05") && !us.contains("PM"), us)
        let line = { (e: WidgetExpiry) in WidgetWording.expiryLine(e, calendar: self.c, locale: en) }
        XCTAssertEqual(line(.soon(expires, daysLeft: 2)), "Works until " + when)
        XCTAssertEqual(line(.soon(expires, daysLeft: 1)), "Stops opening after " + when)
        XCTAssertEqual(line(.soon(expires, daysLeft: 0)), "Stops opening after " + when)
        XCTAssertEqual(line(.expired), "Needs installing again from your Mac")
        // The expiry line comes first in the footer, under any state.
        let today = todayState()
        XCTAssertEqual(WidgetWording.footer(today, .soon(expires, daysLeft: 2), calendar: c, locale: en),
                       "Works until " + when)
        XCTAssertEqual(WidgetWording.footer(.notInYet, .expired, calendar: c, locale: en),
                       "Needs installing again from your Mac")
        // The small size has no footer: its header says it from 1 day left.
        XCTAssertEqual(WidgetWording.smallHeader(today, nil), "Today")
        XCTAssertEqual(WidgetWording.smallHeader(today, .soon(expires, daysLeft: 2)), "Today")
        XCTAssertEqual(WidgetWording.smallHeader(today, .soon(expires, daysLeft: 1)), "Needs your Mac")
        XCTAssertEqual(WidgetWording.smallHeader(today, .soon(expires, daysLeft: 0)), "Needs your Mac")
        XCTAssertEqual(WidgetWording.smallHeader(.notInYet, .expired), "Needs your Mac")
        XCTAssertEqual(WidgetWording.smallHeader(today, .expired), "Needs your Mac")
        XCTAssertNil(WidgetWording.smallHeader(.notInYet, .soon(expires, daysLeft: 2)))
        // In en_US, the same words around the app's own day and time for that locale.
        let enUS = Locale(identifier: "en_US")
        XCTAssertEqual(WidgetWording.expiryLine(.soon(expires, daysLeft: 2), calendar: c, locale: enUS),
                       "Works until " + AppExpiry.when(expires, calendar: c, locale: enUS))
        XCTAssertEqual(WidgetWording.lines(.stale(sinceDay: "2026-11-16"), locale: enUS).first,
                       "Not synced since " + DashboardWording.longDay("2026-11-16", locale: enUS))

        // Entry dates include the starts of the days with 2 and 1 days left, and the moment itself.
        let late = at("2026-11-20T22:30")
        let a = WidgetDisplay.entryDates(s, now: late, calendar: c)
        XCTAssertEqual(a, [late, at("2026-11-21T00:00"), at("2026-11-21T07:30"), at("2026-11-22T00:00")])
        checkEntries(a, now: late)
        let lastDay = at("2026-11-23T10:00")
        let b = WidgetDisplay.entryDates(s, now: lastDay, calendar: c)
        XCTAssertEqual(b, [lastDay, expires, at("2026-11-24T00:00"), at("2026-11-24T07:30")])
        checkEntries(b, now: lastDay)
        // In another zone, the days are that zone's.
        let la = cal(losAngeles)
        let laExpires = at("2026-11-23T19:05", losAngeles)
        let laSnap = snapshot(lastSync: nil, lastFullSync: nil, appExpires: laExpires, days: [])
        // 2 days left by Los Angeles days; 3 by UTC days, where it is already 18:00 on 21 Nov and 03:05 on 24 Nov.
        let laMorning = at("2026-11-21T10:00", losAngeles)
        XCTAssertEqual(WidgetDisplay.expiry(laSnap, at: laMorning, calendar: la), .soon(laExpires, daysLeft: 2))
        XCTAssertNil(WidgetDisplay.expiry(laSnap, at: laMorning, calendar: cal(utcZone)))
        let laLate = at("2026-11-20T22:30", losAngeles)
        XCTAssertEqual(WidgetDisplay.entryDates(laSnap, now: laLate, calendar: la),
                       [laLate, at("2026-11-21T00:00", losAngeles), at("2026-11-21T07:30", losAngeles),
                        at("2026-11-22T00:00", losAngeles)])
    }

    func testAppExpiryMessageUnchanged() {
        // The message as it was written before `AppExpiry.when` was split out of it.
        func before(_ status: AppExpiry.Status, calendar: Calendar, locale: Locale) -> String? {
            switch status {
            case .noProfile:
                return nil
            case .expired:
                return "This copy of Raavu has expired and needs installing again from your Mac."
            case .worksUntil(let date, let days):
                let f = DateFormatter()
                f.calendar = calendar
                f.timeZone = calendar.timeZone
                f.locale = locale
                f.setLocalizedDateFormatFromTemplate("EEE d MMM HH:mm")
                let when = f.string(from: date)
                if days <= 1 {
                    return "Stops opening after \(when). Plug your phone into your Mac so it can be installed again."
                }
                return "Works until \(when). It needs installing again from your Mac before then."
            }
        }
        var checked = 0
        for tz in [london, losAngeles] {
            for locale in [en, Locale(identifier: "en_US"), Locale(identifier: "en_US_POSIX")] {
                let exp = at("2026-11-23T19:05", tz)
                for status in [AppExpiry.Status.expired, .noProfile, .worksUntil(exp, daysLeft: 0),
                               .worksUntil(exp, daysLeft: 1), .worksUntil(exp, daysLeft: 3)] {
                    XCTAssertEqual(AppExpiry.message(status, calendar: cal(tz), locale: locale),
                                   before(status, calendar: cal(tz), locale: locale))
                    checked += 1
                }
            }
        }
        XCTAssertEqual(checked, 30)
        let when = AppExpiry.when(expires, calendar: c, locale: en)
        XCTAssertEqual(AppExpiry.message(.worksUntil(expires, daysLeft: 3), calendar: c, locale: en),
                       "Works until \(when). It needs installing again from your Mac before then.")
        XCTAssertEqual(AppExpiry.message(.worksUntil(expires, daysLeft: 1), calendar: c, locale: en),
                       "Stops opening after \(when). Plug your phone into your Mac so it can be installed again.")
    }

    func testNoScoreIsAnEnDashAndNoScoreYet() {
        XCTAssertEqual(WidgetWording.number(nil), "\u{2013}")
        XCTAssertEqual(WidgetWording.number(86), "86")
        XCTAssertEqual(WidgetWording.band(nil, calibrating: false), "No score yet")
        XCTAssertEqual(WidgetWording.band(nil, calibrating: true), "No score yet")
        let s = snapshot(lastSync: at("2026-11-19T07:42"), lastFullSync: at("2026-11-19T07:42"),
                         days: [row("2026-11-19", nil, nil, calibrating: true, nights: 0)])
        let shown = state(s, at("2026-11-19T08:00"))
        XCTAssertEqual(WidgetWording.spoken(shown, nil, calendar: c, locale: en),
                       "Raavu. Today. Readiness, no score yet. Sleep, no score yet. Synced 07:42.")
    }

    func testCalibratingWording() {
        XCTAssertEqual(WidgetWording.band(86, calibrating: true), "Calibrating")
        XCTAssertEqual(WidgetWording.band(86, calibrating: false), "Good")
        XCTAssertEqual(WidgetWording.band(75, calibrating: false), "Fair")
        XCTAssertEqual(WidgetWording.band(50, calibrating: false), "Low")
        let s = snapshot(lastSync: at("2026-11-19T07:42"), lastFullSync: at("2026-11-19T07:42"),
                         days: [row("2026-11-18", 81, 77), row("2026-11-19", 86, 90, calibrating: true, nights: 2)])
        let shown = state(s, at("2026-11-19T08:00"))
        let footer = WidgetWording.footer(shown, nil, calendar: c, locale: en)
        XCTAssertEqual(footer, "Calibrating · 2 of 3 nights · Readiness is a rough estimate")
        // The app's own pill, without "until then".
        XCTAssertEqual((footer ?? "") + " until then", DashboardWording.calibratingShort(nights: 2))
        XCTAssertEqual(WidgetWording.spoken(shown, nil, calendar: c, locale: en),
                       "Raavu. Today. Readiness 86, good, calibrating: a rough estimate. Sleep 90, good. Synced 07:42.")
        // Without a count of nights the footer goes on to the sync time.
        var unknown = s
        unknown.days[1].calibrationNights = nil
        XCTAssertEqual(WidgetWording.footer(state(unknown, at("2026-11-19T08:00")), nil, calendar: c, locale: en),
                       "Synced 07:42")
    }

    func testFooterTakesTheFirstLineThatApplies() {
        let base = WidgetScores(label: .today, day: "2026-11-19", readiness: 86, sleep: nil, calibrating: true,
                                calibrationNights: 2, night: false, syncedClock: "07:42", wakeClock: "07:30")
        func footer(_ change: (inout WidgetScores) -> Void, _ expiry: WidgetExpiry? = nil) -> String? {
            var s = base
            change(&s)
            return WidgetWording.footer(.scores(s), expiry, calendar: c, locale: en)
        }
        XCTAssertEqual(footer({ _ in }, .expired), "Needs installing again from your Mac")
        XCTAssertEqual(footer({ _ in }), "No sleep recorded")
        XCTAssertEqual(footer({ $0.night = true }), "Calibrating · 2 of 3 nights · Readiness is a rough estimate")
        XCTAssertEqual(footer({ $0.night = true; $0.calibrating = false }), "Synced 07:42")
        XCTAssertNil(footer({ $0.night = true; $0.calibrating = false; $0.syncedClock = nil }))
        XCTAssertEqual(footer({ $0.label = .yesterday }), "Synced 07:42")
        XCTAssertEqual(footer({ $0.label = .yesterday; $0.syncedClock = nil }), "Last night syncs after 07:30")
        XCTAssertNil(footer({ $0.label = .example; $0.syncedClock = nil }))
        XCTAssertNil(WidgetWording.footer(.notInYet, nil, calendar: c, locale: en))
        // A hand-edited file with 5 nights: the line says 3 of 3.
        let edited = snapshot(lastSync: at("2026-11-19T07:42"), lastFullSync: at("2026-11-19T07:42"),
                              days: [row("2026-11-19", 86, 90, calibrating: true, nights: 5)])
        XCTAssertEqual(WidgetWording.footer(state(edited, at("2026-11-19T08:00")), nil, calendar: c, locale: en),
                       "Calibrating · 3 of 3 nights · Readiness is a rough estimate")
    }

    func testPreviewIsLabelledExample() {
        for (now, tz) in [(utc("2026-11-19T07:33:40Z"), london), (at("2027-03-28T01:30", losAngeles), losAngeles)] {
            let preview = WidgetDisplay.previewState(now: now, calendar: cal(tz))
            guard let s = scores(preview) else { return }
            XCTAssertEqual(s.label, .example)
            XCTAssertNil(s.day)
            XCTAssertEqual(s.readiness, 86)
            XCTAssertEqual(s.sleep, 90)
            XCTAssertEqual(WidgetWording.header(s), "Example")
            XCTAssertEqual(WidgetWording.smallHeader(preview, nil), "Example")
            XCTAssertNil(WidgetWording.footer(preview, nil, calendar: cal(tz), locale: en))
            XCTAssertEqual(WidgetWording.spoken(preview, nil, calendar: cal(tz), locale: en),
                           "Raavu. Example. Readiness 86, good. Sleep 90, good.")
            XCTAssertEqual(WidgetShare.openURL(day: s.day).absoluteString, "raavu://today")
        }
    }

    func testSpokenLabels() {
        let today = snapshot(lastSync: at("2026-11-19T07:42"), lastFullSync: at("2026-11-19T07:42"),
                             days: [row("2026-11-18", 81, 77), row("2026-11-19", 86, 90, calibrating: true, nights: 2)])
        XCTAssertEqual(WidgetWording.spoken(state(today, at("2026-11-19T08:00")), nil, calendar: c, locale: en),
                       "Raavu. Today. Readiness 86, good, calibrating: a rough estimate. Sleep 90, good. Synced 07:42.")
        let yesterday = snapshot(lastSync: at("2026-11-18T21:00"), lastFullSync: at("2026-11-18T07:35"),
                                 days: [row("2026-11-18", 81, 77)])
        XCTAssertEqual(WidgetWording.spoken(state(yesterday, at("2026-11-19T06:00")), nil, calendar: c, locale: en),
                       "Raavu. Yesterday. Readiness 81, fair. Sleep 77, fair. Last night syncs after 07:30.")
        XCTAssertEqual(WidgetWording.spoken(WidgetDisplay.previewState(now: at("2026-11-19T06:00"), calendar: c), nil,
                                            calendar: c, locale: en),
                       "Raavu. Example. Readiness 86, good. Sleep 90, good.")
        XCTAssertTrue(WidgetWording.spoken(state(yesterday, at("2026-11-19T06:00")), nil, calendar: c, locale: en)
            .contains("Readiness 81, fair."))
        var missing = yesterday
        missing.days = [row("2026-11-18", nil, 77)]
        XCTAssertTrue(WidgetWording.spoken(state(missing, at("2026-11-19T06:00")), nil, calendar: c, locale: en)
            .contains("Readiness, no score yet."))
        // Any other state: its sentences, then the expiry line.
        let when = AppExpiry.when(expires, calendar: c, locale: en)
        XCTAssertEqual(WidgetWording.spoken(.notInYet, .soon(expires, daysLeft: 1), calendar: c, locale: en),
                       "Raavu. Last night isn't in yet. Tap to load it. Stops opening after \(when).")
        // With scores, the expiry line comes after the footer line.
        XCTAssertEqual(WidgetWording.spoken(state(yesterday, at("2026-11-19T06:00")), .expired, calendar: c, locale: en),
                       "Raavu. Yesterday. Readiness 81, fair. Sleep 77, fair. Last night syncs after 07:30. "
                       + "Needs installing again from your Mac.")
        XCTAssertEqual(WidgetWording.galleryName, "Readiness and Sleep")
        XCTAssertEqual(WidgetWording.galleryDescription, "Today's Readiness and Sleep from your ring.")
    }

    func testWidgetWordingIsPlain() {
        let banned = try! NSRegularExpression(
            // One letter of some words in brackets, so this file does not hold the words it keeps out.
            pattern: #"(?i)\b(diag[n]os\w*|disease\w*|illness\w*|treat|treatment|symptom\w*|"#
                + #"medica[l] advice|docto[r]\w*)\b"#)
        let anyTime = try! NSRegularExpression(pattern: #"\d+:\d+"#)
        var states: [WidgetState] = [.openApp, .noRing, .notInYet, .waitingForMorning(wakeClock: "06:30"),
                                     .stale(sinceDay: "2026-11-16"),
                                     WidgetDisplay.previewState(now: at("2026-11-19T07:00"), calendar: c)]
        for label in [WidgetScores.Label.today, .yesterday, .example] {
            for (readiness, sleep) in [(nil, nil), (50, 75), (86, 90)] as [(Int?, Int?)] {
                for calibrating in [false, true] {
                    for night in [false, true] {
                        states.append(.scores(WidgetScores(
                            label: label, day: label == .example ? nil : "2026-11-19", readiness: readiness,
                            sleep: sleep, calibrating: calibrating, calibrationNights: calibrating ? 1 : nil,
                            night: night, syncedClock: night ? "07:05" : nil, wakeClock: "05:00")))
                    }
                }
            }
        }
        let expiries: [WidgetExpiry?] = [nil, .soon(expires, daysLeft: 2), .soon(expires, daysLeft: 1),
                                         .soon(expires, daysLeft: 0), .expired]
        var texts = [WidgetWording.galleryName, WidgetWording.galleryDescription, WidgetWording.appName,
                     WidgetWording.readinessName, WidgetWording.sleepName, WidgetWording.number(nil)]
        for score in [nil, 0, 69, 70, 84, 85, 100] as [Int?] {
            texts += [WidgetWording.band(score, calibrating: false), WidgetWording.band(score, calibrating: true)]
        }
        for tz in [london, losAngeles] {
            for locale in [en, Locale(identifier: "en_US")] {
                for state in states {
                    texts += WidgetWording.lines(state, locale: locale)
                    if case .scores(let s) = state { texts.append(WidgetWording.header(s)) }
                    for expiry in expiries {
                        texts.append(WidgetWording.spoken(state, expiry, calendar: cal(tz), locale: locale))
                        texts += [WidgetWording.footer(state, expiry, calendar: cal(tz), locale: locale),
                                  WidgetWording.smallHeader(state, expiry)].compactMap { $0 }
                        if let expiry {
                            texts.append(WidgetWording.expiryLine(expiry, calendar: cal(tz), locale: locale))
                        }
                    }
                }
            }
        }
        XCTAssertGreaterThan(texts.count, 1000)
        for text in texts {
            let whole = NSRange(text.startIndex..., in: text)
            XCTAssertFalse(text.contains("\u{2014}"), text)
            XCTAssertNil(banned.firstMatch(in: text, range: whole), text)
            XCTAssertNil(text.range(of: #"(?i)\b[ap]\.?m\b"#, options: .regularExpression), text)
            for match in anyTime.matches(in: text, range: whole) {
                let time = String(text[Range(match.range, in: text)!])
                XCTAssertNotNil(time.range(of: #"^\d\d:\d\d$"#, options: .regularExpression), text)
            }
        }
    }

    func testOpenURLCarriesTheShownDay() {
        let url = WidgetShare.openURL(day: "2026-11-18")
        XCTAssertEqual(url.absoluteString, "raavu://today?day=2026-11-18")
        XCTAssertTrue(WidgetShare.opensToday(url))
        XCTAssertEqual(WidgetShare.requestedDay(url), "2026-11-18")
        let plain = WidgetShare.openURL(day: nil)
        XCTAssertEqual(plain.absoluteString, "raavu://today")
        XCTAssertTrue(WidgetShare.opensToday(plain))
        XCTAssertNil(WidgetShare.requestedDay(plain))
        // A day that is not a date is left out of the link.
        for bad in ["18-11-2026", "../x", "2026-02-30", "2026-11-18x", ""] {
            XCTAssertEqual(WidgetShare.openURL(day: bad).absoluteString, "raavu://today", bad)
        }
        // Other schemes, hosts and paths are not widget links.
        for text in ["https://today?day=2026-11-18", "raavu://trends?day=2026-11-18",
                     "raavu://today/x?day=2026-11-18", "otherapp://today", "raavu:today"] {
            let other = URL(string: text)!
            XCTAssertFalse(WidgetShare.opensToday(other), text)
            XCTAssertNil(WidgetShare.requestedDay(other), text)
        }
        // A widget link with a malformed day opens Today on today.
        for text in ["raavu://today?day=18-11-2026", "raavu://today?day=../x", "raavu://today?day=2026-02-30",
                     "raavu://today?day=2026-11-18&day=2026-11-17", "raavu://today?day=",
                     "raavu://today?day=2026-11-18x", "raavu://today?when=2026-11-18"] {
            let odd = URL(string: text)!
            XCTAssertTrue(WidgetShare.opensToday(odd), text)
            XCTAssertNil(WidgetShare.requestedDay(odd), text)
        }
    }
}

final class WidgetShareTests: XCTestCase {
    func testKeychainNamesNeverChange() {
        // The widget finds the app's entry by its service and account, and the app knows it wrote the entry by
        // this settings key. Changing any of them would leave a placed widget with nothing to read.
        XCTAssertEqual(WidgetShare.keychainService, "ringdiary.widget")
        XCTAssertEqual(WidgetShare.keychainAccount, "widget.json")
        XCTAssertEqual(WidgetShare.writtenKey, "widgetEntryWritten")
        XCTAssertEqual(WidgetShare.lockedRetry, 900)
    }

    func testReadOutcome() {
        // errSecSuccess, then errSecInteractionNotAllowed (locked since restart): only that one is "locked".
        XCTAssertEqual(WidgetShare.readOutcome(status: 0), .found)
        XCTAssertEqual(WidgetShare.readOutcome(status: -25308), .locked)
        // errSecItemNotFound, errSecMissingEntitlement (an unsigned build), errSecNoSuchKeychain and a made-up
        // code: the widget asks to open the app.
        for status: Int32 in [-25300, -34018, -25294, -1, 1] {
            XCTAssertEqual(WidgetShare.readOutcome(status: status), .absent, "\(status)")
        }
    }

    func testWidgetKindNeverChanges() {
        // Placed widgets look for this kind; tests/test_ios_project.py checks that RingWidget.swift uses the
        // constant, not a literal. Both stay.
        XCTAssertEqual(WidgetShare.widgetKind, "ringdiary.scores")
        XCTAssertEqual(WidgetShare.fileName, "widget.json")
        XCTAssertEqual(WidgetShare.extensionSuffix, ".widget")
    }

    func testAWidgetLinkFromBeforeTheRenameStillOpensItsDay() {
        let old = URL(string: "roshiring://today?day=2026-11-18")!
        XCTAssertTrue(WidgetShare.opensToday(old))
        XCTAssertEqual(WidgetShare.requestedDay(old), "2026-11-18")
        XCTAssertTrue(WidgetShare.opensToday(URL(string: "roshiring://today")!))
        XCTAssertFalse(WidgetShare.opensToday(URL(string: "roshiring://trends")!))
        XCTAssertEqual(WidgetShare.openURL(day: "2026-11-18").scheme, "raavu")
    }
}
