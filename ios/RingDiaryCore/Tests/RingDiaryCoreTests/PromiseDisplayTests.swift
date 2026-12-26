// The promises in docs/PROMISES.md that live only on the phone's screens (S8's chart, S11 to S13),
// with answers worked out by hand. S8 and S11 adapted from Codex's IPhoneDataPromiseTests (PR 71),
// S12 from Antigravity's CardioStrain test (PR 70). Synthetic data only.
import Foundation
import XCTest
@testable import RingDiaryCore

final class PromiseDisplayTests: XCTestCase {
    func test_V1_V2_lookUsesTheSameScoreAndWordsForEveryStanding() throws {
        let points = (10...16).map { TrendScorePoint(iso: "2026-11-\($0)", score: 70) }
        let samples: [(Int, AmbientLook.Mood, String)] = [
            (65, .calm, "5 below your usual"), (70, .soft, "right at your usual"), (75, .warm, "5 above your usual")
        ]
        for (value, tint, words) in samples {
            let comparison = try XCTUnwrap(UsualComparison.compute(day: "2026-11-17", score: value, points: points))
            for look in AmbientLook.Look.allCases {
                let mood = AmbientLook.mood(look: look, standing: comparison.standing, minuteOfDay: 540)
                XCTAssertEqual(mood, look == .plain ? nil : tint)
                XCTAssertEqual(comparison.line, "Compared with you: " + words)
                let recap = AmbientLook.eveningRecap(steps: nil, readiness: value, usual: comparison)
                XCTAssertTrue(try XCTUnwrap(recap).contains("\(value), " + words))
                XCTAssertEqual(UsualComparison.compute(day: "2026-11-17", score: value, points: points), comparison)
            }
        }
    }

    func test_V4_skipWhileLoadingIsForOneDayAndReadFailureRevealsToday() {
        func covered(_ day: String, _ reportDay: String?, _ state: CheckInFirst.Answer) -> Bool {
            let answer = CheckInFirst.answer(for: day, reportedDay: reportDay, reported: state)
            return CheckInFirst.waits(enabled: true, isToday: true, sample: false, answer: answer,
                                      skippedDay: "2026-11-16", day: day)
        }
        XCTAssertFalse(covered("2026-11-16", nil, .unknown))
        XCTAssertFalse(covered("2026-11-16", "2026-11-16", .notYet))
        XCTAssertTrue(covered("2026-11-17", "2026-11-16", .answered))
        XCTAssertFalse(covered("2026-11-17", "2026-11-17", .unreadable))
        XCTAssertFalse(covered("2026-11-17", "2026-11-17", .answered))
    }

    func test_V5_eachCardOpensAndClosesWithoutLosingAnotherCard() {
        let keys = CardFolding.cards.map(\.key)
        XCTAssertEqual(keys.count, 9)
        for key in keys {
            let others = keys.filter { $0 != key }.joined(separator: ",")
            let all = CardFolding.toggled(key, stored: others)
            XCTAssertTrue(keys.allSatisfy { CardFolding.isOpen($0, stored: all) })
            XCTAssertEqual(CardFolding.toggled(key, stored: all), others)
            XCTAssertTrue(CardFolding.spoken(key: key, summary: nil).contains(CardFolding.title(key)))
        }
    }

    func test_V5_noMomentOfTheDayRemovesACard() {
        // The four moments on Today only change the order: every folding card, the scores, the check-in, the
        // reminders and the early-warning card are in every moment's order, once.
        let keys = Set(CardFolding.cards.map(\.key))
        for moment in [nil] + TodayMoment.Moment.allCases.map(Optional.some) {
            let order = TodayMoment.order(moment)
            XCTAssertEqual(order.count, Set(order).count)
            XCTAssertTrue(keys.isSubset(of: Set(order.map(\.rawValue))))
            XCTAssertTrue(Set(TodayMoment.fixedOrder).isSubset(of: Set(order)))
        }
    }

    func test_S8_unknownStageLeavesAGapInTheChart() {
        for stage in ["", "unreadable", "0x05", "254"] {
            let spans = ["light", stage, "deep", "rem", "awake"]
            XCTAssertEqual(SleepStagesState.drawnSpans(spans), [0, 2, 3, 4])
            XCTAssertEqual(SleepStagesState.connectors(spans), [3, 4])
            XCTAssertEqual(SleepStagesState.of(totals: [stage: 45]), .unreadable(unknownMinutes: 45))
        }
    }

