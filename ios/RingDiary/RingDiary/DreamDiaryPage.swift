import AVFoundation
import RingDiaryCore
import SwiftUI
import UIKit
import UserNotifications

/// The dream diary on this iPhone: dreams.json and the recordings in `RingFolder`, the one recording that may run and
/// the one that may play. Only `RingDiaryCore`'s `DreamLog` decides what is kept. In sample mode nothing is read,
/// saved or recorded.
@MainActor
final class DreamDiaryModel: NSObject, ObservableObject {
    static let shared = DreamDiaryModel()

    /// Nil until read, or when the file can't be read just now (`unreadable`).
    @Published private(set) var log: DreamLog?
    @Published private(set) var unreadable = false
    /// The taps on the question's buttons, counted at once: what a tap starts may show a moment later (`DreamQuestionStay`).
    @Published private(set) var taps = 0
    @Published private(set) var damaged = false
    @Published var problem: String?
    @Published private(set) var notice = RecordingNotice()
    @Published private(set) var recordingSince: Date?
    /// The dream whose recording plays.
    @Published private(set) var playing: String?

    private var stored: DreamFile.Contents?
    private var sample = false
    private var recorder: AVAudioRecorder?
    private var player: AVAudioPlayer?
    /// The dream the running recording becomes.
    private var pending: Dream?
    /// Between the tap on Record and the start, while iOS may ask about the microphone.
    @Published private(set) var starting = false
    /// When the recording started, by a clock that no time change moves.
    private var began = ContinuousClock.now
    /// How many `DreamInput`s are on the screen: only they show that the microphone runs, and stop it.
    private var inputs = 0
    /// The wait after the last one went.
    private var ending: Task<Void, Never>?

