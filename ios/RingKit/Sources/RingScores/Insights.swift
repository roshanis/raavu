// RingScores: one plain line per score, the same fixed sentences the Mac's dashboard shows, and the
// status line under Readiness's HRV and resting heart rate contributors.
// Source of truth: scores.insights and scores.range_text (docs/SCORES.md "The one-line explanations"
// and "Normal range"). Wellness wording only.
import Foundation
import RingTime

/// What the morning note and the Sleep line say about tonight's bedtime (`Scores.bedtimeHint`). Phone only:
/// the iPhone's "Tonight's bedtime" line never points another way, and the Mac's dashboard has no such line.
public enum BedtimeHint: Equatable, Sendable {
    /// Neither speaks of tonight's bedtime.
    case none
    /// An earlier night than last night: the note's "An earlier night tonight may help.", or a Sleep line
    /// held back by a short night or low REM (on a night of 9 hours or less) or by a late or irregular
    /// bedtime.
    case earlier
    /// The note's "Going to bed around your usual time tonight may help."
    case usualTime
}

/// One line per score.
public struct Insights: Equatable, Sendable {
    public var sleep: String
    public var readiness: String
    public var activity: String

    public init(sleep: String, readiness: String, activity: String) {
        self.sleep = sleep
        self.readiness = readiness
        self.activity = activity
    }
}

extension Scores {
    /// `scores._flagged`: the Readiness sentence when a 7-night average is outside its normal range in
    /// the direction that lowers Readiness; nil otherwise.
    static func flaggedSentence(_ ranges: ReadinessRanges?) -> String? {
        let hrvLow = ranges?.hrv.state == .below
        let restingHigh = ranges?.restingHR.state == .above
        if hrvLow && restingHigh {
            return " Your 7-night HRV average is below your usual range, and your resting heart rate"
                + " average is above it."
        }
        if hrvLow { return " Your 7-night HRV average is below your usual range." }
        if restingHigh { return " Your 7-night resting heart rate average is above your usual range." }
        return nil
    }

    /// The Readiness contributors `flaggedSentence` names, by part name: "hrv" when the 7-night HRV
    /// average is below its normal range, "resting_hr" when the resting heart rate average is above it.
    /// A card shows these among its visible rows, so the bar the line talks about is never hidden.
    public static func flaggedParts(_ ranges: ReadinessRanges?) -> [String] {
        var out: [String] = []
        if ranges?.hrv.state == .below { out.append(NormalRangeKind.hrv.partName) }
        if ranges?.restingHR.state == .above { out.append(NormalRangeKind.restingHR.partName) }
        return out
    }

    /// `scores.RANGE_UNTIL`.
    static let rangeUntil = " Until then this compares last night with your 14-day average."

    /// `f"{x:.1f}"`: one decimal, correctly rounded from the exact binary value, as Python does.
    static func oneDecimal(_ x: Double) -> String { String(format: "%.1f", x) }

    /// `scores._tenth`: x at one decimal, rounded down (direction -1) or up (+1) rather than to the
    /// nearest. Decided on the printed number: `oneDecimal(x)`, then one step if that went the wrong way.
    static func tenth(_ x: Double, _ direction: Int) -> String {
        let s = oneDecimal(x)
        guard let v = Double(s) else { return s }
        if direction < 0 && v > x { return oneDecimal(v - 0.1) }
        if direction > 0 && v < x { return oneDecimal(v + 0.1) }
        return s
    }

    /// "Learning your usual range: 3 of 28 nights": under a contributor, and under Readiness at the top of Today.
    public static func learningText(nights: Int) -> String {
        "Learning your usual range: \(nights) of \(rangeLearnNights) nights"
    }