    func test_S8_aWidenedSpanNeverCoversTheGapOfAnUnreadableOne() {
        // Codex review of PR 90: 1 minute awake, 2 minutes unreadable, then light sleep. The awake span used to
        // be stretched to 3 minutes, over the whole gap. The gap must stay 120 seconds.
        let stages = ["awake", "254", "light"], starts = [0.0, 60, 180], ends = [60.0, 180, 1980]
        XCTAssertEqual(SleepStagesState.drawnEnd(0, stages: stages, starts: starts, ends: ends), 60)
        XCTAssertEqual(starts[2] - SleepStagesState.drawnEnd(0, stages: stages, starts: starts, ends: ends), 120)
        // Without the gap, a short waking is still drawn 3 minutes wide.
        XCTAssertEqual(SleepStagesState.drawnEnd(0, stages: ["awake", "light"], starts: [0, 60], ends: [60, 1860]), 180)

        // Random nights: every drawn span ends at or after its own end, never past the start of a later gap,
        // and is at least 3 minutes wide unless a gap starts sooner.
        var state: UInt64 = 9
        func next(_ n: Int) -> Int {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Int((state >> 33) % UInt64(n))
        }
        for _ in 0..<2000 {
            var stages: [String] = [], starts: [Double] = [], ends: [Double] = []
            var t = 0.0
            for _ in 0..<(1 + next(10)) {
                stages.append(["light", "deep", "rem", "awake", "254", ""][next(6)])
                starts.append(t)
                t += Double(30 * (1 + next(20)))
                ends.append(t)
            }
            for k in SleepStagesState.drawnSpans(stages) {
                let end = SleepStagesState.drawnEnd(k, stages: stages, starts: starts, ends: ends)
                XCTAssertGreaterThanOrEqual(end, ends[k])
                let gap = stages.indices.filter { $0 > k && !SleepStagesState.isKnown(stages[$0]) }.map { starts[$0] }.min()
                if let gap { XCTAssertLessThanOrEqual(end, max(gap, ends[k])) }
                XCTAssertGreaterThanOrEqual(end, min(starts[k] + 180, gap ?? .infinity))
            }
        }
    }

    func test_S11_pointsAddUpToTheScore() throws {
        // The same hand-worked examples as S5: Activity 62, Readiness 78, Sleep 70.
        let activity = try XCTUnwrap(ScorePoints.compute(score: 62, parts: [("steps", 50), ("movement", 80)]))
        XCTAssertEqual(activity.rows.map(\.available), [60, 40])
        XCTAssertEqual(activity.rows.map(\.earned), [30, 32])
        let readiness = try XCTUnwrap(ScorePoints.compute(score: 78, parts: [("resting_hr", 85), ("hrv", 70)]))
        XCTAssertEqual(readiness.rows.map(\.available), [50, 50])
        let sleep = try XCTUnwrap(ScorePoints.compute(score: 70, parts: [
            ("total", 100), ("efficiency", 100), ("deep", 0), ("rem", 0), ("restfulness", 100), ("timing", 100)
        ]))
        for points in [activity, readiness, sleep] {
            XCTAssertEqual(points.rows.reduce(0) { $0 + $1.earned }, points.score)
            XCTAssertEqual(points.rows.reduce(0) { $0 + $1.available }, 100)
        }
        // Many made-up part values: the points always add up to the score they are given.
        var seed: UInt64 = 7
        func next(_ n: Int) -> Int { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Int(seed >> 33) % n }
        let names = ["resting_hr", "hrv", "temperature", "sleep", "activity_balance"]
        for _ in 0..<500 {
            let parts = names.filter { _ in next(3) > 0 }.map { (name: $0, value: next(101)) }
            guard !parts.isEmpty else { continue }
            let weights = ["resting_hr": 25.0, "hrv": 25, "temperature": 15, "sleep": 25, "activity_balance": 10]
            let total = parts.reduce(0.0) { $0 + weights[$1.name]! }
            let score = Int((parts.reduce(0.0) { $0 + Double($1.value) * weights[$1.name]! } / total).rounded())
            let p = try XCTUnwrap(ScorePoints.compute(score: score, parts: parts))
            XCTAssertEqual(p.rows.reduce(0) { $0 + $1.earned }, score, "\(parts)")
            XCTAssertEqual(p.rows.reduce(0) { $0 + $1.available }, 100, "\(parts)")
        }
    }

