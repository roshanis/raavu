import RingDiaryCore
import SwiftUI

// The explainer cards: one small "what is this?" card per score and vital, opened by tapping a score
// ring or a vitals strip column on Today, or the info button next to a chart's title (Trends, Last
// night, Activity, the Ring tab's battery). All their words live in this file, as constants. Every
// number in them was checked against the scoring code and docs/SCORES.md, docs/ACCURACY.md and
// RingDiaryCore's Wording and Dashboard. A card changes no number, no score and no layout rule.

// MARK: - Content

/// One explainer card. The raw value is the card's stable id from the content spec.
enum Explainer: String, CaseIterable, Identifiable {
    case readiness
    case sleep
    case activity
    case sleepStages = "sleep-stages"
    case stepsCalories = "steps-calories"
    case restingHeartRate = "resting-heart-rate"
    case hrv
    case skinTemperature = "skin-temperature"
    case bloodOxygen = "blood-oxygen"
    case stress
    case battery

    var id: String { rawValue }

    /// The card for a vital (the vitals strip, the Vitals card).
    init(_ kind: VitalKind) {
        switch kind {
        case .restingHR: self = .restingHeartRate
        case .hrv: self = .hrv
        case .temperature: self = .skinTemperature
        case .spo2: self = .bloodOxygen
        case .stress: self = .stress
        }
    }

    /// The card for one of the three scores, by the title the app shows ("Readiness", "Sleep", "Activity").
    init?(score title: String) {
        switch title {
        case "Readiness": self = .readiness
        case "Sleep": self = .sleep
        case "Activity": self = .activity
        default: return nil
        }
    }

    /// The dot next to the card's title: the metric's mark colour, as on its ring, line or bars.
    var color: Color {
        switch self {
        case .readiness: return Metric.readiness
        case .sleep: return Metric.sleep
        case .activity, .stepsCalories: return Metric.activity
        case .sleepStages: return Stage.deep
        case .restingHeartRate: return Metric.heartRate
        case .hrv: return Metric.hrv
        case .skinTemperature: return Metric.temperature
        case .bloodOxygen: return Metric.spo2
        case .stress: return Metric.stress
        case .battery: return Metric.battery
        }
    }

    var content: ExplainerContent {
        switch self {
        case .readiness: return ExplainerText.readiness
        case .sleep: return ExplainerText.sleep
        case .activity: return ExplainerText.activity
        case .sleepStages: return ExplainerText.sleepStages
        case .stepsCalories: return ExplainerText.stepsCalories
        case .restingHeartRate: return ExplainerText.restingHeartRate
        case .hrv: return ExplainerText.hrv
        case .skinTemperature: return ExplainerText.skinTemperature
        case .bloodOxygen: return ExplainerText.bloodOxygen
        case .stress: return ExplainerText.stress
        case .battery: return ExplainerText.battery
        }
    }
}

/// A card's words: its title and five headed sections, always in the same order.
struct ExplainerContent: Sendable {
    let title: String
    let whatItIs: [ExplainerLine]
    let whyItMatters: [ExplainerLine]
    let howToRead: [ExplainerLine]
    let whatFeedsIt: [ExplainerLine]
    let howSure: [ExplainerLine]

    var sections: [ExplainerSection] {
        [
            ExplainerSection(heading: ExplainerText.Heading.whatItIs, lines: whatItIs),
            ExplainerSection(heading: ExplainerText.Heading.whyItMatters, lines: whyItMatters),
            ExplainerSection(heading: ExplainerText.Heading.howToRead, lines: howToRead),
            ExplainerSection(heading: ExplainerText.Heading.whatFeedsIt, lines: whatFeedsIt),
            ExplainerSection(heading: ExplainerText.Heading.howSure, lines: howSure),
        ]
    }
}

struct ExplainerSection: Identifiable, Sendable {
    var id: String { heading }
    let heading: String
    let lines: [ExplainerLine]
}

/// A plain paragraph, or one point of a list.
enum ExplainerLine: Sendable {
    case text(String)
    case bullet(String)
}

