// RingDiaryCoreTests: the chaos loop for two 0.5.0 parts with no screen in them (docs/CHAOS.md, rules C10
// and C11): Ask Raavu's facts and the afternoon card's day ribbon. A seeded loop feeds them nights and
// hours a damaged or odd history can hold (missing values, nights longer asleep than in bed, bedtimes past
// midnight or out of range, the same night twice, days outside the window, minus steps, huge hours) and
// checks that what the person reads is still true. All data here is made up.
//
// CHAOS_ROUNDS and CHAOS_SEED (environment) run a longer or different loop, as in RingKit's ChaosLoopTests.
import Foundation
@testable import RingDiaryCore
import XCTest

final class AskRibbonChaosTests: XCTestCase {
    private var rounds: Int { (Int(ProcessInfo.processInfo.environment["CHAOS_ROUNDS"] ?? "") ?? 40) * 25 }
    private var seed: UInt64 { UInt64(ProcessInfo.processInfo.environment["CHAOS_SEED"] ?? "") ?? 20_261_218 }

    static let locales = ["en_GB", "en_US", "fr_FR", "ja_JP", "ml_IN"].map(Locale.init(identifier:))
    static let queries: [AskQuery] = AskPeriod.allCases.map(AskQuery.sleep) + TagKind.allCases.map(AskQuery.tag)
        + [.improveSleep] + AskTopic.comparisons.map { AskQuery(topic: $0) }

    // MARK: C10 Ask Raavu's facts

    /// C10: whatever the nights hold, the facts can be worked out and say nothing untrue on their face: no
    /// minus sign, no "nan", every clock a real time of day, every "h m" under 60 minutes, never more time
    /// asleep than in bed, a night count no bigger than the period, and at most six lines.
    func test_chaosLoop_askFactsStayTrueWhateverTheNightsHold() {
        var rng = Rng(seed)
        var broken: [String] = []
        for round in 0..<rounds {
            let today = IsoDay.iso(IsoDay.days("2026-12-16")! + Int(rng.next() % 60) - 30)!
            let nights = Self.nights(today: today, rng: &rng)
            let tags = Self.tags(today: today, rng: &rng)
            let lastNightIn = rng.next() % 2 == 0
            let query = Self.queries[Int(rng.next() % UInt64(Self.queries.count))]
            let locale = Self.locales[Int(rng.next() % UInt64(Self.locales.count))]
            let facts = AskRaavu.facts(for: query, nights: nights, tags: tags, today: today,
                                       lastNightIn: lastNightIn, locale: locale)
            for problem in Self.problems(facts, query: query) {
                broken.append("round \(round) \(query.label) \(locale.identifier) \(today): \(problem)")
            }
        }
        XCTAssertTrue(broken.isEmpty, "\(broken.count) untrue facts, e.g.\n" + broken.prefix(5).joined(separator: "\n"))
    }

    /// Finding 4 (docs/CHAOS.md): a night with more time asleep than in bed (the ring's stages can add up
    /// to more than the night's length; the app keeps nights up to twice their length plus an hour) was
    /// used as it was, so an answer could read "Time asleep: 9 h, out of 6 h in bed".
    func test_finding4_aNightLongerAsleepThanInBedIsLeftOut() {
        let today = "2026-12-16"
        let day = IsoDay.iso(IsoDay.days(today)!)!
        let bad = AskNight(day: day, asleepMinutes: 540, inBedMinutes: 360, bedtimeMinute: 23 * 60, wakeMinute: 5 * 60,
                           restingHR: 58)
        let facts = AskRaavu.facts(for: .sleep(.lastNight), nights: [bad], tags: DayTagLog(), today: today,
                                   lastNightIn: true, locale: Locale(identifier: "en_GB"))
        XCTAssertEqual(facts.lines.count, 1, facts.plain)
        XCTAssertTrue(facts.plain.hasSuffix("there are no nights to count."), facts.plain)
        // As long asleep as in bed is a real night.
        var whole = bad
        whole.asleepMinutes = 360
        let kept = AskRaavu.facts(for: .sleep(.lastNight), nights: [whole], tags: DayTagLog(), today: today,
                                  lastNightIn: true, locale: Locale(identifier: "en_GB"))
        XCTAssertTrue(kept.plain.contains("1 night recorded"), kept.plain)
    }