    func test_S12_noPushDayWhenTheBodySaysTakeItEasy() {
        for r in 0...100 {
            let target = DynamicDailyTarget.forDay(readiness: r, flagged: true)
            XCTAssertNotEqual(target.tier, .push, "flagged readiness \(r)")
            XCTAssertNotEqual(target.title, "Push day")
        }
        XCTAssertNotEqual(DynamicDailyTarget.forDay(readiness: nil, flagged: true).tier, .push)
        // Part 4: the early-warning nudge counts as "take it easy" too.
        for r in 0...100 {
            XCTAssertNotEqual(DynamicDailyTarget.forDay(readiness: r, earlyWarning: true).tier, .push, "nudge, readiness \(r)")
        }
        XCTAssertEqual(DynamicDailyTarget.forDay(readiness: 95).tier, .push)
        // Nor a sparkle for walking far past the target on such a day (issue 168).
        for r in [40, 69, 70, 84, 85, 100] {
            XCTAssertFalse(DynamicDailyTarget.forDay(readiness: r, flagged: true).isWellPast(steps: 30_000), "flagged \(r)")
            XCTAssertFalse(DynamicDailyTarget.forDay(readiness: r, earlyWarning: true).isWellPast(steps: 30_000), "nudge \(r)")
            XCTAssertEqual(DynamicDailyTarget.forDay(readiness: r).isWellPast(steps: 30_000), r >= 70, "\(r)")
        }
    }