/// Every word on the cards. Plain words, no em-dashes, your own normal rather than other people's, and
/// no medical claims. If a score's rule changes, change its card here too.
enum ExplainerText {
    enum Heading {
        static let whatItIs = "What it is"
        static let whyItMatters = "Why it matters"
        static let howToRead = "How to read yours"
        static let whatFeedsIt = "What feeds it"
        static let howSure = "How sure we are"
        /// Over the value the card was opened from, when the caller passes one.
        static let yours = "Yours"
    }

    /// The shared footer on every card: Wording.notMedical, then docs/ACCURACY.md's last line.
    static let footer = Wording.notMedical + " Do not use it to make decisions about your health."

    /// The three scores share their band line (Wording.band).
    static let bands = "85 or more reads Good. 70 to 84 reads Fair. Under 70 reads Low."

    static let readiness = ExplainerContent(
        title: "Readiness",
        whatItIs: [
            .text("A score from 0 to 100 for how ready your body looks today, compared with your own recent normal."),
        ],
        whyItMatters: [
            .text("It puts last night's sleep and your body's overnight signals into one number. It helps you notice when a day looks different from your usual, so you can choose how hard to push."),
        ],
        howToRead: [
            .bullet(bands),
            .bullet("Good usually means last night looked like your usual, or better."),
            .bullet("Fair or Low usually means one or more signals were away from your usual. Often that is a short night, or a resting heart rate above your usual range. The bars under the score show which parts pulled it down, and always include HRV when it is below your usual range, or resting heart rate when it is above it."),
            .bullet("When your 7-night HRV average is below your usual range, or your resting heart rate average is above it, the line under the score says so. It never says Good to go on such a day, or when the morning note suggests an easier day: at 85 or more it says Go steady today instead."),
            .bullet("One low day is common. Look for the direction over a week, not a single day."),
        ],
        whatFeedsIt: [
            .text("Five parts, each scored 0 to 100, then averaged with these weights:"),
            .bullet("Resting heart rate (25 out of 100). The average of your nightly resting heart rate over the last 7 nights, compared with your usual range: the average of the 28 nights before that week, plus or minus half a standard deviation. Inside your range, or a little below it, gets full marks. Above it scores lower the further above it is, and far below it a little lower, since an unusually low reading can come from a loose ring."),
            .bullet("HRV balance (25 out of 100). The average of your last 7 nights of HRV (heart rate variability, see the HRV card), on a log scale, compared with your usual range the same way. Inside or above your range gets full marks. Below it scores lower the further below it is."),
            .bullet("Until your usual range is ready (21 of those 28 nights, and 3 of the last 7), these two compare last night with your 14-day average (the 14 nights before), and the line under each one says so."),
            .bullet("Previous night (25 out of 100). Your Sleep score for the night."),
            .bullet("Skin temperature (15 out of 100). How close last night's skin temperature was to your 14-day average, warmer or cooler. Once 14 nights exist, full marks runs within your own 28-night spread (between \(UnitFormatting.differenceInBoth(celsius: 0.15, decimals: 2)) and \(UnitFormatting.differenceInBoth(celsius: 0.50, decimals: 2)), leaving out outlier nights), falling to none \(UnitFormatting.differenceInBoth(celsius: 0.8)) past that edge. Until then, full marks within \(UnitFormatting.differenceInBoth(celsius: 0.2)) of it, none at \(UnitFormatting.differenceInBoth(celsius: 1.0)) away."),
            .bullet("Activity balance (10 out of 100). Yesterday's steps compared with your 14-day average of steps. Full marks from a bit over half that average (0.6 times) up to one and a half times it (1.5 times). Left out until 7 of the 14 days before have steps, and if yesterday shows 0 steps, because that usually means the ring was off."),
            .text("If a part has no reading, it is left out and the others count for more."),
        ],
        howSure: [
            .bullet("Readiness needs your 14-day average first. It shows \"Calibrating\" until your ring has recorded resting heart rate, HRV or skin temperature on 3 of the 14 nights before. Until then it is a rough estimate, mostly made from your Sleep score."),
            .bullet("Your 14-day average keeps settling until it has a full 14 days to look back on. The usual range for HRV and resting heart rate needs about 4 weeks of nights; until then it shows \"Learning your usual range\"."),
            .bullet("The usual range is close to the method of published studies of HRV-guided training (\"How Readiness works\" on the Readiness card). The other rules are simple ones made for this app. Nobody has checked that they mean more than the arithmetic."),
            .bullet("Every input is an estimate from a finger ring that has not been compared with a reference device."),
        ])

