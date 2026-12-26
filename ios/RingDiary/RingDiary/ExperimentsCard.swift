import RingDiaryCore
import RingKit
import SwiftUI

/// experiments.json next to ring.db and day-tags.json in Library/Application Support/Ring.
enum ExperimentStore {
    static func url() throws -> URL {
        try RingFolder.file(ExperimentFile.name)
    }

    static func read() -> ExperimentFile.Contents {
        guard let file = try? url() else { return .unreadable }
        return ExperimentFile.read(file)
    }
}

extension ExperimentDay {
    /// `wholeSteps`: whether the ring has sent all of the day's steps (`RingHistory.wholeStepDays`).
    init(_ d: TrendDay, wholeSteps: Bool) {
        self.init(day: d.iso, inBedMinutes: d.nightMinutes, asleepMinutes: d.asleepMinutes, bedtimeMinute: d.bedtimeMinute,
                  restingHR: d.restingHR, hrv: d.hrv, steps: wholeSteps ? d.steps : nil, warningNights: d.warningNights)
    }
}

/// The experiments the person started, each with its answer, and the list to start one from (docs/SCORES.md "Personal
/// experiments"). The answers are worked out here each time and never stored: an experiment that began before the trend
/// days gets its own days from the ring's history.
struct PersonalExperimentsCard: View {
    let today: String
    let lastNightIn: Bool
    let index: DashboardIndex
    /// Sample mode: made-up experiments, never kept.
    let sample: Bool
    /// Sample mode only: "Show the numbers" open, for a screenshot.
    var demoNumbers = false
    /// Sample mode only: "Past experiments" open, for a screenshot.
    var demoPast = false

    @EnvironmentObject private var ring: RingSyncModel
    @Environment(\.scenePhase) private var scenePhase
    @State private var contents: ExperimentFile.Contents? = nil
    /// Tags or check-ins that a damaged file no longer gives: without them an answer can be another one.
    @State private var lost: [String] = []
    @State private var tagLog = DayTagLog()
    @State private var checkIns = MorningCheckInLog()
    /// The days before the trend days, and which ones were read (a day without data is not among them).
    @State private var older: [ExperimentDay] = []
    @State private var olderRead: [ExperimentLog.DayRange] = []
    @State private var olderFailed = false
    /// What `older` was read for: a return to the app reads it again only when that has changed. A long one reads years.
    @State private var olderFor: OlderKey? = nil
    /// Goes up with "Try again" under nights that could not be read.
    @State private var attempt = 0
    @State private var saveFailed = false
    @State private var showPicker = false
    @State private var showPast = false
    @State private var chosenDays = PersonalExperiment.defaultDays
    @State private var chosenMode = ExperimentMode.days
    @State private var openNumbers: Set<String> = []
    /// The experiment whose Remove was tapped, waiting for the confirmation.
    @State private var removing: PersonalExperiment? = nil

    /// Read again after a sync, when a sync that was in the way ends, and when an experiment asks for other days.
    private struct OlderKey: Equatable {
        let version: Int
        let syncing: Bool
        let active: Bool
        let days: [ExperimentLog.DayRange]
        let steps: Bool
        let attempt: Int
    }

    private var olderKey: OlderKey {
        OlderKey(version: ring.phoneDataVersion, syncing: ring.isSyncing, active: scenePhase == .active, days: olderDays,
                 steps: readsSteps, attempt: attempt)
    }

    private var olderDays: [ExperimentLog.DayRange] {
        sample ? [] : ExperimentLog(experiments: needed).olderDays(today: index.today)
    }

    /// The experiments whose nights are needed: the past ones once the person opens them.
    private var needed: [PersonalExperiment] {
        (contents?.shownLog?.experiments ?? []).filter { showPast || !$0.isPast(today: today) }
    }

    /// Which days have all of their steps takes longer to read, so only for an experiment on them.
    private var readsSteps: Bool { needed.contains { $0.habit == .steps } }

    private var days: [ExperimentDay] {
        if sample { return ExperimentSample(today: today).days }
        return older + index.trends.map { ExperimentDay($0, wholeSteps: index.wholeStepDays.contains($0.iso)) }
    }

