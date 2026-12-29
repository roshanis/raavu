import RingDiaryCore
import SwiftUI

/// The made-up morning (`ExampleMorning`), for someone without a ring: in the first setup and from Today. It has no model and
/// no store, so it can neither read nor change anything.
struct ExampleMorningView: View {
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            Text(ExampleMorning.title)
                .font(.largeTitle.bold())
                .foregroundStyle(Ink.primary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            Label(ExampleMorning.label, systemImage: "info.circle")
                .font(DashFont.body.weight(.semibold))
                .foregroundStyle(Ink.primary)
        }
        VStack(alignment: .leading, spacing: Space.l) {
            scores
            text(ExampleMorning.comparedWithYou).foregroundStyle(Ink.primary)
                .accessibilityLabel("Example: \(ExampleMorning.comparedWithYou)")
            text(ExampleMorning.note).foregroundStyle(Ink.secondary)
                .accessibilityLabel("Example: \(ExampleMorning.note)")
        }
        .dashCard()
        VStack(alignment: .leading, spacing: Space.l) {
            VStack(alignment: .leading, spacing: 2) {
                Text(ExampleMorning.nightTitle).font(DashFont.cardTitle).foregroundStyle(Ink.primary)
                    .accessibilityAddTraits(.isHeader)
                text(ExampleMorning.label).foregroundStyle(Ink.secondary)
            }
            ForEach(ExampleMorning.night) { row in
                EndsRow {
                    VStack(alignment: .leading, spacing: 2) {
                        text(row.name).foregroundStyle(Ink.primary)
                        Text(row.usual).font(.footnote).foregroundStyle(Ink.secondary)
                    }
                } trailing: {
                    Text(row.value).font(DashFont.rowNumber).foregroundStyle(Ink.primary)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(row.spoken)
            }
            text(ExampleMorning.usual).foregroundStyle(Ink.secondary)
        }
        .dashCard()
    }

    @ViewBuilder private var scores: some View {
        if typeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: Space.l) { three }
        } else {
            HStack(alignment: .top, spacing: Space.s) { three }
        }
    }

    @ViewBuilder private var three: some View {
        score("Readiness", ExampleMorning.readiness, Metric.readiness)
        score("Sleep", ExampleMorning.sleep, Metric.sleep)
        score("Activity", ExampleMorning.activity, Metric.activity, inProgress: true)
    }

    private func score(_ name: String, _ value: Int, _ color: Color, inProgress: Bool = false) -> some View {
        let band = inProgress ? "In progress" : Wording.band(value).rawValue
        return VStack(spacing: Space.xs) {
            ScoreRing(score: value, color: color, inProgress: inProgress, maxSize: 104)
            Text(name).font(DashFont.body.weight(.semibold)).foregroundStyle(Ink.primary)
            Text(band).font(.footnote).foregroundStyle(Ink.secondary)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Example: \(name) \(value), \(band)")
    }

    private func text(_ words: String) -> Text { Text(words).font(DashFont.body) }
}

/// The same from Today, while no ring is set up.
struct ExampleMorningSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.xl) { ExampleMorningView() }
                    .padding(.vertical, Space.l)
            }
            .dashPage()
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}