    // The three that name a time of day are made when shown, so they follow a change of the phone's clock.
    static var sleep: ExplainerContent { ExplainerContent(
        title: "Sleep",
        whatItIs: [
            .text("A score from 0 to 100 for last night: how long you slept, how settled it was, and when it happened."),
        ],
        whyItMatters: [
            .text("Sleep is when your body recovers, and it feeds a quarter of your Readiness. A good night tends to show up in how the next day feels."),
        ],
        howToRead: [
            .bullet(bands),
            .bullet("The line under the score names your time asleep and the two weakest parts, when they are below 80."),
            .bullet("A lower score usually means a short night, a lot of time awake, or a night that started very late."),
            .bullet("Compare with your own recent nights in Trends rather than with one perfect night."),
        ],
        whatFeedsIt: [
            .text("Six parts, each scored 0 to 100, then averaged with these weights:"),
            .bullet("Total sleep (35 out of 100). Full marks for 7 to 9 hours asleep. Fewer marks below 7 hours, none at 4 hours. Fewer marks above 9 hours, none at 12 hours."),
            .bullet("Efficiency (15 out of 100). How much of your time in bed you were asleep. Full marks at 90% or more, none at 70% or less."),
            .bullet("Deep sleep (15 out of 100). Deep sleep as a share of your sleep. Full marks at 16% or more, none at 5% or less."),
            .bullet("REM sleep (15 out of 100). REM (the dreaming stage) as a share of your sleep. Full marks at 20% or more, none at 8% or less."),
            .bullet("Restfulness (10 out of 100). Time awake during the night. Full marks at 15 minutes or less, none at 90 minutes."),
            .bullet("Timing (10 out of 100). Once 14 steady nights exist, full marks when the middle of your night is within 45 minutes of your own 28-night usual midpoint, losing 30 marks for each hour past that. While learning (or with a scattered schedule), full marks is \(ClockText.minute(0)) to \(ClockText.minute(4 * 60)), losing 30 marks for each hour outside that window."),
            .text("The other five targets are the same for everyone, not your own usual."),
        ],
        howSure: [
            .bullet("The sleep stages (deep, REM, light, awake) come from the ring's own software. They are rough and may be wrong, and this score leans on them heavily."),
            .bullet("Only the night's main sleep is read. Naps are not counted."),
            .bullet("The ring sends recent nights again and may change them, so last night's score can shift a little after a later sync."),
        ]) }

    static let sleepStages = ExplainerContent(
        title: "Sleep stages",
        whatItIs: [
            .text("The ring's guess at which kind of sleep you were in through the night: Deep, REM, Light, or Awake."),
        ],
        whyItMatters: [
            .text("A night moves through these stages several times. Seeing them helps explain a Sleep score that looks lower than the hours suggest."),
        ],
        howToRead: [
            .bullet("Each stage shows its time, its share of your sleep, and a guide. A tick means it meets the guide."),
            .bullet("The guides are the same for everyone, not your own normal: Deep 16% or more of your time asleep and REM 20% or more (where the Sleep score gives them full marks), Light \(DashboardWording.shortDuration(180)) or more, Awake under \(DashboardWording.shortDuration(30))."),
            .bullet("Deep sleep is the most restful stage. REM is the dreaming stage. Light sleep fills most of the night. A few short wakes are normal."),
            .bullet("Look at the pattern over several nights. One night short of a guide is common, and the Sleep card can still call a night solid when a stage is a little short."),
        ],
        whatFeedsIt: [
            .text("The ring's own sleep record for the night. \"Asleep\" adds up Light, Deep and REM. Stages the ring sends that the app does not recognise are not counted as sleep."),
        ],
        howSure: [
            .text("Rough. The ring's own software works out the stages, and it does not say how. Read the stages as a sketch, not a measurement."),
        ])