    var body: some View {
        DashCard(title: "Personal experiments") {
            if let contents, let log = contents.shownLog {
                let nights = days
                VStack(alignment: .leading, spacing: Space.m) {
                    ForEach([contents.notice].compactMap { $0 } + lost, id: \.self) { ChartCaption($0) }
                    if log.experiments.isEmpty {
                        ChartCaption("Test one habit on your own nights: how you sleep with it, and without it.")
                    }
                    ForEach(log.experiments.filter { !$0.isPast(today: today) }) { exp in
                        experimentRow(exp, log, days: nights)
                    }
                    if saveFailed {
                        ChartCaption(ExperimentEvaluator.saveFailedNotice)
                    }
                    past(log.experiments.filter { $0.isPast(today: today) }, log, days: nights)
                    picker(log)
                }
            } else if contents == .unreadable {
                VStack(alignment: .leading, spacing: Space.s) {
                    ChartCaption(ExperimentEvaluator.unreadableNotice)
                    Button("Try again") { load() }
                        .font(DashFont.body)
                }
            }
        }
        .onAppear { load() }
        .onChange(of: ring.entriesVersion) { _, _ in load() }
        .task(id: olderKey) { await readOlder() }
        .confirmationDialog("Remove this experiment?", isPresented: Binding(
            get: { removing != nil }, set: { if !$0 { removing = nil } }), titleVisibility: .visible) {
            Button("Remove", role: .destructive) {
                if let id = removing?.id { mutate { $0.remove(id: id) } }
                removing = nil
            }
            Button("Cancel", role: .cancel) { removing = nil }
        } message: {
            Text("Your daily tags stay as they are.")
        }
    }

    // MARK: one experiment

    /// The ones that ended over a week ago, folded away with their answers.
    @ViewBuilder private func past(_ ended: [PersonalExperiment], _ log: ExperimentLog, days: [ExperimentDay]) -> some View {
        if !ended.isEmpty {
            DisclosureGroup(isExpanded: $showPast) {
                VStack(alignment: .leading, spacing: Space.m) {
                    ForEach(ended) { experimentRow($0, log, days: days) }
                }
                .padding(.top, Space.s)
            } label: {
                Text("Past experiments (\(ended.count))")
                    .font(DashFont.body)
                    .foregroundStyle(Ink.primary)
            }
        }
    }

    @ViewBuilder private func experimentRow(_ exp: PersonalExperiment, _ log: ExperimentLog, days: [ExperimentDay]) -> some View {
        VStack(alignment: .leading, spacing: Space.s) {
            if sample || ExperimentLog.isRead(exp, today: index.today, read: olderRead) {
                let outcome = ExperimentEvaluator.evaluate(exp, log: tagLog, checkIns: checkIns, days: days, today: today,
                                                           lastNightIn: lastNightIn)
                heading(exp, sure: outcome.confidence.label)
                caption(outcome.progressLine)
                line(outcome.summaryLine)
                if let answer = outcome.headline { ExperimentAnswerRows(answer: answer) }
                caption(outcome.detailNote)
                if let answer = outcome.headline { numbers(exp, answer, outcome.others) }
                actions(exp, canFinish: exp.isRunning(today: today),
                        canKeepGoing: log.canKeepGoing(exp, today: today))
            } else {
                heading(exp, sure: "")
                caption(olderFailed ? "Its nights could not be read just now."
                        : ring.isSyncing ? "Its nights are read when the sync is done." : "Reading its nights…")
                if olderFailed {
                    Button("Try again") { attempt += 1 }
                        .font(DashFont.body)
                }
                actions(exp, canFinish: exp.isRunning(today: today))
            }
        }
        .padding(.vertical, Space.xs)
    }

