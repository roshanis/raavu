import RingDiaryCore
import SwiftUI

/// "Ask Raavu": questions about your own nights, opened from Today's toolbar. The ready questions always
/// work. A typed question is sorted by Apple Intelligence when its switch is on (off until the phone's owner
/// turns it on) and by fixed keywords otherwise. The facts are always worked out by `AskRaavu` in plain
/// Swift; Apple Intelligence may only word them, and its answer is shown only when it passes
/// RingKit's `AskCheck`. Nothing leaves the phone, nothing is kept, and nothing here changes any data.
struct AskSheet: View {
    let nights: [AskNight]
    let tags: DayTagLog
    let today: String
    let lastNightIn: Bool

    static let appleKey = "ask.appleIntelligence"
    @AppStorage(AskSheet.appleKey) private var useApple = false
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var busy = false
    @State private var answer: Answer?
    @State private var job: Task<Void, Never>?
    @State private var requests = AskRequests()
    /// "Try with sample nights": made-up nights and tags instead of this phone's, for showing Ask. Never kept.
    @State private var sample = false
    @FocusState private var typing: Bool

    struct Answer: Equatable {
        var question: String
        var facts: AskFacts?
        var worded: String?
        var note: String?
        var sample = false
    }

    private var appleReady: Bool { AskWriter.available }

    var body: some View {
        NavigationStack {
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
                                Text(item.question)
                                    .font(DashFont.body)
                                    .padding(.horizontal, Space.m)
                                    .frame(minHeight: 44)
                                    .background(Surface.card, in: Capsule())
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
                        answerCard(answer)
                    }
                    appleSwitch
                    Toggle(AskTexts.sampleToggle, isOn: $sample)
                        .tint(Status.good)
                        .padding(Space.m)
                        .background(Surface.card, in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
                        .onChange(of: sample) { _, _ in stopAsking() }
                    ChartCaption(AskTexts.footer)
                }
                .padding(Space.xl)
            }
            .background(Surface.page)
            .navigationTitle("Ask Raavu")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .onDisappear { job?.cancel() }
    }

    @ViewBuilder private func answerCard(_ a: Answer) -> some View {
        DashCard(title: (a.sample ? AskTexts.samplePrefix : "") + (a.facts?.title ?? "Ask Raavu")) {
            VStack(alignment: .leading, spacing: Space.m) {
                Text(a.question).font(DashFont.caption).foregroundStyle(Ink.secondary)
                if let facts = a.facts {
                    // Apple Intelligence's lead, with no numbers (`AskCheck.checkLead`), then Raavu's own
                    // sentences, which hold every number and every comparison.
                    if let lead = a.worded {
                        Text(lead)
                            .font(DashFont.body.weight(.semibold))
                            .foregroundStyle(Ink.primary)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                    }
                    VStack(alignment: .leading, spacing: Space.xs) {
                        ForEach(Array(facts.lines.enumerated()), id: \.offset) { _, line in
                            Text(line).font(DashFont.body).foregroundStyle(Ink.primary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .textSelection(.enabled)
                    if let note = a.note {
                        ChartCaption(note)
                    }
                } else {
                    Text(AskRaavu.notUnderstood)
                        .font(DashFont.body)
                        .foregroundStyle(Ink.primary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    @ViewBuilder private var appleSwitch: some View {
        VStack(alignment: .leading, spacing: Space.xs) {
            Toggle(AskTexts.toggle, isOn: $useApple)
                .tint(Status.good)
                .disabled(!useApple && !appleReady)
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

    private func ask(_ question: String, query: AskQuery?) {
        let q = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, !busy else { return }
        typing = false
        busy = true
        let apple = useApple && appleReady
        let sample = sample
        let nights = sample ? AskRaavu.sampleNights(today: today) : nights
        let tags = sample ? AskRaavu.sampleTags(days: AskRaavu.sampleDays(today: today)) : tags
        let today = today, lastNightIn = sample ? true : lastNightIn
        job?.cancel()
        let id = requests.start()
        job = Task { @MainActor in
            var sorted: AskRaavu.Sorted? = nil
            if query == nil, apple {
                sorted = await AskWriter.sort(q).sorted
            }
            // A switch or a newer question since: this answer must not show, and the newer one owns `busy`.
            guard requests.isCurrent(id), !Task.isCancelled else { return }
            // The model's "none" declines; only a missing or unreadable reply falls back to the keywords.
            guard let found = query ?? AskRaavu.understand(q, model: sorted) else {
                answer = Answer(question: q, facts: nil, worded: nil, note: nil, sample: sample)
                busy = false
                return
            }
            let facts = AskRaavu.facts(for: found, nights: nights, tags: tags, today: today, lastNightIn: lastNightIn)
            var worded: String? = nil
            if apple { worded = await AskWriter.word(question: q, facts: facts) }
            guard requests.isCurrent(id), !Task.isCancelled else { return }
            let note: String? = worded != nil ? AskTexts.byApple : (apple ? AskTexts.plainFallback : nil)
            answer = Answer(question: q, facts: facts, worded: worded, note: note, sample: sample)
            busy = false
        }
    }
}

/// Ask Raavu's fixed texts.
enum AskTexts {
    static let intro = "Ask about your own nights. Answers come from the last 30 days on this iPhone."
    static let placeholder = "Ask about your sleep"
    static let thinking = "Looking at your nights…"
    static let thinkingApple = "Apple Intelligence is looking at your nights…"
    static let byApple = "The first line was written on this iPhone by Apple Intelligence. Every number is Raavu's own."
    static let plainFallback = "Shown as Raavu's own sentences: Apple Intelligence's opening did not pass the app's checks this time."
    static let toggle = "Answer with Apple Intelligence"
    static let toggleFooter = "Apple Intelligence reads your typed question and writes a short opening on this "
        + "iPhone. The numbers, and how they compare, are always Raavu's own sentences."
    static let notAvailable = "Apple Intelligence isn't available on this iPhone right now, so questions are "
        + "matched by keywords and answers are shown as plain numbers."
    static let sampleToggle = "Try with sample nights"
    static let samplePrefix = "Sample: "
    static let footer = "Nothing you ask leaves this iPhone or is kept. These answers only describe your own "
        + "readings next to your own usual."
}