    func test_S13_comparedWithYouUsesOnlyYourOwn28DaysBefore() throws {
        func pts(_ values: [(String, Int?)]) -> [TrendScorePoint] { values.map { TrendScorePoint(iso: $0.0, score: $0.1) } }
        // 7 days before: 70, 72, 74, 76, 78, 80, 90 -> median 76. 85 is 9 above.
        let week = [70, 72, 74, 76, 78, 80, 90].enumerated().map { ("2026-11-\(String(format: "%02d", 23 + $0.offset))", Optional($0.element)) }
        let c = try XCTUnwrap(UsualComparison.compute(day: "2026-11-30", score: 85, points: pts(week)))
        XCTAssertEqual(c.usual, 76)
        XCTAssertEqual(c.delta, 9)
        XCTAssertEqual(c.line, "Compared with you: 9 above your usual")
        // For Readiness, 3 days without their night don't count: 7 like days are left, and their median is still 76.
        let all = ScoreBasis(parts: ["hrv", "resting_hr", "sleep"]), night = ScoreBasis(parts: ["hrv", "resting_hr"])
        let readiness = week.map { TrendScorePoint(iso: $0.0, score: $0.1, basis: all) }
            + (20...22).map { TrendScorePoint(iso: "2026-11-\($0)", score: 100, basis: night) }
        let like = try XCTUnwrap(UsualComparison.compute(day: "2026-11-30", score: 85, basis: all, points: readiness))
        XCTAssertEqual([like.usual, like.days], [76, 7])
        XCTAssertNil(UsualComparison.compute(day: "2026-11-30", score: 85, basis: night, points: readiness))
        // The same readings scored in another way: HRV against the usual range, and the person's own sleep hours when
        // they move this score by more than 2 points.
        let range = ScoreBasis(parts: [ScoreBasis.rangePart("hrv"), "resting_hr", "sleep"])
        XCTAssertNil(UsualComparison.compute(day: "2026-11-30", score: 85, basis: range, points: readiness))
        for (fixed, compared) in [(83, true), (82, false)] {
            let own = ScoreBasis(parts: all.parts, own: ["sleep_hours"], scoreWithOnly: [["sleep_hours"]: 85, []: fixed])
            XCTAssertEqual(UsualComparison.compute(day: "2026-11-30", score: 85, basis: own, points: readiness) != nil, compared)
        }
        // Sleep: a change from fixed hours to the person's own can give the same night 10 points more (issue 234).
        func sleep(_ score: Int, fixed: Int? = nil) -> ScoreBasis {
            fixed.map { ScoreBasis(parts: ["timing"], own: ["sleep_hours"], scoreWithOnly: [["sleep_hours"]: score, []: $0]) }
                ?? ScoreBasis(parts: ["timing"], scoreWithOnly: [[]: score])
        }
        let nights = week.map { TrendScorePoint(iso: $0.0, score: $0.1, basis: sleep($0.1 ?? 0)) }
        for (fixed, line) in [(84, "Compared with you: 9 above your usual"), (75, nil)] {
            XCTAssertEqual(UsualComparison.compute(day: "2026-11-30", score: 85, basis: sleep(85, fixed: fixed), points: nights)?.line, line)
        }
        // The same night again and again, some with fixed hours and some with the person's own, is never above or below.
        // Up to 2 points apart all 14 count; from 3 on only those scored like the day shown, and 6 of them are too few.
        for change in -12...12 {
            let kinds = [(90, sleep(90)), (90 + change, sleep(90 + change, fixed: 90))]
            for first in 0...14 {
                for firstKind in 0...1 {
                    let points = (0..<14).map { i -> TrendScorePoint in
                        let kind = kinds[i < first ? firstKind : 1 - firstKind]
                        return TrendScorePoint(iso: "2026-11-\(16 + i)", score: kind.0, basis: kind.1)
                    }
                    for (score, basis) in kinds {
                        let c = UsualComparison.compute(day: "2026-11-30", score: score, basis: basis, points: points)
                        let count = abs(change) <= 2 ? 14 : points.filter { $0.basis?.own == basis.own }.count
                        XCTAssertEqual(c?.days, count < 7 ? nil : count, "\(change), \(first)")
                        guard let c else { continue }
                        XCTAssertTrue(["about usual", "right at usual"].contains(c.shortLine), "\(change), \(first): \(c.shortLine)")
                    }
                }
            }
        }
        // Codex, PR 245: 6 nights with fixed hours and 22 with the person's own. With either way for all 28 nights the day is
        // right at the usual, though the scores as shown are 1 apart.
        for (score, fixed, first, then) in [
            (100, 99, [97, 99], [(98, 100), (100, 99)]), (99, 98, [100, 98], [(100, 97), (99, 98)]),
        ] {
            let nights = first.flatMap { Array(repeating: ($0, sleep($0)), count: 3) }
                + then.flatMap { Array(repeating: ($0.0, sleep($0.0, fixed: $0.1)), count: 11) }
            let points = nights.enumerated().map {
                TrendScorePoint(iso: "2026-11-\(String(format: "%02d", 2 + $0.offset))", score: $0.element.0, basis: $0.element.1)
            }
            let c = try XCTUnwrap(UsualComparison.compute(day: "2026-11-30", score: score, basis: sleep(score, fixed: fixed), points: points))
            XCTAssertEqual([c.days, abs(c.delta)], [28, 1])
            XCTAssertEqual(c.shortLine, "about usual")
        }
        // The day itself never counts, nor does a later day.
        let withSelfAndLater = pts(week + [("2026-11-30", 10), ("2026-12-01", 10)])
        XCTAssertEqual(UsualComparison.compute(day: "2026-11-30", score: 85, points: withSelfAndLater)?.usual, 76)
        // A day 29 days back is outside the window; one 28 days back is inside.
        let old = pts(Array(week.dropLast()) + [("2026-11-01", 100)])
        XCTAssertNil(UsualComparison.compute(day: "2026-11-30", score: 85, points: old))
        let edge = pts(Array(week.dropLast()) + [("2026-11-02", 100)])
        XCTAssertEqual(UsualComparison.compute(day: "2026-11-30", score: 85, points: edge)?.days, 7)
        // 6 scored days (a blank one does not count): still learning, no comparison.
        let six = pts(Array(week.dropLast()) + [("2026-11-29", nil)])
        XCTAssertNil(UsualComparison.compute(day: "2026-11-30", score: 85, points: six))
        XCTAssertEqual(UsualComparison.learningLine(day: "2026-11-30", points: six), "Learning your usual: 6 of 7 days")
    }

