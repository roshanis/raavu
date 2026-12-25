// RingScores: the morning note's facts and the plain note written from them.
// Source of truth: note_facts.py (compute, plain_sentences, body_sentence, plain_text,
// fixed_sentence) and docs/ACCURACY.md "The morning note". Only the sleep record's start and end
// are used, never its stages. Fixed wellness sentences; nothing here is sent anywhere.
import RingTime

/// The facts for one wake day (`bundle["facts"]`). Nil means the fact does not apply.
public struct NoteFacts: Equatable, Sendable {
    /// "learning" (under 7 valid nights before), "early" (7 to 13) or "settled" (14 or more).
    public var dataStage: String
    /// "recorded", "partial" (under 3 hours), "unclear" (over 16 hours) or "missing".
    public var lastNight: String
    public var shortNight: Bool?
    /// "shorter", "about the same" or "longer".
    public var nightLengthVsUsual: String?
    /// "earlier", "about the same" or "later".
    public var bedtimeVsUsual: String?
    /// "recorded" or "not recorded".
    public var stepsYesterday: String
    /// "fewer", "about the same" or "more".
    public var stepsYesterdayVsUsual: String?
    public var bodySignals: Bool
    /// `earlierNight`, `usualBedtime` or "none".
    public var suggestion: String

    /// `suggestion` when the note ends "An earlier night tonight may help."
    public static let earlierNight = "earlier_night"
    /// `suggestion` when the note ends "Going to bed around your usual time tonight may help."
    public static let usualBedtime = "usual_bedtime"

    public init(dataStage: String, lastNight: String, shortNight: Bool?, nightLengthVsUsual: String?,
                bedtimeVsUsual: String?, stepsYesterday: String, stepsYesterdayVsUsual: String?,
                bodySignals: Bool, suggestion: String) {
        self.dataStage = dataStage
        self.lastNight = lastNight
        self.shortNight = shortNight
        self.nightLengthVsUsual = nightLengthVsUsual
        self.bedtimeVsUsual = bedtimeVsUsual
        self.stepsYesterday = stepsYesterday
        self.stepsYesterdayVsUsual = stepsYesterdayVsUsual
        self.bodySignals = bodySignals
        self.suggestion = suggestion
    }
}

/// The note's display values (`bundle["values"]`), already as text. Nil when not set.
public struct NoteValues: Equatable, Sendable {
    public var bedtime: String?
    public var wakeTime: String?
    public var nightLength: String?
    public var usualNightLength: String?
    public var usualBedtime: String?
    public var stepsYesterday: String?

    public init(bedtime: String? = nil, wakeTime: String? = nil, nightLength: String? = nil,
                usualNightLength: String? = nil, usualBedtime: String? = nil, stepsYesterday: String? = nil) {
        self.bedtime = bedtime
        self.wakeTime = wakeTime
        self.nightLength = nightLength
        self.usualNightLength = usualNightLength
        self.usualBedtime = usualBedtime
        self.stepsYesterday = stepsYesterday
    }
}

/// The body-signal numbers behind `bodySignals`, each rounded to two decimals.
public struct NoteBodyInputs: Equatable, Sendable {
    public var restingHR: Double
    public var restingHRUsual: Double
    public var tempNight: Double
    public var tempNightUsual: Double

    public init(restingHR: Double, restingHRUsual: Double, tempNight: Double, tempNightUsual: Double) {
        self.restingHR = restingHR
        self.restingHRUsual = restingHRUsual
        self.tempNight = tempNight
        self.tempNightUsual = tempNightUsual
    }
}

/// Values kept on the device only (`bundle["local"]`).
public struct NoteLocal: Equatable, Sendable {
    public var baselineNights: Int
    public var nightsRecorded: Int
    public var nightsRecordedText: String
    public var bodyInputs: NoteBodyInputs?

    public init(baselineNights: Int, nightsRecorded: Int, nightsRecordedText: String, bodyInputs: NoteBodyInputs?) {
        self.baselineNights = baselineNights
        self.nightsRecorded = nightsRecorded
        self.nightsRecordedText = nightsRecordedText
        self.bodyInputs = bodyInputs
    }
}

