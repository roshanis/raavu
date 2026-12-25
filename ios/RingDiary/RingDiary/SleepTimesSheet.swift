import RingDiaryCore
import RingKit
import SwiftUI

/// Under a night's stages: the way to correct its times, and, once corrected, what the ring had recorded.
struct SleepTimesRow: View {
    let day: String
    let recorded: NightTimes?
    @State private var open = false

    var body: some View {
        VStack(alignment: .leading, spacing: Space.xs) {
            if let recorded, let from = WallClock.shown(recorded.startISO), let to = WallClock.shown(recorded.endISO) {
                ChartCaption(SleepTimesWording.corrected(from: from, to: to))
            }
            Button(SleepTimesWording.title) { open = true }
                .font(DashFont.caption.weight(.semibold))
                .frame(minHeight: 44, alignment: .leading)
        }
        .sheet(isPresented: $open) { SleepTimesSheet(day: day) }
    }
}

/// "Correct the sleep times": a later start or an earlier end for a night the ring began too early or ended too late.
/// Only cuts, at times where a stage begins or ends. The ring's own night stays stored.
struct SleepTimesSheet: View {
    let day: String
    @EnvironmentObject private var ring: RingSyncModel
    @Environment(\.dismiss) private var dismiss
    @State private var choices: SleepTimeChoices?
    @State private var start: WallMinute?
    @State private var end: WallMinute?
    @State private var looked = false
    @State private var failed = false
    @State private var saving = false

    var body: some View {
        NavigationStack {
            Form {
                Group {
                    if let choices, let start, let end {
                        Section {
                            picker(SleepTimesWording.fellAsleep, choices.starts, start) { self.start = $0 }
                            picker(SleepTimesWording.wokeUp, choices.ends, end) { self.end = $0 }
                        } footer: {
                            Text(tooShort ? SleepTimesWording.tooShort : SleepTimesWording.footer).foregroundStyle(Ink.secondary)
                        }
                        if choices.start != choices.recordedStart || choices.end != choices.recordedEnd {
                            Section { Button(SleepTimesWording.useRings) { save(nil) }.disabled(saving) }
                        }
                    } else if looked {
                        Text(SleepTimesWording.notNow).foregroundStyle(Ink.secondary)
                    }
                    if failed { Text(SleepTimesWording.notSaved).foregroundStyle(Ink.secondary) }
                }
                .listRowBackground(Surface.card)
            }
            .groupedPage()
            .navigationTitle(SleepTimesWording.sheetTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save(correction) }.disabled(saving || tooShort || !changed)
                }
            }
        }
        .task {
            choices = await ring.sleepTimeChoices(day)
            start = choices?.start
            end = choices?.end
            looked = true
        }
    }

    private func picker(_ title: String, _ times: [WallMinute], _ chosen: WallMinute,
                        set: @escaping (WallMinute) -> Void) -> some View {
        Picker(title, selection: Binding(get: { chosen }, set: set)) {
            ForEach(times, id: \.self) { Text(WallClock.shown($0.iso) ?? $0.iso).tag($0) }
        }
    }

    private var tooShort: Bool {
        guard let start, let end else { return false }
        return end.minutes(since: start) < SleepCorrection.shortestNight
    }

    private var changed: Bool { start != choices?.start || end != choices?.end }

    /// Only the sides that differ from the ring's: the other one goes on following the ring.
    private var correction: SleepCorrection? {
        guard let choices else { return nil }
        return SleepCorrection(start: start == choices.recordedStart ? nil : start, end: end == choices.recordedEnd ? nil : end)
    }

    private func save(_ correction: SleepCorrection?) {
        saving = true
        Task {
            failed = !(await ring.correctSleep(day, to: correction))
            saving = false
            if !failed { dismiss() }
        }
    }
}
