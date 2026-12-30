import RingDiaryCore
import SwiftUI

/// The "Last week" card at the top of Trends: the last full Monday-to-Sunday week against the 4 weeks
/// before it (`WeekReview`, worked out in PhoneRingStore). Every text on it comes from
/// WeekReviewWording. Under its title and dates: until the week is ready (`settled`), or with fewer than
/// 4 days with data, only a grey notice that says so. Otherwise: the headline, the Readiness, Sleep and
/// Activity rows, "More about last week" (closed by default and remembered per scene, like "All
/// contributors") with the other rows and the coverage line, and the closing caption. What has no value for the
/// week gets no row: one grey line at the end of the card, or of the other rows, names it and says why
/// (`WeekReviewWording.missingLine`). No chart and no good or bad colour: a value is in its metric's ink, the
/// headline in Ink.primary, every other sentence in grey.
struct WeekReviewCard: View {
    let review: WeekReview
    let settled: Bool
    /// Nil outside sample mode, where the stored state is left as it is. In sample mode, true for the
    /// "trends-week" and "trends-week-more" screenshots and false otherwise: "More about last week" is set
    /// to it each time the card appears, so a state one screenshot stored never opens it in another.
    var openMore: Bool?
    @SceneStorage("week.more") private var more = false

    var body: some View {
        DashCard(title: WeekReviewWording.title, trailing: WeekReviewWording.range(review)) {
            if !settled {
                notice(WeekReviewWording.waiting)
            } else if !review.enoughDays {
                notice(WeekReviewWording.notEnough(daysWithData: review.daysWithData))
            } else {
                Text(WeekReviewWording.headline(review))
                    .font(DashFont.body)
                    .foregroundStyle(Ink.primary)
                    .fixedSize(horizontal: false, vertical: true)
                let main = WeekReviewWording.mainRows(review)
                rows(main)
                DisclosureGroup(isExpanded: $more) {
                    let others = WeekReviewWording.moreRows(review)
                    VStack(alignment: .leading, spacing: Space.m) {
                        rows(others)
                        missing(others)
                        ChartCaption(WeekReviewWording.coverage(review))
                    }
                    .padding(.top, Space.s)
                } label: {
                    Text(WeekReviewWording.moreTitle).font(DashFont.body).foregroundStyle(Ink.secondary)
                }
                .tint(Ink.secondary)
                .id("trends-week-more")
                missing(main)
                ChartCaption(WeekReviewWording.caption)
            }
        }
        .onAppear {
            if let openMore { more = openMore }
        }
    }

    /// The waiting and not-enough sentences, in place of everything else.
    private func notice(_ text: String) -> some View {
        Text(text)
            .font(DashFont.body)
            .foregroundStyle(Ink.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// The rows that have a value, with a hairline between each two.
    @ViewBuilder private func rows(_ list: [WeekReviewWording.Row]) -> some View {
        let shown = list.filter { $0.missing == nil }
        if !shown.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(shown.enumerated()), id: \.element.id) { item in
                    if item.offset > 0 { Hairline() }
                    WeekReviewRow(row: item.element, ink: Self.ink(item.element.id))
                }
            }
        }
    }

    /// The others, in one line that says why.
    @ViewBuilder private func missing(_ list: [WeekReviewWording.Row]) -> some View {
        if let line = WeekReviewWording.missingLine(list) { ChartCaption(line) }
    }

    /// The ink of a row's value, by the row's id: time asleep and bed and wake times in Sleep's, steps in
    /// Activity's. The high and low row has no value.
    static func ink(_ id: String) -> Color {
        switch id {
        case "readiness": return Metric.readinessInk
        case "sleep", "asleep", "regularity": return Metric.sleepInk
        case "activity", "steps": return Metric.activityInk
        case "restingHR": return Metric.heartRateInk
        case "hrv": return Metric.hrvInk
        default: return Ink.primary
        }
    }
}

/// One row of the card, laid out like VitalRow's first two lines without the symbol: the title on the
/// left and the value on the right, then a grey caption under them. At accessibility sizes the value moves
/// under the title. VoiceOver reads the row as one element, `Row.spoken`.
struct WeekReviewRow: View {
    let row: WeekReviewWording.Row
    let ink: Color
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            titleLine
            if !row.caption.isEmpty {
                Text(row.caption)
                    .font(.footnote)
                    .foregroundStyle(Ink.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, Space.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(row.spoken)
    }

    /// The title with the value on its right; at accessibility sizes, the value under the title. The high
    /// and low row has no value, so only its title.
    @ViewBuilder private var titleLine: some View {
        let title = Text(row.title)
            .font(DashFont.body.weight(.semibold))
            .foregroundStyle(Ink.primary)
            .fixedSize(horizontal: false, vertical: true)
        if row.value.isEmpty {
            title
        } else if typeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 2) {
                title
                value
            }
        } else {
            HStack(alignment: .firstTextBaseline, spacing: Space.m) {
                title
                    .frame(maxWidth: .infinity, alignment: .leading)
                // Short by construction ("78", "7 h 05 m", "88 · Steady"): sized first and kept on one line.
                value
                    .lineLimit(1)
                    .layoutPriority(1)
            }
        }
    }

    /// The week's value in the metric's ink.
    private var value: some View {
        Text(row.value)
            .font(DashFont.rowNumber)
            .foregroundStyle(ink)
    }
}