    private override init() {
        super.init()
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(leftTheApp), name: UIApplication.didEnterBackgroundNotification, object: nil)
        // Swiped away in the app switcher: without a stop here the file can't be played.
        center.addObserver(self, selector: #selector(leftTheApp), name: UIApplication.willTerminateNotification, object: nil)
        center.addObserver(self, selector: #selector(interrupted), name: AVAudioSession.interruptionNotification, object: nil)
    }

    // MARK: reading and saving

    func tapped() { taps += 1 }

    func load(sample: Bool) {
        self.sample = sample
        guard recordingSince == nil else { return }
        problem = nil
        if sample {
            stored = DreamFile.Contents.none
            log = log ?? DreamLog()
            return
        }
        do {
            let contents = DreamFile.read(try RingFolder.file(DreamFile.name))
            let files = try FileManager.default.contentsOfDirectory(atPath: RingFolder.url().path)
            stored = contents
            damaged = contents.isDamaged
            let found = contents.shownLog?.withLostRecordings(files: files, day: { Self.day($0) }, finished: { Self.isFinished($0) })
            log = found?.log
            // Nothing can play these, and no page would show them: removed once a page is there to say so.
            for file in found?.broken ?? [] where notice.isOnScreen {
                if (try? FileManager.default.removeItem(at: RingFolder.file(file))) != nil { notice.raise(DreamWording.recordingBroken) }
            }
        } catch {
            stored = .unreadable
            log = nil
        }
        unreadable = log == nil
    }

    /// Made-up dreams for a sample screen.
    func showSample(_ dreams: [Dream]) {
        sample = true
        stored = DreamFile.Contents.none
        log = DreamLog(dreams: dreams)
    }

    /// Whether the change is saved; `problem` says so when it isn't.
    @discardableResult private func change(_ edit: (inout DreamLog) -> Void) -> Bool {
        guard var new = log, let was = stored else { return false }
        edit(&new)
        if !sample {
            do {
                try DreamFile.save(new, to: RingFolder.file(DreamFile.name), was: was)
            } catch {
                problem = DreamWording.saveFailed
                return false
            }
            stored = .log(new)
            RingSyncModel.shared.planDreamNotices()
        }
        damaged = false
        log = new
        problem = nil
        return true
    }

    /// The one rule for a dream's day, for Today, the diary and a recording that was found again.
    static func day(_ told: DreamDiary.Told) -> String {
        DreamDiary.day(told, wakeMinute: RingSyncModel.shared.wakeMinute,
                       atNight: UserDefaults.standard.bool(forKey: DreamDiary.nightKey))
    }

    private func newDream(text: String, recorded: Bool, told: DreamDiary.Told = .init(Date(), calendar: .current)) -> Dream? {
        guard let log else { return nil }
        return Dream(id: log.freeID(told), day: Self.day(told), minute: told.minute, text: text, recorded: recorded)
    }

    /// `told`: when the editor was opened. One left open until the next day still belongs to its own morning.
    func write(_ text: String, told: DreamDiary.Told) -> Bool {
        guard DreamDiary.fits(text), let dream = newDream(text: text, recorded: false, told: told) else { return false }
        return change { $0.add(dream) }
    }

    func setText(_ text: String, id: String) -> Bool {
        DreamDiary.fits(text) && change { $0.setText(text, id: id) }
    }

    /// The recording goes first: a dream whose recording can't be deleted stays in the diary, so it can be tried again.
    func delete(_ dream: Dream) {
        if playing == dream.id { stopPlaying() }
        if dream.recorded, !sample {
            do {
                let file = try RingFolder.file(DreamRecording.file(id: dream.id))
                if FilePresence.of(file.path) != .absent { try FileManager.default.removeItem(at: file) }
            } catch {
                problem = DreamWording.deleteFailed
                return
            }
        }
        if !change({ $0.remove(id: dream.id) }) { problem = DreamWording.deleteFailed }
    }

    /// The mornings that need no notification: one with a dream, and the one "I don't remember" was tapped for.
    static func answeredDays() -> Set<String> {
        var days: Set<String> = []
        if let file = try? RingFolder.file(DreamFile.name) { days = Set(DreamFile.read(file).shownLog?.days ?? []) }
        if let skipped = UserDefaults.standard.string(forKey: DreamDiary.skippedDayKey) { days.insert(skipped) }
        return days
    }

    // MARK: recording

    /// True also for a file that can't be read now: only one that is known to be broken may be removed.
    private static func isFinished(_ file: String) -> Bool {
        guard let url = try? RingFolder.file(file), let bytes = try? Data(contentsOf: url) else { return true }
        return DreamRecording.isFinished(bytes)
    }

    func inputAppeared() {
        inputs += 1
        ending?.cancel()
    }

    /// Another day, tab or page: the recording is saved. Not when Today only moves the question to another place, for
    /// example when a sync brings the day's cards.
    func inputGone() {
        inputs -= 1
        ending?.cancel()
        ending = Task {
            try? await Task.sleep(for: .milliseconds(500))
            if !Task.isCancelled, inputs == 0 { stopRecording() }
        }
    }

    func pageAppeared() { notice.pageAppeared() }

    func pageGone() {
        notice.pageGone()
        Task {
            try? await Task.sleep(for: .milliseconds(500))
            notice.settle()
        }
    }

    func record() async {
        guard recordingSince == nil, !starting else { return }
        guard !sample else {
            problem = DreamWording.sampleRecording
            return
        }
        starting = true
        defer { starting = false }
        stopPlaying()
        problem = nil
        notice.clear()
        guard await AVAudioApplication.requestRecordPermission() else {
            problem = DreamWording.noMicrophone
            return
        }
        // iOS may have asked in the meantime, and the person may have left or be deleting everything.
        guard UIApplication.shared.applicationState != .background, inputs > 0, !DeleteAllRun.shared.blocksWork,
              let dream = newDream(text: "", recorded: true) else { return }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.record)
            try session.setActive(true)
            let recorder = try AVAudioRecorder(url: RingFolder.file(DreamRecording.file(id: dream.id)), settings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 24_000, AVNumberOfChannelsKey: 1,
                AVEncoderAudioQualityKey: AVAudioQuality.medium.rawValue,
            ])
            recorder.delegate = self
            guard recorder.record(forDuration: DreamRecording.longest) else {
                recorder.deleteRecording()
                throw CocoaError(.fileWriteUnknown)
            }
            self.recorder = recorder
            pending = dream
            began = .now
            recordingSince = Date()
        } catch {
            endSession()
            problem = DreamWording.recordFailed
        }
    }

    /// Stops the recording and puts it in the diary, unless its file holds nothing to play (`DreamRecording.outcome`).
    /// `complete`: false when iOS says that it failed on the way.
    func stopRecording(complete: Bool = true) {
        guard let recorder, let dream = pending else { return }
        self.recorder = nil
        pending = nil
        recordingSince = nil
        recorder.delegate = nil
        recorder.stop()
        endSession()
        let outcome = DreamRecording.outcome(ran: began.duration(to: .now) / .seconds(1),
                                             finished: FilePresence.of(recorder.url.path) != .absent
                                                 && Self.isFinished(DreamRecording.file(id: dream.id)),
                                             length: (try? AVAudioPlayer(contentsOf: recorder.url))?.duration, complete: complete)
        switch outcome {
        case .tap: recorder.deleteRecording()
        case .lost:
            recorder.deleteRecording()
            notice.raise(DreamWording.recordingLost)
        case .keep, .cutShort:
            // Not saved: the recording's own file stays, and the diary shows it again the next time it is read.
            if change({ $0.add(dream) }), outcome == .cutShort { notice.raise(DreamWording.recordingCutShort) }
        }
    }

    /// iOS says that a recorder ended. Too late for one that is no longer in use.
    private func recorderEnded(_ ended: ObjectIdentifier, complete: Bool) {
        guard let recorder, ObjectIdentifier(recorder) == ended else { return }
        stopRecording(complete: complete)
    }

    // MARK: playing

    func play(_ dream: Dream) {
        guard recordingSince == nil, !starting else { return }
        stopPlaying()
        problem = nil
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback)
            try session.setActive(true)
            let player = try AVAudioPlayer(contentsOf: RingFolder.file(DreamRecording.file(id: dream.id)))
            player.delegate = self
            guard player.play() else { throw CocoaError(.fileReadCorruptFile) }
            self.player = player
            playing = dream.id
        } catch {
            endSession()
            problem = DreamWording.playFailed
        }
    }

    func stopPlaying() {
        guard let player else { return }
        self.player = nil
        playing = nil
        player.delegate = nil
        player.stop()
        endSession()
    }

    /// Music that was playing before may go on.
    private func endSession() {
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    // MARK: ending early

    @objc private func leftTheApp() {
        stopRecording()
        stopPlaying()
    }

    /// A phone call or Siri: what was said so far is kept. iOS may post this from any thread.
    @objc nonisolated private func interrupted(_ note: Notification) {
        guard let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
              raw == AVAudioSession.InterruptionType.began.rawValue else { return }
        Task { @MainActor in self.leftTheApp() }
    }

    /// "Delete all my data" is about to remove the folder: nothing is saved any more, and nothing stays in memory.
    func closeForDeletion() {
        if let recorder {
            self.recorder = nil
            recorder.delegate = nil
            recorder.stop()
            endSession()
        }
        pending = nil
        recordingSince = nil
        stopPlaying()
        stored = nil
        log = nil
        problem = nil
        notice.clear()
    }
}