    /// Finding 4 across every answer (Codex's review): seven Late meal nights longer asleep than in bed are
    /// left out of the tag comparison and the ideas too, not only the sleep figures, so neither the Late meal
    /// answer nor "How can I sleep better?" rests on them. As long asleep as in bed still counts.
    func test_finding4_damagedNightsDriveNoTagComparisonOrIdea() {
        let today = "2026-12-16", t = IsoDay.days(today)!
        func world(lateMealAsleep: Int) -> (nights: [AskNight], tags: DayTagLog) {
            var tags = DayTagLog(), nights: [AskNight] = []
            for i in 1...21 {
                let tagDay = IsoDay.iso(t - i - 1)!, night = IsoDay.iso(t - i)!
                let late = i <= 7
                if late { tags.toggle(.lateMeal, on: tagDay) } else { tags.toggleNothing(on: tagDay) }
                nights.append(AskNight(day: night, asleepMinutes: late ? lateMealAsleep : 465,
                                       inBedMinutes: late ? 360 : 480, bedtimeMinute: 23 * 60,
                                       wakeMinute: late ? 5 * 60 : 7 * 60, restingHR: 58))
            }
            return (nights, tags)
        }
        func answers(_ w: (nights: [AskNight], tags: DayTagLog)) -> (tag: AskFacts, improve: AskFacts) {
            (AskRaavu.facts(for: .tag(.lateMeal), nights: w.nights, tags: w.tags, today: today, lastNightIn: true),
             AskRaavu.facts(for: .improveSleep, nights: w.nights, tags: w.tags, today: today, lastNightIn: true))
        }
        let damaged = answers(world(lateMealAsleep: 540))
        XCTAssertFalse(damaged.tag.plain.hasPrefix("Comparing"), damaged.tag.plain)
        // The seven Late meal taps are still in the log: the answer says their nights are not usable, never
        // that the tag was not tapped (Codex's review).
        XCTAssertTrue(damaged.tag.plain.hasPrefix("No Late meal days have a usable night afterward in the last 30 days."),
                      damaged.tag.plain)
        XCTAssertFalse(damaged.tag.plain.contains("not tagged"), damaged.tag.plain)
        // The steady answer counts the nights it used: 14, not 21.
        XCTAssertTrue(damaged.improve.plain.contains("Your 14 usable nights in the last 30 days look steady"),
                      damaged.improve.plain)
        XCTAssertFalse(damaged.improve.plain.contains("Late meal"), damaged.improve.plain)
        XCTAssertFalse(damaged.improve.plain.contains("late meal"), damaged.improve.plain)
        // A tag with no taps at all still says so.
        let never = AskRaavu.facts(for: .tag(.travel), nights: world(lateMealAsleep: 540).nights,
                                   tags: world(lateMealAsleep: 540).tags, today: today, lastNightIn: true)
        XCTAssertTrue(never.plain.hasPrefix("You have not tagged Travel on any day of the last 30 days yet."), never.plain)
        // One Travel day followed by 361 minutes asleep in 360 in bed: tapped, but no usable night.
        var one = world(lateMealAsleep: 360)
        one.tags.toggle(.travel, on: IsoDay.iso(t - 3)!)
        if let k = one.nights.firstIndex(where: { $0.day == IsoDay.iso(t - 2)! }) {
            one.nights[k].asleepMinutes = 361; one.nights[k].inBedMinutes = 360
        }
        let travel = AskRaavu.facts(for: .tag(.travel), nights: one.nights, tags: one.tags, today: today, lastNightIn: true)
        XCTAssertTrue(travel.plain.hasPrefix("No Travel days have a usable night afterward"), travel.plain)
        // The equality case: 6 h asleep in 6 h in bed is a real night, and the comparison and idea stay.
        let whole = answers(world(lateMealAsleep: 360))
        XCTAssertTrue(whole.tag.plain.hasPrefix("Comparing"), whole.tag.plain)
        XCTAssertTrue(whole.improve.plain.contains("After days you tagged Late meal"), whole.improve.plain)
        // A night with time in bed but no time asleep still counts for the tag comparison.
        var noStages = world(lateMealAsleep: 360)
        for k in noStages.nights.indices { noStages.nights[k].asleepMinutes = nil }
        XCTAssertTrue(answers(noStages).tag.plain.hasPrefix("Comparing"), answers(noStages).tag.plain)
    }