    static var activity: ExplainerContent { ExplainerContent(
        title: "Activity",
        whatItIs: [
            .text("A score from 0 to 100 for how much you moved today, and how spread out it was."),
        ],
        whyItMatters: [
            .text("The score rewards both how much you moved and moving in many different hours, not only in one burst. Yesterday's steps also feed a small part of today's Readiness."),
        ],
        howToRead: [
            .bullet(bands),
            .bullet("Today's score reads \"In progress\" until the app has read your steps at or after \(ClockText.minute(21 * 60)), because until then it has only part of the day. A morning score is not a verdict."),
            .bullet("The steps-per-hour chart shows where your quiet hours were."),
        ],
        whatFeedsIt: [
            .text("Two parts:"),
            .bullet("Daily steps (60 out of 100). Full marks at 10,000 steps."),
            .bullet("Move every hour (40 out of 100). The number of clock hours with at least 250 steps. Full marks at 10 hours."),
        ],
        howSure: [
            .text("Steps are counted by the ring on your finger, so some hand movements may count as steps and some walking with still hands may be missed."),
            .text("The 10,000 steps and the 10 active hours are fixed references for everyone, not personal goals."),
        ]) }

    static let stepsCalories = ExplainerContent(
        title: "Steps, distance and calories",
        whatItIs: [
            .text("Your steps for the day, with the ring's estimate of distance and calories burned."),
        ],
        whyItMatters: [
            .text("Steps are the simplest picture of how much you moved. They make up most of your Activity score."),
        ],
        howToRead: [
            .bullet("The bar fills toward the day's step target (6,000, 9,000 or 11,000 steps), the same number as \"of 9,000 steps\" above it. The target follows the morning's Readiness score, so on a day with no Readiness score there is no target and no bar, only your steps."),
            .bullet("Compare with your own usual days in Trends. A quiet day after a busy one is normal."),
            .bullet("Calories are shown as \"about ... kcal (estimate)\". Use them to compare your own days, not as an exact count."),
            .bullet("Today's numbers are what the ring had counted when the app last synced it, and they update when the ring syncs. The card says \"As of\" that time. On the steps-per-hour chart the hours since then are shaded: not synced yet, not hours without steps. Opening the app tries to sync again when that time is more than half an hour old; pull down on Today to sync at once."),
        ],
        whatFeedsIt: [
            .text("The ring's own activity history: steps, distance and calories in 15-minute slots, added up for the day."),
        ],
        howSure: [
            .text("All three come from the ring's software. Steps on a finger can mix in hand movement. The calorie unit is worked out from the size of the numbers the ring sends, so take calories as a loose estimate."),
            .text("Your phone or watch counts steps its own way, so its total can differ from the ring's. Compare whole days, after the ring has synced, rather than today's total during the day."),
        ])

