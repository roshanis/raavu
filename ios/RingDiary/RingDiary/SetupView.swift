import RingDiaryCore
import RingSync
import SwiftUI

/// The first setup (`FirstSetup`): "Do you have a ring?", then the ring's screen or the example morning, then the feature
/// tour. The phone finds and reads its own ring, with no computer at all; a phone that chose a Mac folder before 0.6.0
/// never comes here.
struct SetupView: View {
    @EnvironmentObject var ring: RingSyncModel

    var body: some View {
        switch ring.setupStep {
        case nil: SetupQuestion()
        case .ring?: SetupRing()
        case .example?: SetupExample()
        case .tour?: SetupTour()
        }
    }
}

/// A setup screen: words that scroll when they are too tall, over its buttons. `back`: the way to the screen before.
private struct SetupPage<Content: View, Buttons: View>: View {
    var back: (() -> Void)? = nil
    @ViewBuilder let content: Content
    @ViewBuilder let buttons: Buttons

    var body: some View {
        GeometryReader { page in
            ScrollView {
                VStack(alignment: .leading, spacing: Space.xxl) { content }
                    .padding(.horizontal, Space.xxl)
                    .padding(.vertical, Space.xxl)
                    // Centred in the space above the button; it scrolls when the text is too large to fit.
                    .frame(maxWidth: .infinity, minHeight: page.size.height, alignment: .leading)
            }
        }
        .background(Surface.page)
        .safeAreaInset(edge: .top, spacing: 0) {
            if let back {
                Button(action: back) {
                    Label(FirstSetup.back, systemImage: "chevron.left").frame(minHeight: 44)
                }
                .padding(.horizontal, Space.xxl)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Surface.page)
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: Space.m) { buttons }
                .padding(.horizontal, Space.xxl)
                .padding(.top, Space.m)
                .padding(.bottom, Space.s)
                .background(Surface.page)
        }
    }
}

private struct SetupQuestion: View {
    @EnvironmentObject var ring: RingSyncModel

    var body: some View {
        SetupPage {
            BrandMark(size: 96)
            VStack(alignment: .leading, spacing: Space.s) {
                SetupTitle("Raavu")
                SetupText(FirstSetup.promise)
                SetupNote(Wording.notMedical)
            }
            VStack(alignment: .leading, spacing: Space.s) {
                Text(FirstSetup.question)
                    .font(.title2.bold())
                    .foregroundStyle(Ink.primary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                SetupNote(FirstSetup.supported)
            }
        } buttons: {
            SetupMainButton(FirstSetup.yes) { ring.startWithRing() }
            SetupSecondButton(FirstSetup.no) { ring.showExample() }
        }
    }
}

private struct SetupRing: View {
    @EnvironmentObject var ring: RingSyncModel
    @State private var askingAnother = false

    var body: some View {
        let saved = ring.hasRing
        let phase = FirstSetup.phase(ringSaved: saved, finding: ring.isFinding, connecting: ring.connectingTo != nil,
                                     searched: ring.searched, found: ring.candidates.count)
        SetupPage(back: saved || ring.isFinding ? nil : { ring.backToQuestion() }) {
            SetupTitle(phase == .saved ? FirstSetup.savedTitle(ring.firstSync) : phase.title)
            if let problem = ring.choiceMessage { SetupProblem(problem) }
            if ring.choiceMessage == RingWording.bluetoothNotAllowed, let settings = URL(string: UIApplication.openSettingsURLString) {
                Button(FirstSetup.openSettings) { UIApplication.shared.open(settings) }
            }
            switch phase {
            case .ready:
                VStack(alignment: .leading, spacing: Space.l) {
                    ForEach(Array(FirstSetup.steps.enumerated()), id: \.offset) { SetupStepRow(number: $0.offset + 1, text: $0.element) }
                }
                .dashCard()
            case .looking: SetupWaiting(text: "Looking for rings…")
            case .nothingFound: SetupText(RingWording.nothingFound)
            case .found: found
            case .connecting:
                SetupPairing()
                SetupWaiting(text: RingWording.connecting(to: ring.connectingTo?.name))
            case .saved: SetupSaved()
            }
            if phase.saysChanges { SetupChanges() }
        } buttons: {
            if phase == .saved {
                SetupMainButton(FirstSetup.goOn(tourSeen: ring.tourSeen)) { ring.leaveSetup() }
            } else if let search = phase.search {
                if phase == .found {
                    // The rings above are what to tap; this one is only for a ring that isn't among them.
                    SetupSecondButton(search) { ring.findRing() }
                } else {
                    SetupMainButton(search) { ring.findRing() }
                }
            }
            if phase == .saved {
                // A sync has the ring until it ends; the search would not start before that.
                Button(FirstSetup.chooseAnother) { askingAnother = true }
                    .disabled(ring.isFinding || ring.isSyncing)
                    .alert(FirstSetup.chooseAnotherTitle, isPresented: $askingAnother) {
                        Button(FirstSetup.chooseAnother) { ring.findRing() }
                        Button("Cancel", role: .cancel) {}
                    } message: {
                        Text(FirstSetup.chooseAnotherNote)
                    }
            } else if saved {
                Button(FirstSetup.keepSaved) { ring.keepSavedRing() }
                    .disabled(ring.isFinding)
            } else {
                Button(FirstSetup.later) { ring.leaveSetup() }
                    .disabled(ring.connectingTo != nil)
            }
        }
    }