    /// `scores.range_text`: the line under the HRV or resting heart rate contributor (`status` is
    /// `readiness.ranges[kind]`, with its method). Nil when last night's value is missing.
    public static func rangeText(_ kind: NormalRangeKind, _ status: NormalRangeStatus?) -> String? {
        guard let status else { return nil }
        let unit = kind == .hrv ? "ms" : "bpm"
        switch status.state {
        case .missing:
            return nil
        case .below, .within, .above:
            guard let avg7 = status.avg7, let low = status.low, let high = status.high else { return nil }
            var avg = oneDecimal(avg7), lo = oneDecimal(low), hi = oneDecimal(high)
            // When the average and the edge it is outside would print the same number, the edge is
            // rounded towards the range's inside, and if that is not enough the average away from it
            // (scores.range_text).
            if status.state == .below && avg == lo {
                lo = tenth(low, 1)
                if lo == avg { avg = tenth(avg7, -1) }
            } else if status.state == .above && avg == hi {
                hi = tenth(high, -1)
                if hi == avg { avg = tenth(avg7, 1) }
            }
            let word: String
            var suffix = ""
            if kind == .restingHR && status.state != .within {
                let half = (status.half ?? 0) > 0 ? status.half! : (high - low) / 2.0
                if status.state == .below {
                    if asksAboutRingFit(status) {
                        word = "Lower than"
                        suffix = ". Check ring fit if unexpected."
                    } else {
                        word = "Slightly below"
                    }
                } else {
                    let dist = half > 0 ? (avg7 - high) / half : 0.0
                    word = dist <= rangeLowRHRGrace ? "Slightly above" : "Higher than"
                }
            } else {
                word = status.state == .below ? "Below" : (status.state == .above ? "Above" : "Within")
            }
            return "\(word) your usual range \u{00B7} 7-night average \(avg) \(unit) "
                + "(usual \(lo)\u{2013}\(hi))\(suffix)"
        case .learning:
            var text: String
            if let nights = status.learnedNights {
                text = learningText(nights: nights) + "."
            } else {
                text = "Needs \(rangeMinRecent) of the last \(rangeRecentDays) nights for a 7-night average "
                    + "(\(status.recentNights) so far)."
            }
            if status.method == .fourteenDay { text += rangeUntil }
            return text
        }
    }

    /// A resting heart rate average so far below its normal range that `rangeText` says "Check ring fit".
    public static func asksAboutRingFit(_ restingHR: NormalRangeStatus) -> Bool {
        guard restingHR.state == .below, let avg7 = restingHR.avg7, let low = restingHR.low, let high = restingHR.high
        else { return false }
        let half = (restingHR.half ?? 0) > 0 ? restingHR.half! : (high - low) / 2.0
        return half > 0 && (low - avg7) / half > rangeLowRHRGrace
    }

    static let readinessNames: [String: String] = [
        "resting_hr": "resting heart rate", "hrv": "HRV balance", "temperature": "skin temperature",
        "sleep": "previous night's sleep", "activity_balance": "activity balance",
    ]

    /// The Sleep line's last sentence when a short night or low REM holds the score back, never after a
    /// night over 9 hours (`scores.insights`).
    public static let earlierBedtime = "Aim for an earlier bedtime tonight."

    /// The Sleep line's words for a timing contributor that holds the score back (`scores.insights`).
    public static let lateOrIrregularBedtime = "late or irregular bedtime"

    /// The contributors the Sleep line names as holding the score back (`scores.insights`): of the two
    /// weakest (the first of equal ones), those under 80, weakest first.
    public static func sleepLowParts(_ sleep: Score) -> [ScorePart] {
        Py.stableSorted(sleep.parts, by: \.value).prefix(2).filter { $0.value < 80 }
    }

    /// What the morning note and the Sleep line say about tonight's bedtime, for the iPhone's "Tonight's
    /// bedtime" line. The note's usual-bedtime suggestion comes first, then its earlier-night one, then a
    /// Sleep line held back by a short night, low REM or a late or irregular bedtime: the parts
    /// `sleepLowParts` gives, so only with a sleep record and a score, as the line needs. After a night
    /// over 9 hours only the bedtime's timing counts, as the line then leaves out its last sentence.
    /// `sleepRecord` is the night the scores were computed from, as for `insights`.
    public static func bedtimeHint(noteSuggestion: String, sleep: Score, sleepRecord: SleepRecord?) -> BedtimeHint {
        switch noteSuggestion {
        case NoteFacts.usualBedtime: return .usualTime
        case NoteFacts.earlierNight: return .earlier
        default: break
        }
        guard let raw = sleepRecord, sleep.score != nil else { return .none }
        let asleep = asleepMinutes(stageMinutes(raw.stages))
        return sleepLowParts(sleep).contains {
            $0.name == "timing" || (asleep <= 540 && ($0.name == "rem" || $0.name == "total"))
        } ? .earlier : .none
    }