    static var restingHeartRate: ExplainerContent { ExplainerContent(
        title: "Resting heart rate",
        whatItIs: [
            .text("Your resting heart rate while you slept, in beats per minute: the middle one of your 3 lowest readings of the night, so one odd low reading does not set it."),
        ],
        whyItMatters: [
            .text("When your body is rested, your heart often slows down more at night. Compared with your own recent nights, it is one simple hint at how rested you are."),
        ],
        howToRead: [
            .bullet("The row compares last night with your 14-day average, the average of the 14 days before. The shaded band in Trends is your 14-day range. Readiness looks at it differently: your 7-night average against your usual range (see the Readiness card)."),
            .bullet("Lower than your 14-day average often means you are well rested."),
            .bullet("Higher than your 14-day average can follow a late meal, alcohol, a hard workout, a warm room or a short night. A night or two above it is common."),
            .bullet("A small difference, inside your typical night-to-night wobble, is shown in plain grey with no arrow, so it does not look like news. Bigger differences get an arrow."),
        ],
        whatFeedsIt: [
            .text("The ring's heart rate readings between the start and end of your night. If there is no sleep record, \(ClockText.minute(0)) to \(ClockText.minute(7 * 60)) is used."),
            .text("It feeds Readiness (25 out of 100) through its 7-night average."),
        ],
        howSure: [
            .text("The ring reads your heart rate every 30 minutes, so this is the lowest of only a few readings and can miss your true lowest point."),
            .text("Your 14-day average appears once there are readings on 3 of the 14 nights before. Your usual range needs readings on 21 of the 28 nights before the last week."),
        ]) }

    static let hrv = ExplainerContent(
        title: "HRV (heart rate variability)",
        whatItIs: [
            .text("HRV means heart rate variability: how much the gap between one heartbeat and the next changes, in milliseconds. This is the average over your night."),
        ],
        whyItMatters: [
            .text("Your heartbeat is not a perfect metronome. More variation at rest often goes with a relaxed, rested body. It feeds a quarter of your Readiness."),
        ],
        howToRead: [
            .bullet("HRV is very personal. Compare it only with your own nights, never with anyone else's number. The row compares last night with your 14-day average; Readiness uses your 7-night average against your usual range."),
            .bullet("Higher than your 14-day average often means you are well rested."),
            .bullet("Lower than your 14-day average can follow a short night, a hard workout, alcohol, travel or a busy day. One low night is common."),
            .bullet("It jumps around a lot from reading to reading, so the nightly average and the trend over a week say more than any single point."),
        ],
        whatFeedsIt: [
            .text("The ring's HRV readings during your night, averaged. It feeds Readiness as \"HRV balance\" (25 out of 100): the average of the last 7 nights against your usual range."),
        ],
        howSure: [
            .text("The ring's software does not say how it works out HRV, and its readings have not been compared with a reference device."),
            .text("Your 14-day average appears once there are readings on 3 of the 14 nights before. Your usual range needs readings on 21 of the 28 nights before the last week."),
        ])

    static let skinTemperature = ExplainerContent(
        title: "Skin temperature",
        whatItIs: [
            .text("How the skin on your finger last night compared with your 14-day average: warmer, cooler or about the same. The app shows the night's average next to the change from your 14-day average, and the change is what counts. It is not your body temperature."),
        ],
        whyItMatters: [
            .text("The change from your 14-day average, read over several nights, is the useful part. The number on its own means little."),
        ],
        howToRead: [
            .bullet("Closest to your 14-day average is best, in either direction."),
            .bullet("Less than \(UnitFormatting.differenceInBoth(celsius: 0.2)) away from your 14-day average counts as steady."),
            .bullet("Warmer than your 14-day average can follow a warm room, heavy covers, a late meal, alcohol or a hard workout. Cooler can follow a cold room or a hand outside the covers."),
            .bullet("For some people it rises and falls in a regular monthly pattern, so look at it against your own pattern over weeks."),
        ],
        whatFeedsIt: [
            .text("The ring's skin temperature readings during your night, averaged. It feeds Readiness (15 out of 100): once 14 nights exist, full marks runs within your own 28-night spread (between \(UnitFormatting.differenceInBoth(celsius: 0.15, decimals: 2)) and \(UnitFormatting.differenceInBoth(celsius: 0.50, decimals: 2)), leaving out outlier nights), falling to none \(UnitFormatting.differenceInBoth(celsius: 0.8)) past that edge; until then, full marks within \(UnitFormatting.differenceInBoth(celsius: 0.2)) of your 14-day average, none at \(UnitFormatting.differenceInBoth(celsius: 1.0)) away."),
        ],
        howSure: [
            .text("A finger is easily warmed or cooled by the room and the bedding, so single nights are noisy. The ring reads in steps of \(UnitFormatting.differenceInBoth(celsius: 0.1)), twice an hour."),
            .text("Your 14-day average appears once there are readings on 3 of the 14 nights before."),
        ])