    /// The rings in reach. They come before the changes, so one can be seen at once at the largest text size too; the
    /// screen before the search has said the changes already.
    @ViewBuilder private var found: some View {
        SetupText(FirstSetup.onlyYours)
        VStack(alignment: .leading, spacing: Space.l) {
            if ring.candidates.contains(where: { ring.mustBeAlone($0) }) { SetupText(FirstSetup.sameNamesNote) }
            if ring.candidates.count > 1, ring.candidates[0].pairedToThisPhone { SetupText(FirstSetup.pairedFirst) }
            ForEach(ring.candidates) { candidate in
                Button {
                    ring.choose(candidate)
                } label: {
                    RingCandidateLabel(candidate: candidate)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(ring.isFinding || ring.mustBeAlone(candidate))
            }
        }
        .dashCard()
        .asksBeforeAnotherRing()
    }
}

/// What a tap on the ring changes on it: always in view as a whole, with the exact values one tap away.
private struct SetupChanges: View {
    @EnvironmentObject var ring: RingSyncModel

    var body: some View {
        VStack(alignment: .leading, spacing: Space.l) {
            SetupText(FirstSetup.changesTitle)
            ForEach(Array(FirstSetup.changes(ring.loggingPrefs).enumerated()), id: \.offset) {
                SetupStepRow(number: $0.offset + 1, text: $0.element)
            }
            DisclosureGroup(FirstSetup.exactChanges) {
                VStack(alignment: .leading, spacing: Space.s) {
                    ForEach(RingWording.firstSyncChanges(ring.loggingPrefs), id: \.self) { SetupNote($0) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, Space.s)
            }
            .font(DashFont.body)
        }
        .dashCard()
    }
}

private struct SetupWaiting: View {
    let text: String

    var body: some View {
        HStack(spacing: Space.s) {
            ProgressView()
            SetupText(text)
        }
        .accessibilityElement(children: .combine)
    }
}

/// The one thing to do while iOS connects to the ring for the first time.
private struct SetupPairing: View {
    var body: some View {
        Label {
            Text(FirstSetup.pairing)
                .font(DashFont.cardTitle)
                .foregroundStyle(Ink.primary)
                .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: "hand.tap").foregroundStyle(Ink.primary)
        }
        .dashCard()
    }
}

/// The saved ring: how far its first sync got, and what comes next.
private struct SetupSaved: View {
    @EnvironmentObject var ring: RingSyncModel

    var body: some View {
        if ring.firstSync.isRunning, !ring.pairedToThisPhone { SetupPairing() }
        SetupFirstSync()
        VStack(alignment: .leading, spacing: Space.xl) {
            ForEach(FirstSetup.nextLines(ring.firstSync)) { line in
                VStack(alignment: .leading, spacing: 2) {
                    Text(line.title).font(DashFont.cardTitle).foregroundStyle(Ink.primary)
                    SetupText(line.detail)
                }
                .accessibilityElement(children: .combine)
            }
        }
        .dashCard()
    }
}

/// The first sync: its progress, or what is known about it. Opening the app again hides nothing that is still to be done.
private struct SetupFirstSync: View {
    @EnvironmentObject var ring: RingSyncModel
    @State private var showsDetails = false

    var body: some View {
        VStack(alignment: .leading, spacing: Space.l) {
            Label {
                Text(FirstSetup.ringSaved(ring.ringName)).foregroundStyle(Ink.primary)
            } icon: {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(Status.good)
            }
            let sync = ring.firstSync
            if sync.isRunning {
                ProgressView(value: ring.syncFraction ?? 0) {
                    Text(ring.syncStageLabel ?? "Reading your ring…")
                        .font(.footnote)
                        .foregroundStyle(Ink.secondary)
                }
                .tint(Ink.primary)
                SetupNote(sync.readInWhole ? FirstSetup.laterSyncRunning : FirstSetup.canContinue)
            }
            if sync.offersSync {
                SetupText(FirstSetup.FirstSync.unfinished)
                DisclosureGroup(FirstSetup.FirstSync.details, isExpanded: $showsDetails) { results(sync) }
                    .font(DashFont.body)
            } else {
                results(sync)
            }
            if !sync.isRunning {
                let problem = ring.message ?? FirstSetup.problemText(ring.syncProblem)
                if let problem { SetupProblem(problem) }
                if sync.offersSync || problem != nil {
                    Button(FirstSetup.syncAgain) { ring.syncNow() }
                        .disabled(ring.isSyncing)   // a steps-only read has the ring
                }
            }
        }
        .dashCard()
    }

