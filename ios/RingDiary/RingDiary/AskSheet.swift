import RingDiaryCore
import SwiftUI

/// "Ask Raavu": questions about your own nights, opened from Today's toolbar. The ready questions always
/// work. A typed question is answered only when it is on Ask's fixed list (`AskQuestions`, 0.5.2); otherwise the
/// card says so and shows questions from the list as buttons. When "Suggest questions with Apple Intelligence" is
/// on (off until the phone's owner turns it on), the model may add one "Did you mean ...?" button with the
/// closest question on the list; nothing is answered until it is tapped. The answer is always `AskRaavu`'s own
/// sentences, worked out in plain Swift. Nothing leaves the phone, nothing is kept, and nothing here changes any
/// data.
struct AskSheet: View {
    let nights: [AskNight]
    let tags: DayTagLog
    let today: String
    let lastNightIn: Bool
    /// Sample mode only, for the screenshots: a question off the list with a made-up suggestion.
    var demoDeclined = false
    /// Sample mode only, for the screenshots: a question asked by itself, with its numbers open.
    var demoQuery: AskQuery?

    static let appleKey = AskModelUse.switchKey
    @AppStorage(AskSheet.appleKey) private var useApple = false
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var busy = false
    @State private var answer: Answer?
    @State private var job: Task<Void, Never>?
    @State private var requests = AskRequests()
    /// "Try with sample nights" (Debug builds only): made-up nights and tags instead of this phone's, for
    /// showing Ask. Never kept. In a Release build there is no switch, so this stays false.
    @State private var sample = false
    /// "Show the numbers" under an answer; folded again for each question.
    @State private var numbersOpen = false
    @FocusState private var typing: Bool
    @Environment(\.scenePhase) private var scenePhase

    struct Answer: Equatable {
        var question: String
        /// The question on the list that was answered, to word the answer again when the phone's clock changes.
        var query: AskQuery?
        var facts: AskFacts?
        /// For a question not on the list: the closest one Apple Intelligence suggests, shown as a button.
        var suggestion: AskQuery?
        var sample = false
    }

