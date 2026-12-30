import RingDiaryCore
import SwiftUI

/// What "Why this score?" opens: the score's parts as points (`ScorePoints`, RingDiaryCore), the part that
/// held back the most first, with the line against the person's own usual on top. Display only: every
/// number comes from the score already on the page, and the score cards further down keep their bars.
struct ScorePointsRequest: Identifiable {
    var id: String { title }
    let title: String
    let points: ScorePoints
    let color: Color
    /// "Your usual is 79, the middle of your last 28 scored days.", when there is a usual.
    let usual: UsualComparison?
    /// Why there is none, when other readings counted (`UsualComparison.Unlike`).
    let notCompared: String?
    /// The score's one-line reason, with its times as stored: the sheet shows them on the phone's clock.
    let insight: String
}

struct ScorePointsSheet: View {
    let request: ScorePointsRequest
    @Environment(\.dynamicTypeSize) private var typeSize

    /// Starlings around the score: close together for a high one, loose for a low one, always in the score's own colour.
    private func ring(_ score: Int) -> some View {
        FlockView(shape: .ring(score: score), colors: [request.color], gathers: true, fliesFirst: 0.6, count: Flock.aroundScore)
            .frame(height: StandingFlock.height)
            .overlay { Text("\(score)").font(DashFont.leadNumber).foregroundStyle(Ink.primary) }
            // The heading under it says the same.
            .accessibilityHidden(true)
    }

    var body: some View {
        let points = request.points
        ScrollView {
            VStack(alignment: .leading, spacing: Space.xl) {
                if !typeSize.isAccessibilitySize { ring(points.score) }
                VStack(alignment: .leading, spacing: Space.xs) {
                    Text("\(request.title) \(points.score)")
                        .font(.title2.weight(.bold))
                        .foregroundStyle(Ink.primary)
                        .accessibilityAddTraits(.isHeader)
                    if let text = request.usual.map({ $0.detailForSheet }) ?? request.notCompared {
                        Text(text)
                            .font(DashFont.body)
                            .foregroundStyle(Ink.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                VStack(alignment: .leading, spacing: Space.l) {
                    ForEach(points.rows) { row in
                        VStack(alignment: .leading, spacing: 6) {
                            EndsRow {
                                Text(row.label)
                                    .font(DashFont.body)
                                    .foregroundStyle(Ink.primary)
                            } trailing: {
                                Text(row.line)
                                    .font(DashFont.body.monospacedDigit())
                                    .foregroundStyle(row.lost == 0 ? Ink.secondary : Ink.primary)
                            }
                            PercentBar(value: row.available == 0 ? 0 : row.earned * 100 / row.available,
                                       color: request.color)
                        }
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(row.spoken)
                    }
                }
                Hairline()
                HStack(alignment: .firstTextBaseline) {
                    Text("Total").font(DashFont.body.weight(.semibold)).foregroundStyle(Ink.primary)
                    Spacer(minLength: Space.s)
                    Text(points.totalLine)
                        .font(DashFont.body.weight(.semibold).monospacedDigit())
                        .foregroundStyle(Ink.primary)
                }
                .accessibilityElement(children: .combine)
                VStack(alignment: .leading, spacing: Space.s) {
                    Text(points.summary)
                    if !request.insight.isEmpty { Text(ClockText.inText(request.insight)) }
                }
                .font(DashFont.body)
                .foregroundStyle(Ink.secondary)
                .fixedSize(horizontal: false, vertical: true)
                Hairline()
                Text(ExplainerText.footer)
                    .font(.footnote)
                    .foregroundStyle(Ink.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, Space.xl)
            .padding(.vertical, Space.xxl)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Surface.card)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .presentationBackground(Surface.card)
        .presentationCornerRadius(Radius.card)
    }
}