extension DreamDiaryModel: AVAudioRecorderDelegate, AVAudioPlayerDelegate {
    /// The longest recording is reached, or it failed (`stopRecording` takes the delegate away first).
    nonisolated func audioRecorderDidFinishRecording(_ recorder: AVAudioRecorder, successfully flag: Bool) {
        let ended = ObjectIdentifier(recorder)
        Task { @MainActor in self.recorderEnded(ended, complete: flag) }
    }

    nonisolated func audioRecorderEncodeErrorDidOccur(_ recorder: AVAudioRecorder, error: Error?) {
        let ended = ObjectIdentifier(recorder)
        Task { @MainActor in self.recorderEnded(ended, complete: false) }
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in self.stopPlaying() }
    }
}

// MARK: - Today's question

/// "What were you dreaming?" on Today, around the wake-up time (`DreamDiary.asks`).
struct DreamQuestionCard: View {
    let day: String
    let sample: Bool
    let onWrite: () -> Void
    let onSkip: () -> Void
    @ObservedObject private var diary = DreamDiaryModel.shared
    @State private var adding = false
    @State private var inSight = false

    var body: some View {
        DashCard(title: DreamWording.question) {
            VStack(alignment: .leading, spacing: Space.m) {
                let saved = diary.log?.dreams(on: day).count ?? 0
                if saved > 0, !adding, diary.recordingSince == nil {
                    EndsRow {
                        Label(DreamWording.saved(saved), systemImage: "checkmark")
                            .font(DashFont.body)
                            .foregroundStyle(Ink.primary)
                    } trailing: {
                        Button(DreamWording.another) {
                            diary.tapped()
                            adding = true
                        }
                        .font(DashFont.caption.weight(.semibold))
                    }
                    DreamProblem()
                } else {
                    DreamInput(sample: sample, onWrite: onWrite)
                    if saved == 0, diary.recordingSince == nil {
                        Button(DreamWording.forgot, action: onSkip)
                            .font(DashFont.body)
                            .frame(minHeight: 44)
                    }
                }
            }
        }
        .onAppear {
            diary.pageAppeared()
            diary.load(sample: sample)
        }
        .onDisappear { diary.pageGone() }
        .onChange(of: diary.log?.dreams(on: day).count) { _, _ in adding = false }
        .onChange(of: day) { _, _ in
            adding = false
            diary.load(sample: sample)
        }
        .onSight(ofShare: 0.5) { inSight = $0 }
        .preference(key: DreamInSightKey.self, value: inSight)
    }
}

