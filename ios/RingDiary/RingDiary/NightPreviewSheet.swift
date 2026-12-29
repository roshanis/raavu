import RingDiaryCore
import SwiftUI

/// Opens "Before you go to bed": on the evening's Tonight card and, with "Same order all day" on, which has no such card,
/// under "Tonight's bedtime" on the Last night card.
struct NightPreviewButton: View {
    /// The day the evening belongs to, also after midnight.
    let evening: String
    let bedMinute: Int
    @State private var isOpen = false

    var body: some View {
        Button(NightPreviewWording.open) { isOpen = true }
            .font(DashFont.caption.weight(.semibold))
            .multilineTextAlignment(.leading)
            .frame(minHeight: 44, alignment: .leading)
            .sheet(isPresented: $isOpen) { NightPreviewSheet(evening: evening, bedMinute: bedMinute) }
            .opensSheet(isOpen)
    }
}

/// "Before you go to bed": pick a bedtime and see what the person's own Readiness was after nights that began around it
/// (`NightPreview`). It looks back only.
struct NightPreviewSheet: View {
    /// The day this evening belongs to, also after midnight; the night ends on the next one.
    let evening: String
    @State var bedMinute: Int
    @EnvironmentObject private var ring: RingSyncModel
    @Environment(\.dismiss) private var dismiss
    /// The nights with a score, and those of them that can be put together.
    @State private var scored = 0
    @State private var nights: [PreviewNight]?
    @State private var looked = false

    var body: some View {
        NavigationStack {
            Form {
                Group {
                    if let nights {
                        if scored < NightPreview.minimumHistory {
                            Text(NightPreviewWording.learning(scored)).foregroundStyle(Ink.secondary)
                        } else {
                            found(nights)
                        }
                    } else if looked {
                        Text(NightPreviewWording.notNow).foregroundStyle(Ink.secondary)
                    } else {
                        ProgressView()
                    }
                }
                .listRowBackground(Surface.card)
            }
            .groupedPage()
            .navigationTitle(NightPreviewWording.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .task {
            if let all = await ring.previewNights() {
                let comparable = NightPreview.comparable(all)
                scored = all.count
                nights = comparable
            }
            looked = true
        }
    }

    @ViewBuilder private func found(_ nights: [PreviewNight]) -> some View {
        let clock = ClockText.minute(bedMinute)
        let preview = NightPreview.wakeDay(after: evening).flatMap { NightPreview.compute(bedMinute: bedMinute, wakeDay: $0, nights: nights) }
        Section {
            Stepper {
                // One above the other, so both stay whole beside the buttons at the largest text size.
                VStack(alignment: .leading, spacing: Space.xs) {
                    Text(NightPreviewWording.bedtime).foregroundStyle(Ink.secondary)
                    Text(clock).foregroundStyle(Ink.primary)
                }
            } onIncrement: {
                bedMinute = NightPreview.bedtime(from: bedMinute, later: true)
            } onDecrement: {
                bedMinute = NightPreview.bedtime(from: bedMinute, later: false)
            }
            Text(preview.map { NightPreviewWording.line($0, bedtime: clock) } ?? NightPreviewWording.tooFew(bedtime: clock))
                .foregroundStyle(Ink.primary)
        } footer: {
            VStack(alignment: .leading, spacing: Space.s) {
                Text(NightPreviewWording.footer)
                if let record = preview?.record { Text(NightPreviewWording.record(record)) }
            }
            .foregroundStyle(Ink.secondary)
        }
        if let preview {
            Section {
                ForEach(preview.nights, id: \.iso) { night in
                    LabeledContent {
                        Text("Readiness \(night.readiness)").foregroundStyle(Ink.secondary)
                    } label: {
                        Text("\(DashboardWording.shortDate(night.bedDay)), \(ClockText.minute(night.bedMinute))")
                            .foregroundStyle(Ink.primary)
                    }
                }
            } header: {
                Text(NightPreviewWording.nightsTitle(preview.nights.count)).foregroundStyle(Ink.secondary)
            }
        }
    }
}
