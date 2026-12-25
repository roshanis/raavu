import RingDiaryCore
import RingSync
import SwiftUI

/// First start, three screens (`FirstSetup`): Welcome, Choose your ring (with its first sync), What happens
/// next. The phone finds and reads its own ring, with no computer at all; a phone that chose a Mac folder
/// before 0.6.0 never comes here.
struct SetupView: View {
    @EnvironmentObject var ring: RingSyncModel

    var body: some View {
        switch ring.setupStep {
        case nil: SetupWelcome()
        case .ring?: SetupRing()
        case .next?: SetupNext()
        }
    }
}

/// A setup screen: words that scroll when they are too tall, over one main button.
private struct SetupPage<Content: View, Buttons: View>: View {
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
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: Space.m) { buttons }
                .padding(.horizontal, Space.xxl)
                .padding(.top, Space.m)
                .padding(.bottom, Space.s)
                .background(Surface.page)
        }
    }
}

private struct SetupWelcome: View {
    @EnvironmentObject var ring: RingSyncModel

    var body: some View {
        SetupPage {
            BrandMark(size: 96)
            VStack(alignment: .leading, spacing: Space.s) {
                SetupTitle("Raavu")
                SetupText(FirstSetup.promise)
            }
            VStack(alignment: .leading, spacing: Space.l) {
                ForEach(Array(FirstSetup.steps.enumerated()), id: \.offset) { SetupStepRow(number: $0.offset + 1, text: $0.element) }
            }
            .dashCard()
            VStack(alignment: .leading, spacing: Space.s) {
                SetupNote(FirstSetup.supported)
                SetupNote(Wording.notMedical)
            }
        } buttons: {
            Button {
                ring.startWithRing()
            } label: {
                SetupButtonLabel(text: Text("Set up with my ring"))
            }
            .buttonStyle(.borderedProminent)
            .tint(Surface.prominent)
            .controlSize(.large)
            // Before the Bluetooth question: someone who restores a backup first needs no ring yet.
            Button(FirstSetup.later) { ring.finishSetup() }
        }
    }
}

private struct SetupRing: View {
    @EnvironmentObject var ring: RingSyncModel
    @State private var askingAnother = false

    var body: some View {
        let saved = ring.hasRing
        let choosing = FirstSetup.isChoosing(ringSaved: saved, finding: ring.isFinding, searched: ring.searched)
        let action = FirstSetup.action(ringSaved: saved, searched: ring.searched)
        SetupPage {
            SetupTitle(FirstSetup.ringTitle)
            if choosing { chooser } else { SetupFirstSync(whileRunning: FirstSetup.canContinue) }
            if let problem = ring.choiceMessage { SetupProblem(problem) }
        } buttons: {
            Button {
                if action == .goOn { ring.finishRingStep() } else { ring.findRing() }
            } label: {
                SetupButtonLabel(text: Text(action.title), enabled: !ring.isFinding)
            }
            .buttonStyle(.borderedProminent)
            .tint(Surface.prominent)
            .controlSize(.large)
            .disabled(ring.isFinding)
            if saved {
                // A sync has the ring until it ends; the search would not start before that.
                Button(FirstSetup.chooseAnother) { askingAnother = true }
                    .disabled(ring.isFinding || ring.isSyncing)
                    .alert(FirstSetup.chooseAnotherTitle, isPresented: $askingAnother) {
                        Button(FirstSetup.chooseAnother) { ring.findRing() }
                        Button("Cancel", role: .cancel) {}
                    } message: {
                        Text(FirstSetup.chooseAnotherNote)
                    }
            }
            if !saved {
                Button(FirstSetup.later) { ring.finishSetup() }
                    .disabled(ring.connectingTo != nil)
            }
        }
    }

    /// Before the ring is saved: what the tap changes on the ring, then the rings in reach.
    @ViewBuilder private var chooser: some View {
        VStack(alignment: .leading, spacing: Space.l) {
            SetupText(FirstSetup.changesTitle)
            ForEach(Array(RingWording.firstSyncChanges(ring.loggingPrefs).enumerated()), id: \.offset) { SetupStepRow(number: $0.offset + 1, text: $0.element) }
            SetupNote(FirstSetup.pairing)
        }
        .dashCard()
        if ring.isFinding {
            HStack(spacing: Space.s) {
                ProgressView()
                if let tapped = ring.connectingTo {
                    SetupText(RingWording.connecting(to: tapped.name))
                } else {
                    SetupText("Looking for rings…")
                }
            }
            .accessibilityElement(children: .combine)
        } else if ring.searched && ring.candidates.isEmpty {
            SetupText(RingWording.nothingFound)
        }
        if ring.connectingTo == nil, !ring.candidates.isEmpty {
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
}

/// The saved ring and how far its first sync got, on both screens that follow the tap: leaving the first one, or
/// opening the app again, hides nothing that is still to be done.
private struct SetupFirstSync: View {
    @EnvironmentObject var ring: RingSyncModel
    let whileRunning: String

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
                SetupNote(sync.readInWhole ? FirstSetup.laterSyncRunning : whileRunning)
            }
            ForEach(sync.result, id: \.self) { SetupText($0) }
            if !sync.isRunning {
                let problem = ring.message ?? FirstSetup.problemText(ring.syncProblem, step: ring.setupStep ?? .ring)
                if let problem { SetupProblem(problem) }
                if sync.offersSync || problem != nil {
                    Button(FirstSetup.syncAgain) { ring.syncNow() }
                        .disabled(ring.isSyncing)   // a steps-only read has the ring
                }
            }
        }
        .dashCard()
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

private struct SetupNext: View {
    @EnvironmentObject var ring: RingSyncModel

    var body: some View {
        SetupPage {
            SetupTitle(FirstSetup.nextTitle)
            SetupFirstSync(whileRunning: FirstSetup.syncRunning)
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
        } buttons: {
            Button {
                ring.finishSetup()
            } label: {
                SetupButtonLabel(text: Text(FirstSetup.done))
            }
            .buttonStyle(.borderedProminent)
            .tint(Surface.prominent)
            .controlSize(.large)
        }
    }
}

// MARK: pieces

/// White on deep green; near-white on a raised green in dark mode (Surface.prominent). Grey while disabled,
/// when the system draws a grey fill.
private struct SetupButtonLabel: View {
    let text: Text
    var enabled = true

    var body: some View {
        text.foregroundStyle(enabled ? Ink.onProminent : Ink.secondary).frame(maxWidth: .infinity)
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