/// Whether the question's card is seen. A card that goes takes it along, and one that only moves to another place on Today
/// doesn't start its 30 seconds again.
struct DreamInSightKey: PreferenceKey {
    static let defaultValue = false
    static func reduce(value: inout Bool, nextValue: () -> Bool) { value = nextValue() || value }
}

/// Lets the question leave Today after 30 seconds without a tap (`DreamStay`). It stands on the page, not on the card, which
/// a sync can move. The time stops while a dream is written or recorded. It never starts with VoiceOver or Switch Control,
/// where 30 seconds may be too short to get to the card.
struct DreamQuestionStay: ViewModifier {
    let day: String
    /// Around the wake-up time, no longer the night (`DreamDiary.staysAway`): the morning's question has its own 30 seconds.
    let morning: Bool
    /// Today is the page that is seen.
    let pageSeen: Bool
    /// The editor is open.
    let writing: Bool
    /// Takes the question of that day and part of the day away. False when it's another one by now.
    let leave: (_ day: String, _ morning: Bool) -> Bool
    @ObservedObject private var diary = DreamDiaryModel.shared
    @State private var inSight = false
    @State private var stay = DreamStay()
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.accessibilitySwitchControlEnabled) private var switchControl

    /// What a tap on the card changes, and what the card says: with any of it the time starts again.
    private struct Use: Equatable {
        let day: String
        let morning: Bool
        let saved: Int?
        let taps: Int
        let writing, recording: Bool
        let notice, problem: String?
    }

    private var recording: Bool { diary.recordingSince != nil || diary.starting }

    private var use: Use {
        Use(day: day, morning: morning, saved: diary.log?.dreams(on: day).count, taps: diary.taps, writing: writing,
            recording: recording, notice: diary.notice.text, problem: diary.problem)
    }

    private var counts: Bool { pageSeen && inSight && !writing && !recording && !voiceOver && !switchControl }

    /// Seconds by a clock that no time change moves. Not `systemUptime`: Apple wants a reason for it in `PrivacyInfo.xcprivacy`.
    private var clock: TimeInterval { (ContinuousClock.now - Self.start) / .seconds(1) }
    private static let start = ContinuousClock.now

    func body(content: Content) -> some View {
        content
            .onPreferenceChange(DreamInSightKey.self) { inSight = $0 }
            .onChange(of: use) { _, _ in stay.startAfresh(at: clock) }
            .onChange(of: counts, initial: true) { _, on in stay.count(on, at: clock) }
            .onChange(of: scenePhase) { _, phase in
                // In the night every look at Raavu is a question of its own.
                if phase == .background, !morning { stay.startAfresh(at: clock) }
            }
            .task(id: stay) {
                let taps = diary.taps
                guard let left = stay.left(at: clock) else { return }
                do { try await Task.sleep(for: .seconds(left)) } catch { return }
                // After a tap, or the change from night to morning, in the last moment this page may not have been drawn
                // again yet. When it is, the time starts afresh.
                guard diary.taps == taps, leave(day, morning) else { return }
                stay = DreamStay()
            }
    }
}

