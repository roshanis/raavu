import RingDiaryCore
import SwiftUI

/// The one line on Today and on Trends that opens Experiments and habits: what runs, never a result (`ExperimentsLine`).
struct ExperimentsRow: View {
    let today: String
    /// Sample mode: made-up experiments.
    let sample: Bool
    let open: () -> Void
    @EnvironmentObject private var ring: RingSyncModel
    @AppStorage(ExperimentsLine.openedKey) private var opened = ""
    /// Nil until it is read, and while the file can't be: the line is there without a state.
    @State private var log: ExperimentLog? = nil

    var body: some View {
        let line = log.map { ExperimentsLine($0, today: today, opened: opened) }
        Button(action: open) {
            HStack(alignment: .firstTextBaseline, spacing: Space.s) {
                ViewThatFits(in: .horizontal) {
                    oneLine(line?.text, line)
                    oneLine(line?.short, line)
                    VStack(alignment: .leading, spacing: 2) {
                        title
                        state(line?.text, line)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                Image(systemName: "chevron.right").imageScale(.small).foregroundStyle(Ink.secondary)
                    .accessibilityHidden(true)
            }
            .dashCard()
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(ExperimentsLine.title)
        .accessibilityValue(line?.text ?? "")
        .accessibilityAddTraits(.isButton)
        .onAppear { load() }
        .onChange(of: ring.entriesVersion) { _, _ in load() }
    }

    private var title: some View {
        Text(ExperimentsLine.title).font(DashFont.body.weight(.semibold)).foregroundStyle(Ink.primary)
    }

    private func oneLine(_ text: String?, _ line: ExperimentsLine?) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.s) {
            title
            Spacer(minLength: Space.s)
            state(text, line)
        }
        .lineLimit(1)
    }

    /// News is in bold and in the main ink, not by colour alone.
    @ViewBuilder private func state(_ text: String?, _ line: ExperimentsLine?) -> some View {
        if let text, let line {
            Text(text)
                .font(DashFont.body.weight(line.isNew ? .semibold : .regular).monospacedDigit())
                .foregroundStyle(line.isNew ? Ink.primary : Ink.secondary)
        }
    }

    private func load() {
        log = sample ? ExperimentSample(today: today).log : ExperimentStore.read().shownLog
    }
}

/// Experiments and habits: the ones that run, the list to start one from, and the past ones.
struct ExperimentsPage: View {
    @ObservedObject var dash: DashboardModel
    @EnvironmentObject private var ring: RingSyncModel
    @EnvironmentObject private var model: SummaryModel
    @AppStorage(DisplayPreferences.privacyModeKey) private var privacyMode = false
    @AppStorage(ExperimentsLine.openedKey) private var opened = ""

    /// Sample mode only: the state a screenshot shows.
    private var demo: ExperimentsList.Demo? {
        model.isDemo ? model.demoScreen.flatMap(ExperimentsList.Demo.init(rawValue:)) : nil
    }

    var body: some View {
        let now = DashboardDates.fixedNow ?? Date()
        ScrollViewReader { proxy in
            ScrollView {
                if let index = dash.index {
                    let today = DashboardDates.wallDay(now) ?? index.today
                    ExperimentsList(today: today, lastNightIn: ring.lastNightIn(at: now), index: index, sample: model.isDemo, demo: demo)
                        .privacyCover(privacyMode)
                        .padding(.top, Space.l)
                        .padding(.bottom, Space.xxl + Space.xl)
                        // Covered, its answers were not seen.
                        .onChange(of: privacyMode, initial: true) { _, covered in
                            if !covered, !model.isDemo { opened = today }
                        }
                }
            }
            .task {
                guard demo == .past else { return }
                try? await Task.sleep(for: .milliseconds(600))
                proxy.scrollTo("past", anchor: .bottom)
            }
        }
        .dashPage()
        .navigationTitle(ExperimentsLine.title)
        .navigationBarTitleDisplayMode(.inline)
    }
}