/// `note_facts.compute`'s bundle for one wake day.
public struct NoteBundle: Equatable, Sendable {
    public var day: RingDay
    public var facts: NoteFacts
    public var values: NoteValues
    public var local: NoteLocal

    public init(day: RingDay, facts: NoteFacts, values: NoteValues, local: NoteLocal) {
        self.day = day
        self.facts = facts
        self.values = values
        self.local = local
    }
}

public enum MorningNote {
    public static let minNightMinutes = 180       // a valid night: 3 to 16 hours, inclusive
    public static let maxNightMinutes = 960
    public static let windowDays = 28             // prior nights: wake days today-1 ... today-28
    public static let baselineMax = 14            // "usual" uses the most recent 14 valid prior nights
    public static let earlyAt = 7                 // comparisons start at 7 valid prior nights
    public static let settledAt = 14              // and are called settled at 14
    public static let shortNightMinutes = 360     // fixed short-night rule, allowed from night 1
    public static let lengthDiffMinutes = 45
    public static let bedtimeDiffMinutes = 45
    public static let stepsFewer = 0.75
    public static let stepsMore = 1.25
    public static let stepsMinDays = 7
    public static let stepsWindow = (2, 15)       // steps "usual": days today-2 ... today-15
    public static let bodyRHRBpm = 5.0
    public static let bodyTempC = 0.5

    /// "6h 55m".
    public static func formatLength(_ minutes: Int) -> String { Scores.hm(minutes) }

    struct Night {
        var start: WallMinute
        var end: WallMinute
        var length: Int
        var metrics: DayMetrics
    }

    static func night(_ m: DayMetrics) -> Night? {
        guard let sl = m.sleep else { return nil }
        return Night(start: sl.start, end: sl.end, length: sl.lengthMinutes, metrics: m)
    }

    static func valid(_ n: Night?) -> Bool {
        guard let n else { return false }
        return n.length >= minNightMinutes && n.length <= maxNightMinutes
    }

    /// Minutes after noon, so 23:50 and 00:10 are 20 minutes apart.
    static func afterNoon(_ t: WallMinute) -> Int { Py.floorMod(t.hour * 60 + t.minute - 720, 1440) }

    static func clock(_ x: Int) -> String {
        let m = Py.floorMod(x + 720, 1440)
        return Py.pad2(m / 60) + ":" + Py.pad2(m % 60)
    }

    static func hhmm(_ t: WallMinute) -> String { Py.pad2(t.hour) + ":" + Py.pad2(t.minute) }

    static func compare(_ diff: Int, _ lo: Int, _ hi: Int, _ words: (String, String, String)) -> String {
        if diff <= lo { return words.0 }
        if diff >= hi { return words.2 }
        return words.1
    }