/// A dream that is about to be written, from the tap on Write it down.
struct NewDream: Identifiable {
    let id = UUID()
    let told = DreamDiary.Told(Date(), calendar: .current)
    /// From the night page: the editor is dark like it, whatever the iPhone's own look is.
    var dark = false
}

/// Write it down, Record it, and the running recording. The same on Today and in the diary. The editor belongs to the page
/// (`dreamEditor`), not to this: Today moves the question when a sync ends, and takes it away when its time is over, and an
/// editor that hangs on it would go too, with every word in it.
struct DreamInput: View {
    let sample: Bool
    let onWrite: () -> Void
    @ObservedObject private var diary = DreamDiaryModel.shared
    @Environment(\.dynamicTypeSize) private var typeSize

    private var row: AnyLayout {
        typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: Space.s)) : AnyLayout(HStackLayout(spacing: Space.s))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            if diary.damaged { ChartCaption(DreamWording.damaged) }
            if let since = diary.recordingSince {
                HStack(spacing: Space.s) {
                    Image(systemName: "waveform").foregroundStyle(Status.fair)
                    Text(DreamWording.recording).foregroundStyle(Ink.primary)
                    Spacer(minLength: Space.s)
                    TimelineView(.periodic(from: since, by: 1)) { context in
                        Text(DreamWording.length(context.date.timeIntervalSince(since)))
                            .monospacedDigit()
                            .foregroundStyle(Ink.secondary)
                    }
                }
                .font(DashFont.body)
                .accessibilityElement(children: .combine)
                DreamButton(title: DreamWording.stop, symbol: "stop.fill", prominent: true) {
                    diary.stopRecording()
                }
            } else if diary.unreadable {
                ChartCaption(DreamWording.unreadable)
                Button("Try again") {
                    diary.tapped()
                    diary.load(sample: sample)
                }
                .font(DashFont.body)
            } else {
                row {
                    DreamButton(title: DreamWording.write, symbol: "square.and.pencil") {
                        diary.tapped()
                        onWrite()
                    }
                    DreamButton(title: DreamWording.record, symbol: "mic") {
                        diary.tapped()
                        Task { await diary.record() }
                    }
                }
            }
            DreamProblem()
        }
        .onAppear { diary.inputAppeared() }
        .onDisappear { diary.inputGone() }
    }
}

extension View {
    /// The editor for `NewDream`, on a part of the page that stays for as long as the page does.
    @MainActor func dreamEditor(_ new: Binding<NewDream?>) -> some View {
        sheet(item: new) { dream in
            DreamEditor(title: DreamWording.title, text: "", mayBeEmpty: false) {
                DreamDiaryModel.shared.write($0, told: dream.told)
            }
            .preferredColorScheme(dream.dark ? .dark : nil)
        }
    }
}

private struct DreamProblem: View {
    @ObservedObject private var diary = DreamDiaryModel.shared