    private var appleReady: Bool { AskWriter.available }

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: Space.l) {
                        ChartCaption(AskTexts.intro)
                        HStack(spacing: Space.s) {
                            TextField(AskTexts.placeholder, text: $text, axis: .vertical)
                                .lineLimit(1...3)
                                .focused($typing)
                                .submitLabel(.send)
                                .onSubmit { ask(text, query: nil) }
                                .padding(Space.m)
                                .background(Surface.card, in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
                            Button {
                                ask(text, query: nil)
                            } label: {
                                Image(systemName: "arrow.up.circle.fill").font(.title)
                            }
                            .disabled(busy || text.trimmingCharacters(in: .whitespaces).isEmpty)
                            .accessibilityLabel("Ask")
                        }
                        VStack(alignment: .leading, spacing: Space.s) {
                            ForEach(AskRaavu.readyQuestions, id: \.question) { item in
                                Button {
                                    text = ""
                                    ask(item.question, query: item.query)
                                } label: {
                                    questionLabel(item.question, on: Surface.card)
                                }
                                .disabled(busy)
                            }
                        }
                        if busy {
                            HStack(spacing: Space.s) {
                                ProgressView()
                                Text(useApple && appleReady ? AskTexts.thinkingApple : AskTexts.thinking)
                                    .foregroundStyle(Ink.secondary)
                            }
                        } else if let answer {
                            answerCard(answer).id("answer")
                        }
                        appleSwitch
#if DEBUG
                        // Debug builds only (0.6.0 pilot plan, issue 178 F.4): a tester's TestFlight build answers
                        // from their own nights, never from made-up ones.
                        Toggle(AskTexts.sampleToggle, isOn: $sample)
                            .tint(Status.good)
                            .padding(Space.m)
                            .background(Surface.card, in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
                            .onChange(of: sample) { _, _ in stopAsking() }
#endif
                        ChartCaption(AskTexts.footer)
                    }
                    .padding(Space.xl)
                }
                .background(Surface.page)
                // Eight questions stand above the answer, so it can come up below the edge of the screen.
                .onChange(of: answer) { old, new in
                    if let new, !demoDeclined, new.question != old?.question { proxy.scrollTo("answer", anchor: .top) }
                }
                .task {
                    if let demoQuery {
                        try? await Task.sleep(for: .milliseconds(600))
                        ask(AskQuestions.written(demoQuery), query: demoQuery)
                        try? await Task.sleep(for: .milliseconds(600))
                        numbersOpen = true
                    }
                    guard demoDeclined else { return }
                    answer = Answer(question: AskQuestions.sampleOffTheList, suggestion: .tag(.lateCaffeine))
                    try? await Task.sleep(for: .milliseconds(600))
                    proxy.scrollTo("suggestion", anchor: .top)
                }
            }
            .navigationTitle("Ask Raavu")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .onDisappear { job?.cancel() }
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active else { return }
            ClockText.followPhone()
        }
        // The locale notification can arrive after activation or while this answer stays on screen.
        .onChange(of: ClockText.style) { _, _ in
            if let query = answer?.query {
                answer?.facts = facts(for: query, sample: answer?.sample ?? false)
            }
        }
    }

    @ViewBuilder private func answerCard(_ a: Answer) -> some View {
        DashCard(title: (a.sample ? AskTexts.samplePrefix : "") + (a.facts?.title ?? "Ask Raavu")) {
            VStack(alignment: .leading, spacing: Space.m) {
                Text(a.question).font(DashFont.caption).foregroundStyle(Ink.secondary)
                if let facts = a.facts {
                    // Raavu's own sentences: every number and every comparison is the app's.
                    VStack(alignment: .leading, spacing: Space.xs) {
                        ForEach(Array(facts.lines.enumerated()), id: \.offset) { _, line in
                            Text(line).font(DashFont.body).foregroundStyle(Ink.primary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .textSelection(.enabled)
                    if !facts.numbers.isEmpty {
                        DisclosureGroup(isExpanded: $numbersOpen) {
                            VStack(alignment: .leading, spacing: Space.xs) {
                                ForEach(Array(facts.numbers.enumerated()), id: \.offset) { _, line in
                                    Text(line).font(DashFont.caption).foregroundStyle(Ink.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.top, Space.xs)
                            .textSelection(.enabled)
                        } label: {
                            // Set on the text itself: the group's label would centre a second line.
                            Text(AskTexts.showNumbers)
                                .multilineTextAlignment(.leading)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .font(DashFont.body)
                    }
                } else {
                    Text(AskQuestions.notOnList)
                        .font(DashFont.body)
                        .foregroundStyle(Ink.primary)
                        .fixedSize(horizontal: false, vertical: true)
                    if let s = a.suggestion {
                        // A suggestion, never an answer: tapping it asks the question as written on the button.
                        questionButton(AskTexts.didYouMean + AskQuestions.written(s), asks: s).id("suggestion")
                        ChartCaption(AskTexts.byApple)
                    }
                    ForEach(AskQuestions.examples.filter { $0 != a.suggestion }, id: \.label) { q in
                        questionButton(AskQuestions.written(q), asks: q)
                    }
                }
            }
        }
    }

    /// A question from the list as a button: tapping it asks exactly that question.
    @ViewBuilder private func questionButton(_ title: String, asks q: AskQuery) -> some View {
        Button {
            text = ""
            ask(AskQuestions.written(q), query: q)
        } label: {
            questionLabel(title, on: Surface.page)
        }
        .disabled(busy)
    }

    /// The look of every question button. A wrapped question keeps the same corners, so its text stays inside them.
    private func questionLabel(_ title: String, on surface: Color) -> some View {
        Text(title)
            .font(DashFont.body)
            .multilineTextAlignment(.leading)
            .padding(.horizontal, Space.m)
            .padding(.vertical, Space.s)
            .frame(minHeight: 44)
            .background(surface, in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
    }

    @ViewBuilder private var appleSwitch: some View {
        VStack(alignment: .leading, spacing: Space.xs) {
            Toggle(AskTexts.toggle, isOn: $useApple)
                .tint(Status.good)
                .disabled(AskModelUse.switchDisabled(switchOn: useApple, availability: AskWriter.availability))
                .onChange(of: useApple) { _, _ in stopAsking() }
            ChartCaption(appleReady ? AskTexts.toggleFooter : AskTexts.notAvailable)
        }
        .padding(Space.m)
        .background(Surface.card, in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
    }

    /// Ends the running question, if any, and clears the answer: after a switch nothing worked out before it
    /// may show.
    private func stopAsking() {
        job?.cancel()
        requests.invalidate()
        busy = false
        answer = nil
    }

    private func facts(for query: AskQuery, sample: Bool) -> AskFacts {
        let input = AskRaavu.inputs(sample: sample, today: today, nights: nights, tags: tags, lastNightIn: lastNightIn)
        return AskRaavu.facts(for: query, nights: input.nights, tags: input.tags, today: today,
                              lastNightIn: input.lastNightIn)
    }

    private func ask(_ question: String, query: AskQuery?) {
        let q = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, !busy else { return }
        typing = false
        busy = true
        numbersOpen = false
        let apple = AskModelUse.asksModel(switchOn: useApple, availability: AskWriter.availability)
        let sample = sample
        job?.cancel()
        let id = requests.start()
        job = Task { @MainActor in
            // Only a question on the list (or tapped from it) is answered; the model is asked only about a typed
            // question off the list that may get a suggestion (`AskQuestions.needsModel`), and its reply can only
            // become a suggestion button (`AskQuestions.outcome`, tested in AskQuestionsTests).
            // A switch or a newer question since: this answer must not show, and the newer one owns `busy`.
            guard let outcome = await AskQuestions.resolve(
                q, tapped: query, apple: apple,
                sort: { await AskWriter.sort($0, switchOn: apple).sorted },
                stillWanted: { requests.isCurrent(id) && !Task.isCancelled }) else { return }
            switch outcome {
            case .answer(let found):
                answer = Answer(question: q, query: found, facts: facts(for: found, sample: sample), suggestion: nil,
                                sample: sample)
            case .notOnList(let suggestion):
                answer = Answer(question: q, facts: nil, suggestion: suggestion, sample: sample)
            }
            busy = false
        }
    }
}

/// Ask Raavu's fixed texts.
enum AskTexts {
    static let intro = "Ask about your own days and nights. Answers come from the last 30 days on this iPhone."
    static let placeholder = "Ask about your sleep"
    static let thinking = "Looking at your nights…"
    static let thinkingApple = "Looking for the closest question Raavu answers…"
    static let didYouMean = "Did you mean: "
    static let byApple = "Suggested by Apple Intelligence on this iPhone. Tap it to ask; the answer is Raavu's own."
    static let toggle = "Suggest questions with Apple Intelligence"
    static let toggleFooter = "Raavu answers a fixed set of questions. When you type one it doesn't answer, Apple "
        + "Intelligence on this iPhone may suggest the closest one it does. Nothing is answered until you tap it."
    static let notAvailable = "Apple Intelligence isn't available on this iPhone right now. Typed questions are "
        + "answered when they are ones Raavu answers."
    static let sampleToggle = "Try with sample nights"
    static let showNumbers = "Show the numbers"
    static let samplePrefix = "Sample: "
    static let footer = "Nothing you ask leaves this iPhone or is kept. These answers only describe your own "
        + "readings, next to your own usual or your own other days."
}