    /// `note_facts.compute(db, today)`. `metricsFor` gives each day's `DayMetrics`; the note reads
    /// only the sleep record's start and end, the steps, and the night's resting heart rate and
    /// temperature (the same values `store.day_metrics` gives for that night).
    public static func compute(today: RingDay, metricsFor: (RingDay) -> DayMetrics) -> NoteBundle {
        func metrics(_ back: Int) -> DayMetrics? { today.adding(days: -back).map(metricsFor) }
        let tonight = night(metricsFor(today))
        var prior: [Night] = []                   // valid prior nights, newest first
        for i in 1...windowDays {
            if let m = metrics(i), let n = night(m), valid(n) { prior.append(n) }
        }
        let baseline = Array(prior.prefix(baselineMax))
        let nb = prior.count
        let stage = nb < earlyAt ? "learning" : (nb < settledAt ? "early" : "settled")

        let last: String
        if let t = tonight {
            last = t.length < minNightMinutes ? "partial" : (t.length > maxNightMinutes ? "unclear" : "recorded")
        } else {
            last = "missing"
        }

        var values = NoteValues()
        if let t = tonight, last == "recorded" || last == "partial" {
            values.bedtime = hhmm(t.start)
            values.wakeTime = hhmm(t.end)
        }

        var short: Bool?
        var lengthVs: String?
        var bedVs: String?
        if let t = tonight, last == "recorded" {
            values.nightLength = formatLength(t.length)
            short = t.length < shortNightMinutes
            if stage != "learning",
               let medLen = Py.median(baseline.map(\.length)), let usualLen = Py.roundToInt(medLen),
               let medBed = Py.median(baseline.map { afterNoon($0.start) }), let usualBed = Py.roundToInt(medBed) {
                lengthVs = compare(t.length - usualLen, -lengthDiffMinutes, lengthDiffMinutes,
                                   ("shorter", "about the same", "longer"))
                values.usualNightLength = formatLength(usualLen)
                bedVs = compare(afterNoon(t.start) - usualBed, -bedtimeDiffMinutes, bedtimeDiffMinutes,
                                ("earlier", "about the same", "later"))
                values.usualBedtime = clock(usualBed)
            }
        }

        var steps = metrics(1)?.steps
        if let s = steps, s < 0 { steps = nil }   // An explicit zero is still a reading.
        var stepsVs: String?
        if let s = steps {
            values.stepsYesterday = s == 1 ? "1 step" : "\(Py.grouped(s)) steps"
            if stage != "learning" {
                let earlier = (stepsWindow.0...stepsWindow.1).compactMap { metrics($0)?.steps }.filter { $0 >= 0 }
                if earlier.count >= stepsMinDays, let med = Py.median(earlier), med > 0 {
                    let ratio = Double(s) / med
                    stepsVs = ratio < stepsFewer ? "fewer" : (ratio > stepsMore ? "more" : "about the same")
                }
            }
        }

        var body = false
        var bodyInputs: NoteBodyInputs?
        if let t = tonight, last == "recorded", let rhr = t.metrics.restingHR, let temp = t.metrics.tempNight {
            var both: [(Double, Double)] = []
            for n in prior {
                if let r = n.metrics.restingHR, let tp = n.metrics.tempNight { both.append((r, tp)) }
            }
            if both.count >= baselineMax {
                both = Array(both.prefix(baselineMax))
                if let rhrUsual = Py.median(both.map { $0.0 }), let tempUsual = Py.median(both.map { $0.1 }) {
                    // A value exactly on a limit counts, even when the subtraction is not exact in binary
                    // (35.3 - 35.0 is 0.29999...), as in BodyDrift (N8).
                    body = (rhr - rhrUsual >= bodyRHRBpm - BodyDrift.edge) && (temp - tempUsual >= bodyTempC - BodyDrift.edge)
                    bodyInputs = NoteBodyInputs(restingHR: Py.round(rhr, 2), restingHRUsual: Py.round(rhrUsual, 2),
                                                tempNight: Py.round(temp, 2), tempNightUsual: Py.round(tempUsual, 2))
                }
            }
        }

        let suggestion: String
        if body {
            suggestion = "none"
        } else if last == "recorded", short == true || lengthVs == "shorter", lengthVs != "longer", bedVs != "earlier" {
            suggestion = NoteFacts.earlierNight
        } else if bedVs == "later" {
            suggestion = NoteFacts.usualBedtime
        } else {
            suggestion = "none"
        }

        let facts = NoteFacts(dataStage: stage, lastNight: last, shortNight: short, nightLengthVsUsual: lengthVs,
                              bedtimeVsUsual: bedVs, stepsYesterday: steps != nil ? "recorded" : "not recorded",
                              stepsYesterdayVsUsual: stepsVs, bodySignals: body, suggestion: suggestion)
        let recorded = nb + (last == "recorded" ? 1 : 0)
        let text = (recorded == 0 ? "no nights" : recorded == 1 ? "1 night" : "\(recorded) nights")
            + " from the last four weeks" + (last == "recorded" ? ", counting last night" : "")
        return NoteBundle(day: today, facts: facts, values: values,
                          local: NoteLocal(baselineNights: nb, nightsRecorded: recorded,
                                           nightsRecordedText: text, bodyInputs: bodyInputs))
    }

    // MARK: the plain note