    private func results(_ sync: FirstSetup.FirstSync) -> some View {
        VStack(alignment: .leading, spacing: Space.s) {
            ForEach(sync.result, id: \.self) { SetupText($0) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct SetupProblem: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Label {
            Text(text).foregroundStyle(Status.fairInk).fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: "exclamationmark.circle.fill").foregroundStyle(Status.fair)
        }
    }
}

/// For someone without a ring: the example, then the tour. Neither asks for Bluetooth or anything else.
private struct SetupExample: View {
    @EnvironmentObject var ring: RingSyncModel

    var body: some View {
        SetupPage(back: { ring.backToQuestion() }) {
            ExampleMorningView()
        } buttons: {
            SetupMainButton(FirstSetup.goOn(tourSeen: ring.tourSeen)) { ring.leaveSetup() }
            Button(FirstSetup.haveRing) { ring.startWithRing() }
        }
    }
}

/// Everything Raavu can do (`FeatureTour`), a few at a time, once. "Skip" leaves it at any page.
private struct SetupTour: View {
    @EnvironmentObject var ring: RingSyncModel
    @State private var page = 0
    @AccessibilityFocusState private var titleIsRead: Bool

    var body: some View {
        let last = page == FeatureTour.pages.count - 1
        SetupPage(back: page == 0 ? nil : { turn(to: page - 1) }) {
            VStack(alignment: .leading, spacing: Space.s) {
                SetupNote("\(FeatureTour.title) · \(FeatureTour.position(page))")
                SetupTitle(FeatureTour.pages[page].title)
                    .accessibilityFocused($titleIsRead)
            }
            VStack(alignment: .leading, spacing: Space.xl) {
                ForEach(FeatureTour.pages[page].features) { FeatureRow(feature: $0) }
            }
            .dashCard()
        } buttons: {
            if !last {
                SetupMainButton(FeatureTour.next) { turn(to: page + 1) }
                Button(FeatureTour.skip) { ring.finishSetup() }
            } else if ring.hasRing {
                SetupMainButton(FirstSetup.done) { ring.finishSetup() }
            } else {
                SetupMainButton(FirstSetup.haveRing) { ring.startWithRing() }
                Button(FirstSetup.openWithoutRing) { ring.finishSetup() }
            }
        }
        .id(page)   // a new page starts at its top
#if DEBUG && targetEnvironment(simulator)
        .onAppear { if let demo = ring.demoTourPage, page == 0 { page = demo } }
#endif
    }

    private func turn(to next: Int) {
        page = next
        titleIsRead = true
    }
}

// MARK: pieces

/// White on deep green; near-white on a raised green in dark mode (Surface.prominent).
private struct SetupMainButton: View {
    let title: String
    let action: () -> Void
    init(_ title: String, action: @escaping () -> Void) {
        self.title = title
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Text(title).foregroundStyle(Ink.onProminent).frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .tint(Surface.prominent)
        .controlSize(.large)
    }
}

/// The other answer to a question, as wide as the main one.
private struct SetupSecondButton: View {
    let title: String
    let action: () -> Void
    init(_ title: String, action: @escaping () -> Void) {
        self.title = title
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Text(title).foregroundStyle(Ink.primary).frame(maxWidth: .infinity)
        }
        .buttonStyle(.bordered)
        .controlSize(.large)
    }
}

private struct SetupTitle: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.largeTitle.bold())
            .foregroundStyle(Ink.primary)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
    }
}

private struct SetupText: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(DashFont.body)
            .foregroundStyle(Ink.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

private struct SetupNote: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(Ink.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// One numbered line: its number in a small disc, then the words. No symbol as well: the number is the one
/// marker, and every line's words start at the same place.
private struct SetupStepRow: View {
    let number: Int
    let text: String
    @ScaledMetric(relativeTo: .footnote) private var badge: CGFloat = 26

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.m) {
            Text("\(number)")
                .font(.footnote.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(Ink.primary)
                .frame(width: badge, height: badge)
                .background(Surface.track, in: Circle())
            Text(text)
                .font(DashFont.body)
                .foregroundStyle(Ink.primary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(number). \(text)")
    }
}