    static let bloodOxygen = ExplainerContent(
        title: "Blood oxygen estimate",
        whatItIs: [
            .text("A number the ring works out from light shone through your finger, as a percentage, averaged over your night. The ring's maker calls it SpO2. It is an estimate from a consumer ring, not a measurement of your blood, and not a pulse oximeter reading."),
        ],
        whyItMatters: [
            .text("For most people it stays fairly steady from night to night, so the app shows it as a simple check against your 14-day average."),
        ],
        howToRead: [
            .bullet("Steady is what to look for. Compare with your 14-day average, not with a chart from somewhere else."),
            .bullet("A single lower night can come from the ring shifting on your finger or a cold hand."),
            .bullet("It is shown for interest only. It is not part of any score."),
        ],
        whatFeedsIt: [
            .text("For each hour, the ring sends a low and a high reading, and the app uses the midpoint of the two. The night's value is the average of those over your night."),
        ],
        howSure: [
            .text("Low. These readings come from a finger ring and have not been compared with a reference device. Read them as a rough pattern only."),
        ])

    static let stress = ExplainerContent(
        title: "Stress",
        whatItIs: [
            .text("The ring's own stress estimate, from 1 to 100, averaged over the day."),
        ],
        whyItMatters: [
            .text("It may give a rough sense of how busy or calm your day was. The ring's maker does not say exactly what it measures, so take it as a loose hint and compare it only with your own days."),
        ],
        howToRead: [
            .bullet("Lower is calmer."),
            .bullet("Compare with your 14-day average. Busy, active or warm days can read higher."),
            .bullet("It is shown for interest only. It is not part of any score."),
            .bullet("Today reads \"Not yet today\" until the ring has sent some readings."),
        ],
        whatFeedsIt: [
            .text("The ring's stress readings, one every 30 minutes, averaged over the day."),
        ],
        howSure: [
            .text("Low. The ring's maker does not say what the number means or how it is made. The ring only sends today's stress at each sync, so a day with no sync has no stress value."),
            .text("Your 14-day average appears once there are readings on 3 of the 14 days before."),
        ])

    static let battery = ExplainerContent(
        title: "Ring battery",
        whatItIs: [
            .text("How much charge your ring has left, how fast it is running down, and about how long it will last."),
        ],
        whyItMatters: [
            .text("A flat ring records nothing, and the ring keeps only about 7 days of history, so a charged ring and a regular sync keep your days complete."),
        ],
        howToRead: [
            .bullet("Level is the latest reading, in percent."),
            .bullet("Drain is how fast it ran down recently, in % per hour, from the last 48 hours off the charger."),
            .bullet("Time left is an estimate from that rate."),
            .bullet("\"Charge soon\" appears when the level is 25% or less, or when under 12 hours are left."),
            .bullet("Nights lists the battery used between the last reading of an evening and the first of the next morning, in % per hour."),
            .bullet("A rise in the history chart may mean the ring was charged."),
        ],
        whatFeedsIt: [
            .text("The ring's battery level, read twice at every sync."),
        ],
        howSure: [
            .text("The ring's battery gauge is not even. It is coarse near full and near empty, and it can drop quickly just after charging. Time left is an estimate, not a promise."),
        ])
}

// MARK: - The card

/// What to show, and the value it was opened from ("Today: 82 out of 100 · Good"), if any. For
/// `.sheet(item:)`.
struct ExplainerRequest: Identifiable {
    let explainer: Explainer
    var current: String? = nil
    /// When today's steps were read, for Activity: worded by the card, so an open card follows the phone's clock.
    var asOf: Date? = nil
    /// Opened from a vital: worded by the card, so an open card follows a change of units.
    var vital: VitalBlock? = nil

    var id: String { explainer.id }
}