    /// P2 (part 4): Privacy mode puts a cover with no number in place of the readings, and the widget's entry
    /// holds no score while it is on.
    func test_P2_privacyModeHidesTheReadingsAndTheWidgetsScores() throws {
        XCTAssertNil(DisplayPreferences.privacyCover(enabled: false))
        let cover = try XCTUnwrap(DisplayPreferences.privacyCover(enabled: true))
        XCTAssertEqual(cover.title, "Readings hidden")
        XCTAssertNil((cover.title + cover.detail).rangeOfCharacter(from: .decimalDigits), "no number on the cover")
        XCTAssertTrue(cover.detail.contains("Ring tab > Settings > Display"))

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let now = Date(timeIntervalSince1970: 1_764_500_000)
        let example = WidgetSnapshot.example(now: now, calendar: calendar)
        XCTAssertFalse(example.days.isEmpty)
        XCTAssertFalse(WidgetMoment.placeholder(for: example))
        for read in [true, false] {
            let hidden = WidgetSnapshot.make(summary: nil, todayReadinessNights: 2, nightEnd: now, read: read,
                                             ringChosen: true, wakeMinute: 450, lastSync: now, lastFullSync: now,
                                             appExpires: nil, previous: example, now: now, calendar: calendar,
                                             readingsHidden: true)
            XCTAssertTrue(hidden.days.isEmpty, "read \(read)")
            XCTAssertNil(hidden.nightEnd)
            XCTAssertTrue(WidgetMoment.placeholder(for: hidden))
            let text = String(decoding: try hidden.encoded(), as: UTF8.self)
            XCTAssertFalse(text.contains("readiness"), text)
            XCTAssertFalse(text.contains("sleep\""), text)
            XCTAssertTrue(text.contains("\"readings_hidden\":true"), text)
            XCTAssertEqual(try WidgetSnapshot.decode(try hidden.encoded()), hidden)
        }
        // Switched off again: the scores come back from the next read, and the field is left out of the file.
        let shown = WidgetSnapshot.make(summary: nil, todayReadinessNights: nil, nightEnd: nil, read: false,
                                        ringChosen: true, wakeMinute: 450, lastSync: now, lastFullSync: now,
                                        appExpires: nil, previous: example, now: now, calendar: calendar)
        XCTAssertEqual(shown.days, example.days)
        XCTAssertFalse(String(decoding: try shown.encoded(), as: UTF8.self).contains("readings_hidden"))
        // An entry written before the field existed reads as not hidden.
        XCTAssertNil(try WidgetSnapshot.decode(try example.encoded()).readingsHidden)
    }