    static func problems(_ facts: AskFacts, query: AskQuery) -> [String] {
        var out: [String] = []
        let text = ([facts.plain] + facts.numbers).joined(separator: " ").replacingOccurrences(of: Wording.unitGap, with: " ")
        if facts.title.isEmpty { out.append("no title") }
        if facts.lines.isEmpty || facts.lines.count > 6 { out.append("\(facts.lines.count) lines") }
        if facts.lines.contains(where: { $0.trimmingCharacters(in: .whitespaces).isEmpty }) { out.append("an empty line") }
        for bad in ["nan", "inf", "Optional"] where text.lowercased().contains(bad.lowercased()) && !text.contains("info") {
            out.append("says \(bad): \(text)")
        }
        if text.range(of: #"(^|[\s(:])-\d"#, options: .regularExpression) != nil
            || text.range(of: #"−\d"#, options: .regularExpression) != nil { out.append("a minus number: \(text)") }
        for m in matches(#"\b(\d{1,2}):(\d{2})\b"#, text) where Int(m[1])! > 23 || Int(m[2])! > 59 {
            out.append("clock \(m[0]): \(text)")
        }
        for m in matches(#"(\d+) h (\d+) m"#, text) where Int(m[2])! > 59 { out.append("\(m[0]): \(text)") }
        // "Average time asleep: A, out of B in bed."
        for m in matches(#"ime asleep: ([0-9hm ]+), out of ([0-9hm ]+) in bed"#, text) {
            if let a = minutes(m[1]), let b = minutes(m[2]), a > b { out.append("asleep \(m[1]) > in bed \(m[2])") }
        }
        if query.topic == .sleep, let m = matches(#"(\d+) nights? recorded"#, text).first {
            let n = Int(m[1])!
            let cap = query.period == .last30Days ? AskRaavu.windowDays : query.period == .lastNight ? 1 : 7
            if n < 1 || n > cap { out.append("\(n) nights for \(query.label)") }
        }
        return out
    }

    static func minutes(_ s: String) -> Int? {
        var total = 0, any = false
        for m in matches(#"(\d+) (h|m)"#, s) { total += Int(m[1])! * (m[2] == "h" ? 60 : 1); any = true }
        return any ? total : nil
    }

    static func matches(_ pattern: String, _ text: String) -> [[String]] {
        let re = try! NSRegularExpression(pattern: pattern)
        let ns = text as NSString
        return re.matches(in: text, range: NSRange(location: 0, length: ns.length)).map { m in
            (0..<m.numberOfRanges).map { m.range(at: $0).location == NSNotFound ? "" : ns.substring(with: m.range(at: $0)) }
        }
    }

    /// Up to 45 nights around `today`, some of them odd.
    static func nights(today: String, rng: inout Rng) -> [AskNight] {
        let t = IsoDay.days(today)!
        var out: [AskNight] = []
        for _ in 0..<Int(rng.next() % 46) {
            let d = t - Int(rng.next() % 40) + 2
            func maybe(_ v: Int) -> Int? { rng.next() % 12 == 0 ? nil : v }
            let inBed = Int(rng.next() % 4 == 0 ? rng.next() % 1200 : 300 + rng.next() % 300)
            var asleep = inBed - Int(rng.next() % 90)
            switch rng.next() % 10 {
            case 0: asleep = inBed + Int(rng.next() % 300)          // longer asleep than in bed
            case 1: asleep = -Int(rng.next() % 60)                  // nothing or less
            default: break
            }
            var bed = Int((21 * 60 + rng.next() % 300) % 1440)
            if rng.next() % 15 == 0 { bed = Int(rng.next() % 4000) - 1000 }   // out of range
            let wake = (bed + inBed) % 1440
            let day = rng.next() % 30 == 0 ? "not-a-day" : (IsoDay.iso(d) ?? "")
            out.append(AskNight(day: day, asleepMinutes: maybe(asleep), inBedMinutes: maybe(inBed),
                                bedtimeMinute: maybe(bed), wakeMinute: maybe(wake),
                                restingHR: rng.next() % 5 == 0 ? nil : 45 + Double(rng.next() % 30),
                                steps: maybe(Int(rng.next() % 30_000) - 200), readiness: readiness(&rng)))
        }
        return out
    }

    /// Readiness from some of its parts, scored one way or another; now and then none.
    static func readiness(_ rng: inout Rng) -> AskReadiness? {
        var parts: [(name: String, value: Int)] = []
        for name in ["resting_hr", "hrv", "temperature", "sleep"] where rng.next() % 8 != 0 {
            parts.append((name, Int(rng.next() % 101)))
        }
        let own: Set<String> = rng.next() % 3 == 0 ? ["sleep_hours"] : []
        let score = Int(rng.next() % 101)
        return ScorePoints.compute(score: score, parts: parts).map {
            AskReadiness(points: $0, basis: ScoreBasis(parts: Set(parts.map(\.name)), own: own,
                                                      scoreWithOnly: own.isEmpty ? [:] : [own: score, []: Int(rng.next() % 101)]))
        }
    }

    static func tags(today: String, rng: inout Rng) -> DayTagLog {
        var log = DayTagLog()
        let t = IsoDay.days(today)!
        for d in (t - 35)...t {
            guard let iso = IsoDay.iso(d) else { continue }
            switch rng.next() % 6 {
            case 0: break
            case 1: log.toggleNothing(on: iso)
            default:
                for _ in 0..<(1 + Int(rng.next() % 2)) {
                    log.toggle(TagKind.allCases[Int(rng.next() % UInt64(TagKind.allCases.count))], on: iso)
                }
            }
        }
        return log
    }

    // MARK: C11 the day ribbon

    /// C11: whatever the hours hold, the ribbon is drawn or left out cleanly: no ribbon without 24 hours a
    /// side or with "now" off the drawn hours; never a minus hour; a "busiest" label only on the biggest
    /// hour, and only when it beat the usual; the band runs 06:00 to "now" in order; the shared scale holds
    /// every drawn hour; and the spoken sentence gives the real total and real times of day.
    func test_chaosLoop_theDayRibbonStaysTrueWhateverTheHoursHold() {
        var rng = Rng(seed &+ 1)
        var broken: [String] = []
        for round in 0..<rounds * 4 {
            func hours() -> [Int] {
                let n = rng.next() % 20 == 0 ? Int(rng.next() % 30) : 24
                return (0..<n).map { _ in
                    switch rng.next() % 12 {
                    case 0: return -Int(rng.next() % 500)
                    case 1: return Int(rng.next() % 30_000)
                    case 2, 3: return 0
                    default: return Int(rng.next() % 2_000)
                    }
                }
            }
            let today = hours(), usual = hours()
            let through = Int(rng.next() % 28) - 2
            let r = TodayMoment.ribbon(todayHourly: today, usualHourly: usual, throughHour: through)
            let drawable = today.count == 24 && usual.count == 24 && TodayMoment.ribbonHours.contains(through)
            guard let r else {
                if drawable { broken.append("round \(round): no ribbon for good hours") }
                continue
            }
            if !drawable { broken.append("round \(round): a ribbon for \(today.count)/\(usual.count) hours at \(through)") }
            if r.today.contains(where: { $0 < 0 }) || r.usual.contains(where: { $0 < 0 }) { broken.append("round \(round): a minus hour") }
            if let p = r.todayPeak {
                if r.today.contains(where: { $0 > r.today[p] }) { broken.append("round \(round): today's label is not on the biggest hour") }
                if r.today[p] <= r.usual[p] || !TodayMoment.ribbonHours.contains(p) { broken.append("round \(round): today's label at \(p)") }
            }
            if let p = r.usualPeakAhead {
                if r.usual.contains(where: { $0 > r.usual[p] }) { broken.append("round \(round): the usual label is not on the biggest hour") }
                if p <= r.throughHour { broken.append("round \(round): the usual label is not ahead") }
            }
            for side in [r.today, r.usual] {
                let points = TodayMoment.ribbonPoints(side, throughHour: side == r.today ? r.throughHour : TodayMoment.ribbonHours.upperBound)
                let xs = points.map(\.x)
                if xs != xs.sorted() || xs.first != 6 || (xs.last ?? 0) > 22 { broken.append("round \(round): band x \(xs.prefix(3))…\(xs.suffix(2))") }
                if points.contains(where: { $0.steps > r.scale || $0.steps < 0 }) { broken.append("round \(round): a point off the scale") }
            }
            let summary = TodayMoment.ribbonSummary(r).replacingOccurrences(of: ",", with: "")
            let total = r.today.reduce(0, +)
            if !summary.hasPrefix("\(total) steps by ") { broken.append("round \(round): summary \(summary.prefix(40))") }
            for m in Self.matches(#"(\d{2}):(\d{2})"#, summary) where Int(m[1])! > 23 || m[2] != "00" {
                broken.append("round \(round): time \(m[0]) in \(summary)")
            }
            if summary.contains("-") { broken.append("round \(round): a minus in \(summary)") }
        }
        XCTAssertTrue(broken.isEmpty, "\(broken.count) ribbon faults, e.g.\n" + broken.prefix(5).joined(separator: "\n"))
    }
}

/// splitmix64, so a failure replays from its seed.
struct Rng: RandomNumberGenerator {
    private var state: UInt64
    init(_ seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