    /// `scores.READINESS_CAPPED`: Readiness's first sentence on a capped day with a score of 85 or more.
    /// No band word, so it never sits next to a different band label (docs/SCORES.md D5).
    public static let readinessCapped = "Go steady today: normal day, don't overreach."

    /// `scores.insights`: `sleepRecord` is the night the scores were computed from (the Mac passes
    /// `store.sleep_for_day`, the same record as `day.metrics.sleep`). `bodySignals` is the morning
    /// note's body rule for the same day (`NoteFacts.bodySignals`), which caps Readiness's first
    /// sentence like a flagged range.
    public static func insights(_ day: DailyScores, sleepRecord: SleepRecord?,
                                bodySignals: Bool = false) -> Insights {
        let sleepLine: String
        let mins = stageMinutes(sleepRecord?.stages ?? [])
        let unreadable = mins.keys.contains { !["light", "deep", "rem", "awake"].contains($0) }
        if sleepRecord != nil, day.sleep.score != nil {
            let asleep = asleepMinutes(mins)
            func why(_ k: String) -> String {
                switch k {
                case "total":
                    return asleep > 540
                        ? "long night (\(hm(asleep)) vs 7\u{2013}9h target)"
                        : "short night (\(hm(asleep)) vs 7h+ target)"
                case "rem": return "low REM (\(mins["rem"] ?? 0) min)"
                case "deep": return "little deep sleep (\(mins["deep"] ?? 0) min)"
                case "efficiency": return unreadable ? "low sleep efficiency" : "lots of time awake in bed"
                case "restfulness": return "restless night"
                case "timing": return lateOrIrregularBedtime
                default: return k
                }
            }
            let lowParts = sleepLowParts(day.sleep)
            let lows = lowParts.map { why($0.name) }
            var line = "\(hm(asleep)) asleep. "
            line += lows.isEmpty ? "Solid on every contributor." : "Held back by " + lows.joined(separator: " and ") + "."
            // Never after a night over 9 hours, whichever part is low (`scores.insights`).
            if asleep <= 540, lowParts.contains(where: { $0.name == "rem" || $0.name == "total" }) {
                line += " " + earlierBedtime
            }
            if unreadable {
                line += " Efficiency uses the full time in bed, including unreadable minutes."
            }
            sleepLine = line
        } else if unreadable {
            sleepLine = "The ring recorded a session, but some stages were unreadable and no sleep could be confirmed."
        } else {
            sleepLine = "No sleep recorded. Wear the ring overnight and sync in the morning."
        }

        let r = day.readiness
        let readinessLine: String
        if let score = r.score {
            let flagged = flaggedSentence(r.ranges)
            // A flagged range or the note's body rule: never "Good to go.", whatever the score
            // (scores.insights).
            let capped = flagged != nil || bodySignals
            var msg = score < 70 ? "Take it a bit easier today." : score < 85 ? "Fair: normal day, don't overreach."
                : capped ? readinessCapped : "Good to go."
            let have = Set(r.parts.map(\.name))
            if r.calibrating {
                let n = min(r.nights, minBaselineNights)
                msg += " Calibrating: \(n) of \(minBaselineNights) nights of baseline so far; resting HR, HRV"
                    + " and temperature join once it's complete."
            } else if !have.contains("resting_hr") && !have.contains("hrv") {
                msg += " Resting HR and HRV weren't recorded last night."
            } else if let flagged {
                msg += flagged
            } else if let low = r.parts.min(by: { $0.value < $1.value }) {
                msg += " Weakest contributor: \(readinessNames[low.name] ?? low.name) (\(low.value))."
            }
            readinessLine = msg
        } else {
            readinessLine = "No readiness yet: needs a night of sleep data."
        }

        let activityLine: String
        if day.activity.score != nil, let steps = day.metrics.steps {
            let left = max(0, 10000 - steps)
            // 10,000 is the Activity score's fixed reference, not the day's target (that follows Readiness,
            // 0.5.2, issue 23), so this line names it as the score's and sets no goal of its own.
            activityLine = "\(Py.grouped(steps)) steps"
                + (left != 0 ? ". The Activity score's steps part is full at 10,000."
                             : ": the Activity score's steps part is full.")
        } else {
            activityLine = "No activity data for this day."
        }
        return Insights(sleep: sleepLine, readiness: readinessLine, activity: activityLine)
    }
}