    private func heading(_ exp: PersonalExperiment, sure: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Label(exp.title, systemImage: exp.habit.symbol)
                .font(DashFont.body.weight(.semibold))
                .foregroundStyle(Ink.primary)
            Spacer(minLength: Space.s)
            caption(sure).multilineTextAlignment(.trailing)
        }
    }

    private func line(_ text: String) -> some View {
        Text(text).font(DashFont.body).foregroundStyle(Ink.primary).fixedSize(horizontal: false, vertical: true)
    }

    private func caption(_ text: String) -> some View {
        Text(text).font(DashFont.caption).foregroundStyle(Ink.secondary).fixedSize(horizontal: false, vertical: true)
    }

    /// Every reading with its nights. The other readings are only here, so the card says one thing by itself.
    private func numbers(_ exp: PersonalExperiment, _ headline: ExperimentAnswer, _ others: [ExperimentAnswer]) -> some View {
        DisclosureGroup(isExpanded: Binding(
            get: { openNumbers.contains(exp.id) },
            set: { if $0 { openNumbers.insert(exp.id) } else { openNumbers.remove(exp.id) } })) {
            VStack(alignment: .leading, spacing: Space.l) {
                ForEach([headline] + others, id: \.measure) { answer in
                    VStack(alignment: .leading, spacing: Space.xs) {
                        ExperimentAnswerRows(answer: answer, showsNights: true)
                        if answer.measure != headline.measure {
                            caption([answer.sentence, answer.basis].compactMap { $0 }.joined(separator: " "))
                        }
                    }
                }
                caption(ExperimentEvaluator.chanceNote)
            }
            .padding(.top, Space.s)
        } label: {
            Text(AskTexts.showNumbers)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(DashFont.body)
        .tint(Ink.secondary)
    }

    private func actions(_ exp: PersonalExperiment, canFinish: Bool, canKeepGoing: Bool = false) -> some View {
        HStack(spacing: Space.m) {
            if canKeepGoing {
                Button("Keep going") { mutate { $0.keepGoing(id: exp.id, today: today) } }
                    .font(DashFont.caption.weight(.semibold))
            }
            if canFinish {
                Button("Finish") { mutate { $0.finish(id: exp.id, on: today) } }
                    .font(DashFont.caption.weight(.semibold))
            }
            Button("Remove", role: .destructive) { removing = exp }
                .font(DashFont.caption)
        }
        .frame(minHeight: 44)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(exp.title)
    }

    // MARK: starting one

    private func picker(_ log: ExperimentLog) -> some View {
        DisclosureGroup(isExpanded: $showPicker) {
            VStack(alignment: .leading, spacing: Space.s) {
                caption("From your ring. Looks back over the last \(PersonalExperiment.defaultDays) days, with nothing to tag.")
                ForEach(ExperimentHabit.all.filter { $0.tag == nil }, id: \.self) { startRow($0, log) }
                caption("From your daily tags.").padding(.top, Space.s)
                Picker("How to compare", selection: $chosenMode) {
                    ForEach([ExperimentMode.days, .habit], id: \.self) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                caption(chosenMode == .habit
                        ? "Keep it every day, against the \(chosenDays) days before you start. Today asks each evening."
                        : "Some days with it and some without. Tag your days on Today for:")
                Picker("Length", selection: $chosenDays) {
                    Text("14 days").tag(14)
                    Text("28 days").tag(28)
                }
                .pickerStyle(.segmented)
                ForEach(ExperimentHabit.all.filter { chosenMode == .habit ? $0.tag?.daily != nil : $0.tag != nil }, id: \.self) {
                    startRow($0, log)
                }
            }
            .padding(.top, Space.s)
        } label: {
            Text(log.experiments.isEmpty ? "Start an experiment" : "Start another experiment")
                .font(DashFont.body)
                .foregroundStyle(Ink.primary)
        }
    }

    private func startRow(_ habit: ExperimentHabit, _ log: ExperimentLog) -> some View {
        let running = log.experiments.first { $0.habit == habit && $0.isRunning(today: today) }
        return Button {
            mutate { $0.start(habit, today: today, targetDays: chosenDays, mode: habit.tag == nil ? .days : chosenMode) }
            showPicker = false
        } label: {
            HStack(spacing: Space.s) {
                Image(systemName: habit.symbol)
                    .foregroundStyle(Metric.sleepInk)
                    .frame(width: 26)
                    .accessibilityHidden(true)
                Text((chosenMode == .habit ? habit.tag?.daily?.title : nil) ?? habit.title)
                    .font(DashFont.body)
                    .foregroundStyle(Ink.primary)
                Spacer(minLength: Space.xs)
                Text(running?.mode.runningLabel(chosen: chosenMode) ?? (habit.tag == nil ? "Look back" : "Start"))
                    .font(DashFont.caption.weight(.semibold))
                    .foregroundStyle(running == nil ? Metric.sleepInk : Ink.secondary)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(running != nil)
    }

    // MARK: reading and saving

    private func load() {
        saveFailed = false
        guard !sample else {
            let made = ExperimentSample(today: today)
            if contents == nil { contents = .log(made.log) }
            (tagLog, checkIns) = (made.tags, made.checkIns)
            if demoNumbers, let steps = made.log.experiments.first(where: { $0.habit == .steps }) { openNumbers = [steps.id] }
            if demoPast { showPast = true }
            return
        }
        // Without its tags or check-ins an experiment would show another answer, so it waits for all three.
        let tagFile = DayTagStore.read(), checkInFile = MorningCheckInStore.read()
        guard let tags = tagFile.shownLog, let felt = checkInFile.shownLog else {
            contents = .unreadable
            return
        }
        lost = [tagFile.notice, checkInFile.notice].compactMap { $0 }
        (contents, tagLog, checkIns) = (ExperimentStore.read(), tags, felt)
    }

    private func readOlder() async {
        let key = olderKey, ranges = key.days
        guard key.active, key != olderFor, !ranges.isEmpty, let store = ring.dashboardStore else { return }
        (olderFailed, olderFor) = (false, nil)
        var found: [ExperimentDay] = []
        do {
            for range in ranges {
                guard let first = RingDay(iso: range.first), let last = RingDay(iso: range.last) else { continue }
                found += try await store.experimentDays(from: first, through: last, steps: key.steps)
                try Task.checkCancellation()
            }
        } catch is CancellationError {
            return
        } catch PhoneRingStore.StoreError.busy {
            return   // a sync is running: `OlderKey` starts this again when it ends
        } catch {
            // Not the nights from before an import or a sync: they may have changed.
            (older, olderRead, olderFailed) = ([], [], true)
            return
        }
        (older, olderRead, olderFor) = (found, ranges, key)
    }

    private func mutate(_ edit: (inout ExperimentLog) -> Void) {
        // To what the file has now: a restored backup may have added experiments since the card read it.
        guard let was = sample ? contents : ExperimentStore.read(), var log = was.shownLog else {
            saveFailed = true
            return
        }
        edit(&log)
        do {
            if !sample { try ExperimentFile.save(log, to: try ExperimentStore.url(), was: was) }
            contents = .log(log)
            saveFailed = false
            // Daily tags on Today asks about a running one.
            if !sample { ring.entriesChanged() }
        } catch {
            saveFailed = true
        }
    }
}

/// One reading over its steps: a row each with the average and how it differs from the first. The step where the change
/// begins has a border and bold text. With `showsNights` each row also has its nights, as a count and a dot each.
struct ExperimentAnswerRows: View {
    let answer: ExperimentAnswer
    var showsNights = false

    var body: some View {
        VStack(alignment: .leading, spacing: Space.xs) {
            Text(answer.measure.title)
                .font(DashFont.caption.weight(.semibold))
                .foregroundStyle(Ink.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            ForEach(Array(answer.steps.enumerated()), id: \.offset) { _, step in
                VStack(alignment: .leading, spacing: Space.xs) {
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .firstTextBaseline, spacing: Space.s) {
                            name(step)
                            Spacer(minLength: Space.s)
                            value(step)
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            name(step)
                            value(step)
                        }
                    }
                    if showsNights {
                        dots(step)
                        Text("\(step.nights) \(step.nights == 1 ? "night" : "nights")")
                            .font(DashFont.caption)
                            .foregroundStyle(Ink.secondary)
                    }
                }
                .padding(.horizontal, Space.s)
                .padding(.vertical, Space.xs)
                .frame(maxWidth: .infinity, alignment: .leading)
                .overlay(RoundedRectangle(cornerRadius: Radius.inner, style: .continuous)
                    .strokeBorder(step.begins ? Ink.primary : Surface.hairline, lineWidth: step.begins ? 1.5 : 1))
                .accessibilityElement(children: .combine)
            }
        }
    }

    private func name(_ step: ExperimentStep) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(step.name)
                .accessibilityLabel(step.begins ? "\(step.name), where the change begins" : step.name)
                .font(DashFont.body.weight(step.begins ? .semibold : .regular))
                .foregroundStyle(Ink.primary)
            if let detail = step.detail {
                Text(detail).font(DashFont.caption).foregroundStyle(Ink.secondary)
            }
        }
    }

    private func value(_ step: ExperimentStep) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.s) {
            if !step.note.isEmpty {
                Text(step.note)
                    .font(DashFont.caption.weight(step.begins ? .semibold : .regular))
                    .foregroundStyle(step.begins ? Ink.primary : Ink.secondary)
            }
            Text(step.value)
                .font(DashFont.body.weight(step.begins ? .semibold : .regular).monospacedDigit())
                .foregroundStyle(Ink.primary)
        }
    }

    /// A dot for each night, from the lowest of all steps on the left to the highest on the right.
    @ViewBuilder private func dots(_ step: ExperimentStep) -> some View {
        if !step.dots.isEmpty {
            GeometryReader { g in
                ForEach(Array(step.dots.enumerated()), id: \.offset) { _, x in
                    Circle()
                        .fill(Ink.secondary.opacity(0.55))
                        .frame(width: 7, height: 7)
                        .offset(x: x * (g.size.width - 7))
                }
            }
            .frame(height: 7)
            .accessibilityHidden(true)
        }
    }
}