    /// P2 (Codex's review of PR 109): a Privacy mode entry the keychain refuses never leaves the old scores on
    /// the widget. The old entry is removed instead, and the app tries again when it next comes to the front.
    func test_P2_aFailedHiddenWidgetWriteRemovesTheOldScores() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let now = Date(timeIntervalSince1970: 1_764_500_000)
        let visible = WidgetSnapshot.example(now: now, calendar: calendar)
        let hidden = WidgetSnapshot.make(summary: nil, todayReadinessNights: 2, nightEnd: now, read: true,
                                         ringChosen: true, wakeMinute: 450, lastSync: now, lastFullSync: now,
                                         appExpires: nil, previous: visible, now: now, calendar: calendar,
                                         readingsHidden: true)
        // A stand-in keychain: one entry, and a write that fails once, then succeeds.
        var stored: WidgetSnapshot? = visible
        var failures = 1
        func publish(_ s: WidgetSnapshot) -> WidgetWrite.Outcome {
            WidgetWrite.publish(s, previous: stored, write: { data in
                if failures > 0 { failures -= 1; return false }
                stored = try? WidgetSnapshot.decode(data)
                return true
            }, remove: { stored = nil; return true })
        }
        let first = publish(hidden)
        XCTAssertEqual(first, .removed)
        XCTAssertNil(stored, "the old scores are gone")
        XCTAssertTrue(WidgetWrite.retryOnForeground(first))
        let again = publish(hidden)
        XCTAssertEqual(again, .written)
        XCTAssertEqual(stored, hidden)
        XCTAssertFalse(WidgetWrite.retryOnForeground(again))
        XCTAssertEqual(publish(hidden), .unchanged)
        // The removal refused too: reported as failed, and tried again at the next foreground.
        stored = visible
        failures = 1
        let stuck = WidgetWrite.publish(hidden, previous: stored, write: { _ in false }, remove: { false })
        XCTAssertEqual(stuck, .failed)
        XCTAssertTrue(WidgetWrite.retryOnForeground(stuck))
        // Codex's second review: only then does the Ring tab warn, in words with no number in them, and the
        // warning goes once a later publish removes the old entry or confirms the hidden one.
        XCTAssertTrue(WidgetWrite.widgetMayShowOldScores(stuck))
        XCTAssertNil(WidgetWrite.oldScoresWarning.rangeOfCharacter(from: .decimalDigits))
        XCTAssertTrue(WidgetWrite.oldScoresWarning.contains("earlier scores"))
        var warned = WidgetWrite.widgetMayShowOldScores(stuck)
        failures = 1
        let retry = publish(hidden)                     // the write fails once more, the removal works
        XCTAssertEqual(retry, .removed)
        warned = WidgetWrite.widgetMayShowOldScores(retry)
        XCTAssertFalse(warned)
        XCTAssertNil(stored)
        let confirmed = publish(hidden)
        XCTAssertEqual(confirmed, .written)
        XCTAssertFalse(WidgetWrite.widgetMayShowOldScores(confirmed))
        XCTAssertFalse(WidgetWrite.widgetMayShowOldScores(publish(hidden)))   // unchanged: the hidden entry is there
        for outcome in [WidgetWrite.Outcome.unchanged, .written, .keptOld, .removed] {
            XCTAssertFalse(WidgetWrite.widgetMayShowOldScores(outcome))
        }
        // Not hidden: a failed write keeps the old entry, as before.
        let plain = WidgetWrite.publish(visible, previous: nil, write: { _ in false }, remove: { XCTFail(); return true })
        XCTAssertEqual(plain, .keptOld)
        XCTAssertFalse(WidgetWrite.retryOnForeground(plain))
    }

    /// Exercise foreground, keychain failure, the clock and the reload decision together. The old
    /// scores survive both failures, even when the process and its in-memory retry flag do not.
    func test_P2_firstForegroundAndUnhideAfterFailedWidgetWrites() {
        let now = Date(timeIntervalSince1970: 1_764_500_000)
        let calendar = Calendar(identifier: .gregorian)
        let visible = WidgetSnapshot.example(now: now, calendar: calendar)
        let hidden = WidgetSnapshot.make(summary: nil, todayReadinessNights: nil, nightEnd: nil, read: false,
                                         ringChosen: true, wakeMinute: 450, lastSync: nil, lastFullSync: nil,
                                         appExpires: nil, previous: visible, now: now, calendar: calendar,
                                         readingsHidden: true)
        for relaunched in [false, true] {
            var refresh = WidgetRefresh(), clock = WidgetClock(.hours12)
            var events: [String] = []
            func publish(_ snapshot: WidgetSnapshot) {
                let outcome = WidgetWrite.publish(snapshot, previous: visible, write: { _ in
                    events.append("write")
                    return false
                }, remove: {
                    events.append("remove")
                    return false
                })
                if refresh.published(outcome, hidden: snapshot.readingsHidden == true) { events.append("reload") }
            }
            func update(foreground: Bool, privacy: Bool) {
                let change = clock.now(.hours24, hidden: privacy)
                let action = refresh.update(foreground: foreground, hidden: privacy, clockReload: change.reload)
                if action.publish { publish(privacy ? hidden : visible) }
                if action.reload { events.append("reload") }
            }
            publish(hidden)
            if relaunched { refresh = WidgetRefresh() }
            update(foreground: false, privacy: true)   // locale notification before the first foreground
            XCTAssertEqual(events, ["write", "remove"])
            for _ in 1...2 {
                events = []
                update(foreground: true, privacy: true)
                XCTAssertEqual(events, ["write", "remove"])
            }
            events = []
            publish(visible)   // privacy off, old entry still identical
            update(foreground: true, privacy: false)
            publish(visible)
            XCTAssertEqual(events, ["reload"])
        }
    }

    /// The app was stopped after hiding the entry and before asking for the widget to be drawn, so the old
    /// scores are still on screen while the entry already matches. The next launch asks once, as soon as it finds the
    /// entry hidden, also in the background and when nobody opens the app.
    func test_P2_anEntryHiddenBeforeAStopIsDrawnAtTheNextLaunch() {
        let safe: [WidgetWrite.Outcome] = [.unchanged, .written]   // `.removed`: the test below, with the real writes
        for (first, failures, clockChanged) in safe.flatMap({ o in (0...2).flatMap { n in [false, true].map { (o, n, $0) } } }) {
            for opensAfter in 0...4 {   // publishes in the background before the app is opened
                var refresh = WidgetRefresh(), requests = 0
                func publish(_ outcome: WidgetWrite.Outcome) { if refresh.published(outcome, hidden: true) { requests += 1 } }
                let outcomes = Array(repeating: WidgetWrite.Outcome.failed, count: failures) + [first, .unchanged, .unchanged]
                for (n, outcome) in outcomes.enumerated() {
                    if n == opensAfter {
                        let opened = refresh.update(foreground: true, hidden: true, clockReload: clockChanged)
                        XCTAssertTrue(opened.publish)
                        XCTAssertFalse(opened.reload)
                    }
                    publish(outcome)
                    // Once in the background, where the phone may be locked, and once more after opening the app.
                    let expected = n < failures ? 0 : failures < opensAfter && opensAfter <= n ? 2 : 1
                    XCTAssertEqual(requests, expected, "\(first) \(failures) \(opensAfter) \(n)")
                    XCTAssertFalse(refresh.update(foreground: false, hidden: true, clockReload: clockChanged).reload)
                }
            }
        }
        // Hidden, shown and hidden again in one launch. The phone may be locked right after the last write, so the next
        // opening asks once more, and the one after that doesn't.
        var refresh = WidgetRefresh()
        XCTAssertTrue(refresh.update(foreground: true, hidden: true, clockReload: false).publish)
        XCTAssertTrue(refresh.published(.unchanged, hidden: true))
        XCTAssertTrue(refresh.published(.written, hidden: false))
        XCTAssertTrue(refresh.published(.written, hidden: true))
        XCTAssertFalse(refresh.published(.unchanged, hidden: true))
        XCTAssertTrue(refresh.update(foreground: true, hidden: true, clockReload: false).publish)
        XCTAssertTrue(refresh.published(.unchanged, hidden: true))
        XCTAssertFalse(refresh.update(foreground: true, hidden: true, clockReload: false).publish)
    }

    /// Every order of five events, with the real write rule. A request on a locked phone is counted as lost.
    /// Privacy mode is on and the widget still shows scores. Opening the app when the keychain works must end that,
    /// and nothing may ask for a redraw while the entry still holds scores.
    func test_P2_openingTheAppAlwaysHidesTheWidgetOnceTheKeychainWorks() throws {
        enum Event: CaseIterable { case background, backgroundRefused, open, openRefused, removedOnly, stoppedAfterWrite, clockNotice }
        let now = Date(timeIntervalSince1970: 1_764_500_000), calendar = Calendar(identifier: .gregorian)
        let visible = WidgetSnapshot.example(now: now, calendar: calendar)
        let hidden = WidgetSnapshot.make(summary: nil, todayReadinessNights: nil, nightEnd: nil, read: false,
                                         ringChosen: true, wakeMinute: 450, lastSync: nil, lastFullSync: nil,
                                         appExpires: nil, previous: visible, now: now, calendar: calendar,
                                         readingsHidden: true)
        let all = Event.allCases
        for code in 0..<Int(pow(Double(all.count), 5)) {
            var refresh = WidgetRefresh(), entry: WidgetSnapshot? = visible, showsScores = true, rest = code, trail: [Event] = []
            var requests = 0
            func ask(unlocked: Bool) {
                requests += 1
                if let entry, entry.readingsHidden != true { XCTFail("asked for the old scores: \(trail)") }
                if unlocked { showsScores = false }
            }
            func publish(write: Bool, remove: Bool, unlocked: Bool) {
                let outcome = WidgetWrite.publish(hidden, previous: entry, write: { _ in if write { entry = hidden }; return write },
                                                  remove: { if remove { entry = nil }; return remove })
                if refresh.published(outcome, hidden: true) { ask(unlocked: unlocked) }
            }
            func open(write: Bool, remove: Bool) {
                let action = refresh.update(foreground: true, hidden: true, clockReload: true)
                XCTAssertFalse(action.reload)
                if action.publish { publish(write: write, remove: remove, unlocked: true) }
            }
            for _ in 0..<5 {
                let event = all[rest % all.count]
                rest /= all.count
                trail.append(event)
                switch event {
                case .background: publish(write: true, remove: true, unlocked: false)
                case .backgroundRefused: publish(write: false, remove: false, unlocked: false)
                case .open: open(write: true, remove: true)
                case .openRefused: open(write: false, remove: false)
                case .removedOnly: publish(write: false, remove: true, unlocked: false)
                case .stoppedAfterWrite: entry = hidden; refresh = WidgetRefresh()
                case .clockNotice: XCTAssertFalse(refresh.update(foreground: false, hidden: true, clockReload: true).reload)
                }
                if event == .open, showsScores { return XCTFail("still shows scores: \(trail)") }
            }
            // Opening again and again asks once more at most.
            open(write: true, remove: true)
            let settled = requests
            for _ in 0..<2 { open(write: true, remove: true) }
            if requests != settled { return XCTFail("keeps asking: \(trail)") }
        }
    }

    /// A failed hide, then privacy off while the keychain still refuses: the redraw waits for the entry to be confirmed.
    func test_P2_showingTheScoresAgainWaitsForAConfirmedEntry() {
        var refresh = WidgetRefresh()
        XCTAssertFalse(refresh.published(.failed, hidden: true))
        XCTAssertFalse(refresh.published(.keptOld, hidden: false))
        XCTAssertTrue(refresh.published(.unchanged, hidden: false))
        XCTAssertFalse(refresh.published(.unchanged, hidden: false))
    }

    func test_P2_widgetRequestsAfterUnlockAndSuccessfulRecovery() {
        var refresh = WidgetRefresh()
        var clock = WidgetClock(.hours12)
        func requested(_ style: ClockText.Style, foreground: Bool = true) -> Bool {
            let action = refresh.update(foreground: foreground, hidden: false,
                                        clockReload: clock.now(style, hidden: false).reload)
            XCTAssertFalse(action.publish)
            return action.reload
        }
        XCTAssertFalse(requested(.hours24, foreground: false))  // before first foreground
        XCTAssertTrue(requested(.hours24))    // first unlock, even on the same clock
        XCTAssertFalse(requested(.hours24, foreground: false))
        XCTAssertTrue(requested(.hours12))
        XCTAssertFalse(requested(.hours12))
        XCTAssertTrue(requested(.hours24, foreground: false))
        XCTAssertFalse(requested(.hours24))
        XCTAssertTrue(requested(.hours12))
        XCTAssertFalse(refresh.published(.failed, hidden: true))
        XCTAssertTrue(refresh.published(.removed, hidden: true))
        let retry = refresh.update(foreground: true, hidden: true, clockReload: true)
        XCTAssertTrue(retry.publish)
        XCTAssertFalse(retry.reload)
        XCTAssertTrue(refresh.published(.written, hidden: true))
        let safe = refresh.update(foreground: true, hidden: true, clockReload: true)
        XCTAssertFalse(safe.publish)
        XCTAssertFalse(safe.reload)
        XCTAssertFalse(refresh.published(.unchanged, hidden: true))
        XCTAssertTrue(refresh.published(.written, hidden: false))
        XCTAssertFalse(refresh.published(.keptOld, hidden: false))
        XCTAssertFalse(refresh.published(.unchanged, hidden: false))
    }

    /// The hidden entry can be neither written nor its old one removed, and the phone's clock changes: the old scores
    /// are never asked to be drawn again, however often that goes on. With privacy off, one request a change.
    func test_P2_aClockChangeNeverDrawsAnEntryThatCouldNotBeHidden() {
        var clock = WidgetClock(.hours12), reloads = 0
        func comesBack(_ style: ClockText.Style, hidden: Bool) {
            if clock.now(style, hidden: hidden).reload { reloads += 1 }
        }
        for style in [ClockText.Style.hours24, .hours12, .hours24, .hours24] { comesBack(style, hidden: true) }
        XCTAssertEqual(reloads, 0)
        // Turning privacy off is handled by WidgetRefresh.published, including for an unchanged entry.
        comesBack(.hours24, hidden: false)
        XCTAssertEqual(reloads, 0)
        for (style, total) in [(ClockText.Style.hours12, 1), (.hours12, 1), (.hours24, 2), (.hours12, 3), (.hours12, 3)] {
            comesBack(style, hidden: false)
            XCTAssertEqual(reloads, total)
        }
    }
}