    /// T1, T2, T3, T5 and T7 joined by single spaces (`note_facts.plain_sentences`). With `corrected`, the
    /// person chose last night's start, its end or both, which only the phone knows, and T1 says so.
    public static func plainSentences(_ bundle: NoteBundle, corrected: Bool = false) -> String {
        let f = bundle.facts, v = bundle.values
        let nightLength = v.nightLength ?? "", bedtime = v.bedtime ?? "", wake = v.wakeTime ?? ""
        let usualLength = v.usualNightLength ?? "", usualBed = v.usualBedtime ?? ""
        var out: [String] = []
        switch f.lastNight {
        case "recorded" where corrected:
            out.append("As you corrected it, last night was \(nightLength), from \(bedtime) to \(wake).")
        case "partial" where corrected:
            out.append("As you corrected it, last night was only a short stretch (\(bedtime) to \(wake)).")
        case "recorded":
            out.append("Your ring's sleep record last night was \(nightLength), from \(bedtime) to \(wake).")
        case "partial":
            out.append("The ring's sleep record last night was only a short stretch (\(bedtime) to \(wake)), "
                + "so it may not have been worn all night.")
        case "missing":
            out.append("The ring sent no sleep record for last night. If you wore it, the record may still arrive "
                + "with a later sync.")
        case "unclear":
            out.append("Last night's sleep record looks unusual, so this note leaves it out.")
        default:
            break
        }
        let lengthVs = f.nightLengthVsUsual
        if f.shortNight == true {
            switch lengthVs {
            case "shorter": out.append("That is a short night, and shorter than your usual \(usualLength).")
            case "about the same": out.append("That is a short night, close to your usual \(usualLength).")
            case "longer": out.append("That is a short night, though longer than your usual \(usualLength).")
            default: out.append("That is a short night (under 6 hours).")
            }
        } else {
            switch lengthVs {
            case "shorter": out.append("That is shorter than your usual \(usualLength).")
            case "longer": out.append("That is longer than your usual \(usualLength).")
            case "about the same": out.append("That is close to your usual \(usualLength).")
            default: break
            }
        }
        switch f.bedtimeVsUsual {
        case "later": out.append("You went to sleep later than your usual \(usualBed).")
        case "earlier": out.append("You went to sleep earlier than your usual \(usualBed).")
        default: break
        }
        if f.stepsYesterday == "recorded" {
            let end: String
            switch f.stepsYesterdayVsUsual {
            case "fewer": end = ", fewer than usual."
            case "more": end = ", more than usual."
            case "about the same": end = ", about your usual."
            default: end = "."
            }
            out.append("Yesterday the ring counted " + (v.stepsYesterday ?? "") + end)
        } else if f.lastNight != "missing" {
            out.append("The ring has no step count for yesterday.")
        }
        switch f.suggestion {
        case NoteFacts.earlierNight: out.append("An earlier night tonight may help.")
        case NoteFacts.usualBedtime: out.append("Going to bed around your usual time tonight may help.")
        default: break
        }
        return out.joined(separator: " ")
    }

    /// T6 or "" (`note_facts.body_sentence`).
    public static func bodySentence(_ bundle: NoteBundle) -> String {
        bundle.facts.bodySignals
            ? "Your ring's overnight readings were a little different from your usual. "
                + "If you feel like it, take today a bit easier."
            : ""
    }

    /// The plain note: plain sentences, then the body sentence (`note_facts.plain_text`).
    public static func plainText(_ bundle: NoteBundle, corrected: Bool = false) -> String {
        [plainSentences(bundle, corrected: corrected), bodySentence(bundle)].filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// T8 or "", shown under either note (`note_facts.fixed_sentence`).
    public static func fixedSentence(_ bundle: NoteBundle) -> String {
        switch bundle.facts.dataStage {
        case "learning":
            return "The ring is still learning your normal: it has \(bundle.local.nightsRecordedText). "
                + "Comparisons with your usual start once there are 7 nights before last night, and settle at 14."
        case "early":
            return "Comparisons with your usual are still early: they use \(bundle.local.baselineNights) nights "
                + "and settle after 14."
        default:
            return ""
        }
    }
}
