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
    /// The first screen: its words stand in the middle. On the others they begin under the line with Back, which is there
    /// without a button too, so the title stays in its place from one screen to the next.
    var isFirst = false
    var back: (() -> Void)? = nil
    @ViewBuilder let content: Content
    @ViewBuilder let buttons: Buttons
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        // At accessibility sizes the buttons would take up to half the screen, so they follow the words instead.
        let pinned = !typeSize.isAccessibilitySize
        GeometryReader { page in
            ScrollView {
                VStack(alignment: .leading, spacing: Space.xxl) {
                    content
                    if !pinned { stack.padding(.top, Space.s) }
                }
                .padding(.horizontal, Space.xxl)
                .padding(.top, isFirst ? Space.xxl : Space.s)
                .padding(.bottom, Space.xxl)
                .frame(maxWidth: .infinity, minHeight: page.size.height, alignment: isFirst ? .leading : .topLeading)
            }
        }
        .background(Surface.page)
        .safeAreaInset(edge: .top, spacing: 0) {
            if !isFirst {
                HStack {
                    if let back {
                        Button(action: back) {
                            Label(FirstSetup.back, systemImage: "chevron.left").frame(minHeight: 44)
                        }
                    }
                }
                .padding(.horizontal, Space.xxl)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .background(Surface.page)
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if pinned {
                stack
                    .padding(.horizontal, Space.xxl)
                    .padding(.top, Space.m)
                    .padding(.bottom, Space.s)
                    .background(Surface.page)
            }
        }
    }

    /// As wide as the screen also with one narrow button, so that no text shows beside it.
    private var stack: some View {
        VStack(spacing: Space.m) { buttons }.frame(maxWidth: .infinity)
    }
}

private struct SetupQuestion: View {
    @EnvironmentObject var ring: RingSyncModel