/// One explainer, as a sheet: a coloured dot and the title, the value it was opened from (only when the
/// caller passes one), the five headed sections, and the shared "Not a medical device" footer. Opens at
/// half height and pulls up to full; it scrolls at every text size.
struct ExplainerCard: View {
    let explainer: Explainer
    var current: String? = nil
    var asOf: Date? = nil
    var vital: VitalBlock? = nil
    @Environment(\.units) private var unitSystem
    @Environment(\.dismiss) private var dismiss
    @ScaledMetric(relativeTo: .title3) private var dot: CGFloat = 12

    var body: some View {
        let content = explainer.content
        ScrollView {
            VStack(alignment: .leading, spacing: Space.xl) {
                header(content.title)
                if let current = vital?.spoken(unitSystem) ?? current.map({ DashboardWording.yours($0, asOf: asOf) }), !current.isEmpty {
                    yours(current)
                }
                ForEach(content.sections) { section in
                    sectionView(section)
                }
                Hairline()
                Text(ExplainerText.footer)
                    .font(.footnote)
                    .foregroundStyle(Ink.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, Space.xl)
            .padding(.top, Space.xxl)
            .padding(.bottom, Space.xxl)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Surface.card)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .presentationBackground(Surface.card)
        .presentationCornerRadius(Radius.card)
    }

    private func header(_ title: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.s) {
            HStack(alignment: .firstTextBaseline, spacing: Space.s) {
                Circle()
                    .fill(explainer.color)
                    .frame(width: dot, height: dot)
                    .alignmentGuide(.firstTextBaseline) { d in d[VerticalAlignment.bottom] }
                    .accessibilityHidden(true)
                Text(title)
                    .font(DashFont.cardTitle)
                    .foregroundStyle(Ink.primary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
            }
            Spacer(minLength: Space.s)
            Button("Done") { dismiss() }
                .font(DashFont.body.weight(.semibold))
                .tint(Ink.primary)
        }
    }

    private func yours(_ text: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(ExplainerText.Heading.yours)
                .font(.footnote)
                .foregroundStyle(Ink.secondary)
            Text(text)
                .font(DashFont.body.weight(.semibold))
                .foregroundStyle(Ink.primary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(Space.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Surface.track, in: RoundedRectangle(cornerRadius: Radius.inner, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    private func sectionView(_ section: ExplainerSection) -> some View {
        VStack(alignment: .leading, spacing: Space.s) {
            Text(section.heading)
                .font(DashFont.moduleTitle)
                .foregroundStyle(Ink.primary)
                .accessibilityAddTraits(.isHeader)
            ForEach(Array(section.lines.enumerated()), id: \.offset) { _, line in
                lineView(line)
            }
        }
    }

    @ViewBuilder private func lineView(_ line: ExplainerLine) -> some View {
        switch line {
        case .text(let s):
            Text(s)
                .font(DashFont.body)
                .foregroundStyle(Ink.primary)
                .fixedSize(horizontal: false, vertical: true)
        case .bullet(let s):
            HStack(alignment: .firstTextBaseline, spacing: Space.s) {
                Text("•")
                    .font(DashFont.body)
                    .foregroundStyle(Ink.secondary)
                    .accessibilityHidden(true)
                Text(s)
                    .font(DashFont.body)
                    .foregroundStyle(Ink.primary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
        }
    }
}

/// The small "info.circle" button next to a chart's title: it opens that metric's explainer card. Grey,
/// so it never competes with the chart, with a hit area of 44 points around a small symbol.
struct ExplainerButton: View {
    let explainer: Explainer
    var current: String? = nil
    @State private var shown = false

    var body: some View {
        Button {
            shown = true
        } label: {
            Image(systemName: "info.circle")
                .imageScale(.medium)
                .foregroundStyle(Ink.secondary)
                .padding(Space.m)
                .contentShape(Rectangle())
                .padding(-Space.m)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("About \(explainer.content.title)")
        .accessibilityHint("Opens a card that explains it.")
        .sheet(isPresented: $shown) {
            ExplainerCard(explainer: explainer, current: current)
        }
    }
}