    var body: some View {
        ForEach([diary.notice.text, diary.problem].compactMap(\.self), id: \.self) { line in
            Text(line)
                .font(DashFont.caption)
                .foregroundStyle(Status.fairInk)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct DreamButton: View {
    let title: String
    let symbol: String
    var prominent = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .labelStyle(.titleAndIcon)
                .font(DashFont.body)
                .frame(maxWidth: .infinity, minHeight: 44)
                .foregroundStyle(prominent ? Ink.onProminent : Ink.primary)
                .background(prominent ? Surface.prominent : Surface.track,
                            in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}

/// A sheet with the dream's words. It stays open when they can't be saved, so nothing typed is lost.
struct DreamEditor: View {
    let title: String
    @State var text: String
    let mayBeEmpty: Bool
    let onSave: (String) -> Bool
    @State private var failed = false
    @State private var changed = false
    @FocusState private var focused: Bool
    @Environment(\.dismiss) private var dismiss

    private var isEmpty: Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.m) {
                    TextField(DreamWording.placeholder, text: $text, axis: .vertical)
                        .lineLimit(6...)
                        .font(DashFont.body)
                        .foregroundStyle(Ink.primary)
                        .focused($focused)
                        .dashCard()
                    if !DreamDiary.fits(text) {
                        ChartCaption(DreamWording.tooLong)
                    } else if failed {
                        ChartCaption(DreamWording.saveFailed)
                    }
                }
                .padding(.top, Space.l)
            }
            .dashPage()
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        if onSave(text) { dismiss() } else { failed = true }
                    }
                    .disabled(isEmpty && !mayBeEmpty || !DreamDiary.fits(text))
                }
            }
        }
        .interactiveDismissDisabled(changed)
        .onChange(of: text) { _, _ in changed = true }
        .onAppear { focused = true }
    }
}

// MARK: - The diary

/// On Trends, while the diary is on or holds a dream.
struct DreamDiaryCard: View {
    let forced: Bool
    let onOpen: () -> Void
    @AppStorage(DreamDiary.enabledKey) private var enabled = false
    @ObservedObject private var diary = DreamDiaryModel.shared

    var body: some View {
        // Nothing at all while there is no card, or the page would keep a gap for it. So Trends reads the diary.
        if enabled || forced || !(diary.log?.dreams.isEmpty ?? true) {
            Button(action: onOpen) {
                HStack {
                    Label(DreamWording.title, systemImage: "moon.stars")
                        .foregroundStyle(Ink.primary)
                    Spacer(minLength: Space.s)
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Ink.secondary)
                        .accessibilityHidden(true)
                }
                .font(DashFont.cardTitle)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .dashCard()
        }
    }
}

