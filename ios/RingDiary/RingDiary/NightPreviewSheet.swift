import RingDiaryCore
import SwiftUI

/// "Before you go to bed": pick a bedtime and see what the person's own Readiness was after nights that began around it
/// (`NightPreview`). It looks back only.
struct NightPreviewSheet: View {
    /// Today; the night ends on the next day.
    let today: String
    @State var bedMinute: Int
    @EnvironmentObject private var ring: RingSyncModel
    @Environment(\.dismiss) private var dismiss
    @State private var nights: [PreviewNight]?
    @State private var record: String?
    @State private var looked = false

    private static let step = 15

    var body: some View {
        NavigationStack {
            Form {
                if let nights {
                    if nights.count < NightPreview.minimumHistory {
                        Text(NightPreviewWording.learning(nights.count)).foregroundStyle(Ink.secondary)
                    } else {
                        found(nights)
                    }
                } else if looked {
                    Text(NightPreviewWording.notNow).foregroundStyle(Ink.secondary)
                } else {
                    ProgressView()
                }
            }
            .navigationTitle(NightPreviewWording.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .task {
            if let all = await ring.previewNights() {
                let comparable = NightPreview.comparable(all)
                record = NightPreview.record(nights: comparable).map(NightPreviewWording.record)
                nights = comparable
            }
            looked = true
        }
    }

    @ViewBuilder private func found(_ nights: [PreviewNight]) -> some View {
        let clock = ClockText.minute(bedMinute)
        let preview = NightPreview.wakeDay(after: today).flatMap { NightPreview.compute(bedMinute: bedMinute, wakeDay: $0, nights: nights) }
        Section {
            Stepper(value: Binding(get: { bedMinute }, set: { bedMinute = ($0 % 1440 + 1440) % 1440 }), step: Self.step) {
                LabeledContent(NightPreviewWording.bedtime, value: clock)
            }
            Text(preview.map { NightPreviewWording.line($0, bedtime: clock) } ?? NightPreviewWording.tooFew(bedtime: clock))
                .foregroundStyle(Ink.primary)
        } footer: {
            VStack(alignment: .leading, spacing: Space.s) {
                Text(NightPreviewWording.footer)
                if let record { Text(record) }
            }
        }
        if let preview {
            Section(NightPreviewWording.nightsTitle(preview.nights.count)) {
                ForEach(preview.nights, id: \.iso) { night in
                    LabeledContent("\(DashboardWording.shortDate(night.iso)), \(ClockText.minute(night.bedMinute))",
                                   value: "Readiness \(night.readiness)")
                }
            }
        }
    }
}