    var body: some View {
        SetupPage(isFirst: true) {
            SetupMark()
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

/// Raavu's three rings, made by a flock of starlings. As tall as the words and buttons leave room for, so that the question
/// is on the screen from the start. At accessibility sizes they leave none, and the drawn mark is there.
private struct SetupMark: View {
    /// About what the title, the words and the question take in height.
    @ScaledMetric(relativeTo: .body) private var words: CGFloat = 330
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        if typeSize.isAccessibilitySize {
            BrandMark(size: 96)
        } else {
            FlockView(shape: .mark, colors: [Metric.readiness, Metric.sleep, Metric.activity], gathers: true, fliesFirst: 2)
                .frame(maxWidth: .infinity)
                .containerRelativeFrame(.vertical) { height, _ in min(max(height - words, 96), 260) }
        }
    }
}

/// The flock under the title of the ring's screen (`FirstSetup.birds`). The same birds go on from connecting to the ring to the
/// end of its first sync.
private struct SetupBirds: View {
    let birds: FirstSetup.Birds
    let colors: [Color]
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        if !typeSize.isAccessibilitySize {
            FlockView(shape: .ring, colors: colors, gathers: birds == .ring, wide: 1.7, fliesInLowPower: true)
                .frame(maxWidth: .infinity)
                .containerRelativeFrame(.vertical) { height, _ in min(max(height * 0.34, 110), 220) }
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
        // Without Bluetooth no search can work, so the way to allow it is there (after a sync: `SetupFirstSync`).
        let settings = ring.choiceMessage == RingWording.bluetoothNotAllowed ? URL(string: UIApplication.openSettingsURLString) : nil
        let refused = phase == .ready && settings != nil
        // From connecting to the ring to the end of its first sync the page is deep green, also on a phone in light mode.
        let dark = phase == .connecting || phase == .saved
        SetupPage(back: saved || ring.isFinding ? nil : { ring.backToQuestion() }) {
            VStack(alignment: .leading, spacing: Space.s) {
                SetupNote(phase.position)
                SetupTitle(phase == .saved ? FirstSetup.savedTitle(ring.firstSync) : refused ? FirstSetup.allowBluetooth : phase.title)
            }
            if let problem = ring.choiceMessage { SetupProblem(refused ? FirstSetup.allowBluetoothHow : problem) }
            if phase == .saved, let settings { Button(FirstSetup.openSettings) { UIApplication.shared.open(settings) } }
            if let birds = FirstSetup.birds(phase, sync: ring.firstSync) {
                SetupBirds(birds: birds, colors: dark ? [Ink.primary, Metric.readiness] : [Ink.primary])
            }
            switch phase {
            case .ready where refused: EmptyView()   // the line above says it all
            case .ready:
                VStack(alignment: .leading, spacing: Space.l) {
                    ForEach(Array(FirstSetup.steps.enumerated()), id: \.offset) { SetupStepRow(number: $0.offset + 1, text: $0.element) }
                }
                .dashCard()
                SetupNote(FirstSetup.beforeTheSearch)
            case .looking:
                SetupWaiting(text: "Looking for rings…")
                SetupText(FirstSetup.keepClose)
            case .nothingFound: SetupText(RingWording.nothingFound)
            case .found: found
            case .connecting:
                SetupPairing()
                SetupWaiting(text: ring.stopsConnecting ? FirstSetup.stopping : RingWording.connecting(to: ring.connectingTo?.name))
            case .saved: SetupSaved()
            }
        } buttons: {
            if phase == .saved, ring.firstSync.offersSync {
                // The one thing to do. Going on is still possible: the sync can be finished later.
                SetupMainButton(FirstSetup.syncAgain) { ring.syncNow() }
                    .disabled(ring.isSyncing)   // a steps-only read has the ring
                SetupSecondButton(FirstSetup.goOn(tourSeen: ring.tourSeen)) { ring.leaveSetup() }
            } else if phase == .saved {
                SetupMainButton(FirstSetup.goOn(tourSeen: ring.tourSeen)) { ring.leaveSetup() }
            } else if let search = phase.search {
                if let settings { SetupMainButton(FirstSetup.openSettings) { UIApplication.shared.open(settings) } }
                if phase == .found || settings != nil {
                    // Beside the rings, which are what to tap, it is only for a ring that isn't among them.
                    SetupSecondButton(search) { ring.findRing() }
                } else {
                    SetupMainButton(search) { ring.findRing() }
                }
            } else if phase == .connecting {
                SetupSecondButton(FirstSetup.cancel) { ring.stopConnecting() }
                    .disabled(ring.stopsConnecting)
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
            } else if phase != .connecting {
                if saved {
                    Button(FirstSetup.keepSaved) { ring.keepSavedRing() }
                        .disabled(ring.isFinding)
                } else {
                    Button(FirstSetup.later) { ring.leaveSetup() }
                }
            }
        }
        .preferredColorScheme(dark ? .dark : nil)
    }

    /// The rings in reach. What a tap on one does stands in one line above the first, so it is read before one can be tapped,
    /// by eye and with VoiceOver; the details come under them, so a ring isn't far down at the largest text size.
    @ViewBuilder private var found: some View {
        SetupText(FirstSetup.onlyYours)
        VStack(alignment: .leading, spacing: Space.l) {
            if ring.candidates.contains(where: { ring.mustBeAlone($0) }) { SetupText(FirstSetup.sameNamesNote) }
            if ring.candidates.count > 1, ring.candidates[0].pairedToThisPhone { SetupText(FirstSetup.pairedFirst) }
            ForEach(ring.candidates) { candidate in
                Button {
                    ring.choose(candidate)
                } label: {
                    HStack(spacing: Space.m) {
                        RingCandidateLabel(candidate: candidate)
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        if !ring.mustBeAlone(candidate) {
                            Image(systemName: "chevron.right")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(Ink.secondary)
                                .accessibilityHidden(true)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(ring.isFinding || ring.mustBeAlone(candidate))
                if candidate.id != ring.candidates.last?.id { Divider() }
            }
        }
        .dashCard()
        .asksBeforeAnotherRing()
        SetupChanges()
    }
}

/// What a tap on the ring changes on it, with the exact values one tap away.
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

/// The saved ring: how far its first sync got and, once it has ended, what comes next.
private struct SetupSaved: View {
    @EnvironmentObject var ring: RingSyncModel

    var body: some View {
        if ring.firstSync.isRunning, !ring.pairedToThisPhone { SetupPairing() }
        SetupFirstSync()
        // Something to read while the first sync runs. Not while one is missing: that sync is the thing to do (`nextLines`).
        if !ring.firstSync.offersSync { SetupWearing() }
        if !ring.firstSync.isRunning {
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
}

/// How to wear the ring, which stays on the Ring tab (`WearingPage`).
private struct SetupWearing: View {
    var body: some View {
        VStack(alignment: .leading, spacing: Space.l) {
            Text(FirstSetup.wearTitle)
                .font(DashFont.cardTitle)
                .foregroundStyle(Ink.primary)
                .accessibilityAddTraits(.isHeader)
            ForEach(Array(FirstSetup.wearing.enumerated()), id: \.offset) { SetupStepRow(number: $0.offset + 1, text: $0.element) }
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
            if sync.offersSync { SetupText(FirstSetup.FirstSync.unfinished) }
            if !sync.isRunning {
                let problem = ring.message ?? FirstSetup.problemText(ring.syncProblem)
                if let problem { SetupProblem(problem) }
                if ring.syncProblem == .bluetoothNotAllowed, ring.choiceMessage != RingWording.bluetoothNotAllowed,
                   let settings = URL(string: UIApplication.openSettingsURLString) {
                    Button(FirstSetup.openSettings) { UIApplication.shared.open(settings) }
                }
                if problem != nil, !sync.offersSync {   // a later sync's; a missing first one has the main button
                    SetupSecondButton(FirstSetup.syncAgain) { ring.syncNow() }
                        .disabled(ring.isSyncing)
                }
            }
            if sync.offersSync {
                DisclosureGroup(FirstSetup.FirstSync.details, isExpanded: $showsDetails) { results(sync) }
                    .font(DashFont.body)
            } else {
                results(sync)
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
    @AccessibilityFocusState private var titleIsRead: Bool

    var body: some View {
        let page = ring.tourPage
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
            if last { SetupNote(FeatureTour.staysIn) }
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
    }

    private func turn(to next: Int) {
        ring.turnTour(to: next)
        titleIsRead = true
    }
}

// MARK: pieces

/// White on deep green; near-white on a raised green in dark mode (Surface.prominent). Also on Today while no ring is set up.
struct SetupMainButton: View {
    /// Half of a one-line button's height: round ends then, and round corners when the words need more lines.
    static let radius: CGFloat = 25
    let title: String
    let action: () -> Void
    @Environment(\.isEnabled) private var isEnabled
    init(_ title: String, action: @escaping () -> Void) {
        self.title = title
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Text(title)
                .fontWeight(.semibold)
                .foregroundStyle(isEnabled ? Ink.onProminent : Ink.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .buttonBorderShape(.roundedRectangle(radius: Self.radius))
        .tint(Surface.prominent)
        .controlSize(.large)
    }
}

/// The other answer to a question, as wide as the main one. An outline: the system's grey fill would stand out more than the
/// main button in dark mode.
struct SetupSecondButton: View {
    let title: String
    let action: () -> Void
    init(_ title: String, action: @escaping () -> Void) {
        self.title = title
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Text(title).multilineTextAlignment(.center).frame(maxWidth: .infinity)
        }
        .buttonStyle(Outline())
    }

    private struct Outline: ButtonStyle {
        @Environment(\.isEnabled) private var isEnabled

        func makeBody(configuration: Configuration) -> some View {
            configuration.label
                .foregroundStyle(isEnabled ? Ink.primary : Ink.secondary)
                .padding(.horizontal, Space.l)
                .padding(.vertical, Space.m)
                .frame(minHeight: SetupMainButton.radius * 2)
                .overlay(RoundedRectangle(cornerRadius: SetupMainButton.radius, style: .continuous).strokeBorder(Ink.secondary.opacity(0.4)))
                .contentShape(Rectangle())
                .opacity(configuration.isPressed ? 0.6 : 1)
        }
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
/// marker, and every line's words start at the same place. Also on How to wear your ring.
struct SetupStepRow: View {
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