/// Every dream beside its night, newest first.
struct DreamDiaryPage: View {
    /// The nights Trends holds, for the time asleep; an older dream has none.
    let trends: [TrendDay]
    let sample: Bool
    @ObservedObject private var diary = DreamDiaryModel.shared
    @Environment(\.dynamicTypeSize) private var typeSize
    @AppStorage(DisplayPreferences.privacyModeKey) private var privacyMode = false
    @State private var writing: NewDream?
    @State private var editing: Dream?
    @State private var deleting: Dream?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.xl) {
                // Outside the lazy list: scrolling to older dreams doesn't end a recording. And outside the Privacy mode
                // cover, as on Today: a dream can be added while the earlier ones and their nights are hidden.
                DashCard(title: DreamWording.add) {
                    VStack(alignment: .leading, spacing: Space.m) {
                        DreamInput(sample: sample) { writing = NewDream() }
                        // A dream just added is under the cover: how many there are says that it was saved.
                        if privacyMode, let count = diary.log?.dreams.count, count > 0 {
                            Label(DreamWording.inDiary(count), systemImage: "checkmark")
                                .font(DashFont.body)
                                .foregroundStyle(Ink.primary)
                        }
                    }
                }
                LazyVStack(alignment: .leading, spacing: Space.xl) {
                    if let log = diary.log {
                        if log.dreams.isEmpty {
                            ChartCaption(DreamWording.empty)
                        }
                        ForEach(log.days, id: \.self) { day in
                            DashCard(title: DashboardWording.longDay(day), trailing: night(day)) {
                                ForEach(log.dreams(on: day)) { row($0) }
                            }
                        }
                    }
                    ChartCaption(DreamWording.kept)
                }
                .privacyCover(privacyMode)
            }
            .padding(.top, Space.xs)
            .padding(.bottom, Space.xxl + Space.xl)
        }
        .dashPage()
        .navigationTitle(DreamWording.title)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            diary.pageAppeared()
            diary.load(sample: sample)
        }
        .onDisappear {
            diary.pageGone()
            diary.stopPlaying()
        }
        .dreamEditor($writing)
        .sheet(item: $editing) { dream in
            DreamEditor(title: DreamWording.title, text: dream.text, mayBeEmpty: dream.recorded) {
                diary.setText($0, id: dream.id)
            }
        }
        .confirmationDialog(DreamWording.deleteTitle, isPresented: Binding(
            get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible) {
            Button(DreamWording.delete, role: .destructive) {
                if let dream = deleting { diary.delete(dream) }
                deleting = nil
            }
            Button("Cancel", role: .cancel) { deleting = nil }
        } message: {
            Text(DreamWording.deleteNote)
        }
    }

    private func night(_ day: String) -> String? {
        DreamWording.night(asleepMinutes: trends.first { $0.iso == day }?.asleepMinutes)
    }

    private func row(_ dream: Dream) -> some View {
        VStack(alignment: .leading, spacing: Space.s) {
            HStack(alignment: .firstTextBaseline) {
                let labels = typeSize.isAccessibilitySize
                    ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0)) : AnyLayout(HStackLayout(alignment: .firstTextBaseline))
                labels {
                    Text(ClockText.minute(dream.minute))
                        .monospacedDigit()
                    if dream.recorded { Text(DreamWording.voice) }
                }
                Spacer(minLength: Space.s)
                Menu {
                    Button(dream.text.isEmpty ? DreamWording.addWords : DreamWording.edit, systemImage: "pencil") {
                        editing = dream
                    }
                    Button(DreamWording.delete, systemImage: "trash", role: .destructive) { deleting = dream }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .frame(minWidth: 44, minHeight: 44, alignment: .trailing)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("Change this dream")
            }
            .font(DashFont.caption)
            .foregroundStyle(Ink.secondary)
            if !dream.text.isEmpty {
                Text(dream.text)
                    .font(DashFont.body)
                    .foregroundStyle(Ink.primary)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            if dream.recorded {
                let plays = diary.playing == dream.id
                DreamButton(title: plays ? DreamWording.stopPlaying : DreamWording.play,
                            symbol: plays ? "stop.fill" : "play.fill") {
                    if plays { diary.stopPlaying() } else { diary.play(dream) }
                }
                .disabled(diary.recordingSince != nil)
            }
        }
    }
}

// MARK: - Settings

/// The diary's switches. With the first one off, nothing asks; the dreams stay, and Trends still opens them.
struct DreamSection: View {
    @EnvironmentObject var ring: RingSyncModel
    @AppStorage(DreamDiary.enabledKey) private var enabled = false
    @AppStorage(DreamDiary.nightKey) private var atNight = false

    var body: some View {
        Section {
            Toggle(DreamWording.switchTitle, isOn: $enabled)
                .tint(Status.good)
                .onChange(of: enabled) { _, _ in ring.planDreamNotices() }
                .settingNote(DreamWording.switchNote)
            if enabled {
                Toggle(DreamWording.noticeSwitch, isOn: Binding(get: { ring.dreamNoticeOn },
                                                                set: { ring.setDreamNotice($0) }))
                    .tint(Status.good)
                    .settingNote(DreamWording.noticeNote)
                if ring.dreamNoticeRefused {
                    ChartCaption(SettingsLayout.notificationsOff)
                }
                Toggle(DreamWording.nightSwitch, isOn: $atNight)
                    .tint(Status.good)
                    .settingNote(DreamWording.nightNote)
            }
        } header: {
            Text(DreamWording.title).foregroundStyle(Ink.secondary)
        }
        .listRowBackground(Surface.card)
    }
}
