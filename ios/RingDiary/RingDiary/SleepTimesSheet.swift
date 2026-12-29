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
        .opensSheet(open)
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
                            picker(SleepTimesWording.fellAsleep, choices.starts, start) { (self.start, failed) = ($0, false) }
                            picker(SleepTimesWording.wokeUp, choices.ends, end) { (self.end, failed) = ($0, false) }
                        } footer: {
                            Text(footer(choices)).foregroundStyle(Ink.secondary)
                        }
                        if choices.earlierLost {
                            Text(SleepTimesWording.earlierLost).foregroundStyle(Ink.secondary)
                        }
                        if choices.corrected {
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
                    Button("Save") { save(correction) }.disabled(saving || !fits || !changed)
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

    private func footer(_ choices: SleepTimeChoices) -> String {
        if choices.starts.count == 1, choices.ends.count == 1 { return SleepTimesWording.nothingToChoose }
        guard fits, let start, let end else { return SleepTimesWording.tooShort }
        return choices.isShort(start: start, end: end) ? SleepTimesWording.shortNight : SleepTimesWording.footer
    }

    private var fits: Bool {
        guard let choices, let start, let end else { return false }
        return choices.fits(start: start, end: end)
    }

    private var changed: Bool { start != choices?.start || end != choices?.end }

    private var correction: SleepCorrection? {
        guard let choices, let start, let end else { return nil }
        return choices.correction(start: start, end: end)
    }

    private func save(_ correction: SleepCorrection?) {
        saving = true
        Task {
            failed = !(await ring.correctSleep(day, to: correction))
            // Refused when a sync brought another night meanwhile: the times on offer are that night's now, so that the
            // next Save can work. During the sync there are none, and the ones on the page stay.
            if failed, let now = await ring.sleepTimeChoices(day), now != choices {
                (choices, start, end) = (now, now.start, now.end)
            }
            saving = false
            if !failed { dismiss() }
        }
    }
}
