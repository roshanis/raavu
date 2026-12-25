import Foundation
import LinkPresentation
import RingDiaryCore
import RingKit
import RingReport
import SwiftUI
import UIKit

/// The Settings page's "Your doctor" section: one row that opens the report page (docs/IPHONE.md, "Report for
/// your doctor"). In sample mode, RING_DIARY_DEMO_SCREEN=doctor-report opens Settings from the Ring tab, scrolls
/// to this row (SettingsPage) and then opens the page by itself, in a sheet, for a screenshot.
struct DoctorReportSection: View {
    @EnvironmentObject var model: SummaryModel
    @State private var demoOpen = false

    var body: some View {
        Section {
            NavigationLink {
                DoctorReportPage()
            } label: {
                Label(DoctorReportWording.entry, systemImage: "doc.text")
            }
            .id("doctor")
            .sheet(isPresented: $demoOpen) {
                NavigationStack { DoctorReportPage() }
            }
        } header: {
            Text(DoctorReportWording.sectionHeader).foregroundStyle(Ink.secondary)
        } footer: {
            Text(DoctorReportWording.entryFooter).foregroundStyle(Ink.secondary)
        }
        .listRowBackground(Surface.card)
        .task {
            guard model.isDemo, model.demoScreen == "doctor-report" else { return }
            try? await Task.sleep(for: .milliseconds(800))
            demoOpen = true
        }
    }
}

/// The report page: how many days, an optional name, what the report holds, and Share report, which makes
/// the PDF and the FHIR file and opens the share sheet with both. Nothing is sent anywhere by the app; the
/// files are temporary and removed when the share sheet closes and when the page closes.
struct DoctorReportPage: View {
    @EnvironmentObject var ring: RingSyncModel
    @EnvironmentObject var model: SummaryModel
    @StateObject private var report = DoctorReportModel()
    @FocusState private var nameFocused: Bool
    /// Privacy mode (P2): the preview is covered and the share buttons wait until it is off.
    @AppStorage(DisplayPreferences.privacyModeKey) private var privacyMode = false

    var body: some View {
        ScrollViewReader { scroller in
            List {
                Section {
                    Text(DoctorReportWording.intro)
                        .font(DashFont.body)
                        .foregroundStyle(Ink.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Picker(DoctorReportWording.lengthLabel, selection: $report.length) {
                        ForEach(ReportLength.allCases, id: \.self) { length in
                            Text(length.label).tag(length)
                        }
                    }
                    .pickerStyle(.segmented)
                    .accessibilityLabel(DoctorReportWording.lengthLabel)
                }
                .listRowBackground(Surface.card)

                Section {
                    TextField(DoctorReportWording.nameLabel, text: $report.name)
                        .textContentType(.name)
                        .autocorrectionDisabled()
                        .submitLabel(.done)
                        .focused($nameFocused)
                } footer: {
                    Text(DoctorReportWording.nameFooter).foregroundStyle(Ink.secondary)
                }
                .listRowBackground(Surface.card)

                Section {
                    preview
                        .privacyCover(privacyMode)
                } header: {
                    Text(DoctorReportWording.previewHeader).foregroundStyle(Ink.secondary)
                }
                .listRowBackground(Surface.card)

                Section {
                    Button {
                        nameFocused = false
                        report.makeFiles()
                    } label: {
                        HStack(spacing: Space.s) {
                            if report.making {
                                ProgressView().tint(Ink.onProminent)
                            }
                            Label(report.making ? DoctorReportWording.making : DoctorReportWording.shareButton,
                                  systemImage: "square.and.arrow.up")
                                .labelStyle(.titleAndIcon)
                        }
                        .foregroundStyle(report.canShare && !privacyMode ? Ink.onProminent : Ink.secondary)
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Surface.prominent)
                    .controlSize(.large)
                    .disabled(!report.canShare || privacyMode)
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                    if report.writeFailed {
                        Text(DoctorReportWording.writeFailed).foregroundStyle(Status.fairInk)
                    }
                    if report.notConfirmed {
                        Text(AppLockWording.notShared).foregroundStyle(Status.fairInk)
                    }
                    if privacyMode {
                        Text(DoctorReportWording.privacyFooter).foregroundStyle(Ink.secondary)
                    }
                } footer: {
                    Text(DoctorReportWording.filesFooter)
                        .foregroundStyle(Ink.secondary)
                        .padding(.top, Space.s)
                }
                .id("share")

                // The plain data export (docs/EXPORT.md): the same days, no name, for a spreadsheet or an AI tool.
                Section {
                    Button {
                        nameFocused = false
                        report.makeDataFiles()
                    } label: {
                        HStack(spacing: Space.s) {
                            if report.makingData { ProgressView() }
                            Label(report.makingData ? DoctorReportWording.dataMaking : DoctorReportWording.dataButton,
                                  systemImage: "tablecells")
                                .labelStyle(.titleAndIcon)
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .tint(Ink.primary)
                    .disabled(!report.canShare || report.makingData || privacyMode)
                } footer: {
                    Text(DoctorReportWording.dataFooter).foregroundStyle(Ink.secondary)
                }
                .listRowBackground(Surface.card)
            }
            .task {
                // Sample mode only: after a few seconds, scroll down so the later screenshot shows Share
                // report and the note under it (tools/ios_screenshots.sh, DOCTOR_REPORT).
                guard model.isDemo, model.demoScreen == "doctor-report" else { return }
                try? await Task.sleep(for: .seconds(4))
                withAnimation { scroller.scrollTo("share", anchor: .bottom) }
            }
        }
        .scrollContentBackground(.hidden)
        .background(Surface.page)
        .navigationTitle(DoctorReportWording.pageTitle)
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: Binding(get: { report.files != nil }, set: { if !$0 { report.sharingEnded() } })) {
            if let files = report.files {
                ShareSheet(items: files) { report.sharingEnded() }
                    .ignoresSafeArea()
            }
        }
        .onAppear {
            // Each share removes only its own files (D5); leftovers from an app stopped midway go at launch.
            report.load(store: ring.dashboardStore)
        }
        .onChange(of: report.length) { _, _ in report.load(store: ring.dashboardStore) }
        .onChange(of: ring.isSyncing) { _, syncing in
            // A report refused during a sync is read again when it ends.
            if !syncing, report.state == .busy { report.load(store: ring.dashboardStore) }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)) { _ in
            report.leftTheApp()
        }
        .onDisappear {
            report.cancel()
        }
    }

    @ViewBuilder private var preview: some View {
        switch report.state {
        case .loading:
            HStack(spacing: Space.s) {
                ProgressView()
                Text(DoctorReportWording.loading).foregroundStyle(Ink.secondary)
            }
        case .busy:
            Text(DoctorReportWording.busy).foregroundStyle(Ink.secondary)
        case .failed:
            VStack(alignment: .leading, spacing: Space.s) {
                Text(DoctorReportWording.failed).foregroundStyle(Status.fairInk)
                Button(DoctorReportWording.retry) { report.load(store: ring.dashboardStore) }
            }
        case .ready(let r):
            if r.isEmpty {
                Text(DoctorReportWording.empty).foregroundStyle(Ink.secondary)
            } else {
                Text(DoctorReportWording.coverage(r.daysWithData, of: r.window.count))
                    .font(DashFont.body)
                    .foregroundStyle(Ink.primary)
                ForEach(r.summaries, id: \.metric) { s in
                    LabeledContent {
                        Text(s.average.map { DoctorReportWording.metricLine(days: s.daysWithData,
                                                                            average: ReportFormat.value($0, s.metric)) }
                             ?? DoctorReportWording.noReadings)
                            .font(DashFont.caption)
                            .foregroundStyle(Ink.secondary)
                            .multilineTextAlignment(.trailing)
                    } label: {
                        Text(s.metric.title).font(DashFont.body)
                    }
                }
            }
        }
    }
}

/// What the report page shows and does. Reads run on PhoneRingStore's actor; the files are made off the
/// main thread.
@MainActor
final class DoctorReportModel: ObservableObject {
    enum State: Equatable {
        case loading
        case busy
        case failed
        case ready(DoctorReport)
    }

    @Published var length: ReportLength = .days30
    /// The name typed for this report. Never saved.
    @Published var name = ""
    @Published private(set) var state: State = .loading
    @Published private(set) var making = false
    @Published private(set) var writeFailed = false
    @Published private(set) var notConfirmed = false
    /// The two files while the share sheet is open.
    @Published private(set) var files: [URL]?

    /// How many shares are being written, on any report page, also one that was closed: Delete all my data waits.
    private static var writing = 0
    static var isWriting: Bool { writing > 0 }

    private var loadTask: Task<Void, Never>?
    /// The share request whose files may still be shown (`TempExport.Ticket`); closing the page ends it.
    private var ticket = TempExport.Ticket()

    var canShare: Bool {
        if RingSyncModel.pretendsRings { return false }   // made-up readings stay in the Simulator
        if case .ready(let r) = state { return !r.isEmpty && !making && !makingData }
        return false
    }

    func load(store: PhoneRingStore?) {
        loadTask?.cancel()
        ticket.invalidate()
        guard let store else {
            state = .failed
            return
        }
        state = .loading
        writeFailed = false
        notConfirmed = false
        let window = ReportWindow(lastDay: Self.today(), length: length)
        loadTask = Task {
            do {
                let metrics = try await store.reportMetrics(window: window)
                guard !Task.isCancelled else { return }
                let made = WallMinute(instant: Date(), timeZone: .current) ?? window.lastDay.midnight
                state = .ready(DoctorReport(window: window, made: made, name: nil, days: metrics.map { ReportDay($0) }))
            } catch PhoneRingStore.StoreError.busy {
                if !Task.isCancelled { state = .busy }
            } catch {
                if !Task.isCancelled { state = .failed }
            }
        }
    }

    /// The page closed: the load stops, and files still being written are removed when their writing ends.
    func cancel() {
        loadTask?.cancel()
        ticket.invalidate()
    }

    /// The confirmation was for this visit: files still being written are removed when their writing ends.
    func leftTheApp() { ticket.invalidate() }

    /// Makes the two files for the report shown, with the name as typed now, then opens the share sheet.
    func makeFiles() {
        guard !RingSyncModel.pretendsRings, case .ready(let shown) = state, !shown.isEmpty, !making, !makingData,
              !DeleteAllRun.shared.blocksWork else { return }
        making = true
        Self.writing += 1
        writeFailed = false
        notConfirmed = false
        let report = DoctorReport(window: shown.window, made: shown.made, name: name, days: shown.days)
        let id = ticket.start()
        let dir = DoctorReportFiles.folder(for: id)
        Task {
            guard await ownerConfirms(shown, id: id) else {
                making = false
                Self.writing -= 1
                return
            }
            let urls = await Task.detached(priority: .userInitiated) { try? DoctorReportFiles.write(report, into: dir) }.value
            making = false
            show(urls, id: id, dir: dir)
            Self.writing -= 1
        }
    }

    @Published private(set) var makingData = false

    /// Makes the plain data files (JSON and CSV, `DataExport`) for the days shown, with no name, then opens the
    /// share sheet.
    func makeDataFiles() {
        guard !RingSyncModel.pretendsRings, case .ready(let shown) = state, !shown.isEmpty, !making, !makingData,
              !DeleteAllRun.shared.blocksWork else { return }
        makingData = true
        Self.writing += 1
        writeFailed = false
        notConfirmed = false
        let id = ticket.start()
        let dir = DoctorReportFiles.folder(for: id)
        Task {
            guard await ownerConfirms(shown, id: id) else {
                makingData = false
                Self.writing -= 1
                return
            }
            let urls = await Task.detached(priority: .userInitiated) { try? DoctorReportFiles.writeData(shown, into: dir) }.value
            makingData = false
            show(urls, id: id, dir: dir)
            Self.writing -= 1
        }
    }

    /// Face ID, Touch ID or the passcode, once for making and sharing, and only for the days on screen now: a page that
    /// closed or shows other days makes nothing.
    private func ownerConfirms(_ shown: DoctorReport, id: UUID) async -> Bool {
        let result = await DeviceOwner.confirm(AppLockWording.shareReason) {
            self.ticket.isCurrent(id) && self.state == .ready(shown)
        }
        notConfirmed = result == .notConfirmed
        return result == .goAhead
    }

    /// Opens the share sheet with the files of request `id`, if it is still the current one; a stale request
    /// (the page closed while it was writing) removes its own folder and nothing else.
    private func show(_ urls: [URL]?, id: UUID, dir: URL) {
        guard ticket.isCurrent(id) else {
            DoctorReportFiles.remove(dir)
            return
        }
        if let urls { files = urls } else { writeFailed = true }
    }

    /// The share sheet closed (shared or not): the files go.
    func sharingEnded() {
        if let dir = files?.first?.deletingLastPathComponent() { DoctorReportFiles.remove(dir) }
        files = nil
    }

    static func today() -> RingDay {
        WallMinute(instant: Date(), timeZone: .current)?.ringDay ?? PhoneRingStore.wallNow().minute.ringDay
    }
}

/// The report's two temporary files, in their own folder in the app's temporary directory, protected while
/// the phone is locked, removed after sharing (each request only its own) and, for an app stopped midway,
/// at the next launch (`TempCopiesOnDisk.removeAtLaunch`).
enum DoctorReportFiles {
    static var folder: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("Ring report", isDirectory: true)
    }

    /// The folder of share request `id`.
    static func folder(for id: UUID) -> URL {
        folder.appendingPathComponent(id.uuidString, isDirectory: true)
    }

    /// Writes "<stem>.pdf" and "<stem> FHIR.json" in `dir` and returns their URLs (PDF first). On any failure
    /// the folder is removed (`TempExport.write`).
    static func write(_ report: DoctorReport, into dir: URL) throws -> [URL] {
        let zone = TimeZone.current
        return try TempExport.write(into: dir, files: [
            (report.fileStem + ".pdf", { Data(ReportPDF.bytes(report)) }),
            (report.fileStem + " FHIR.json", {
                Data(FHIRReport.json(report, seed: UUID().uuidString) { wall in
                    zone.secondsFromGMT(for: wall.instant(secondsFromGMT: zone.secondsFromGMT()))
                }.utf8)
            }),
        ], folderAttributes: [.protectionKey: FileProtectionType.complete], options: [.atomic, .completeFileProtection])
    }

    /// Writes "Ring data <first> to <last>.json" and ".csv" (`DataExport`) in `dir` and returns their URLs.
    /// The report's name is never in them. On any failure the folder is removed (`TempExport.write`).
    static func writeData(_ report: DoctorReport, into dir: URL) throws -> [URL] {
        let stem = DataExport.fileStem(report)
        return try TempExport.write(into: dir, files: [
            (stem + ".json", { Data(try DataExport.json(report).utf8) }),
            (stem + ".csv", { Data(try DataExport.csv(report).utf8) }),
        ], folderAttributes: [.protectionKey: FileProtectionType.complete], options: [.atomic, .completeFileProtection])
    }

    /// Removes one request's folder.
    static func remove(_ dir: URL) {
        try? FileManager.default.removeItem(at: dir)
    }

    /// Removes every request's folder (once per launch, before any report is made).
    static func removeAll() {
        try? FileManager.default.removeItem(at: folder)
    }
}

/// The system share sheet, for files or a picture.
struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    let onFinish: () -> Void

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: items, applicationActivities: nil)
        controller.completionWithItemsHandler = { _, _, _, _ in onFinish() }
        return controller
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

/// A picture for the share sheet, which shows no name and no preview for a bare UIImage.
final class SharedPicture: NSObject, UIActivityItemSource {
    private let image: UIImage
    private let title: String

    init(_ image: UIImage, title: String) {
        self.image = image
        self.title = title
    }

    func activityViewControllerPlaceholderItem(_ controller: UIActivityViewController) -> Any { image }

    func activityViewController(_ controller: UIActivityViewController,
                                itemForActivityType type: UIActivity.ActivityType?) -> Any? { image }

    func activityViewControllerLinkMetadata(_ controller: UIActivityViewController) -> LPLinkMetadata? {
        let preview = LPLinkMetadata()
        preview.title = title
        preview.imageProvider = NSItemProvider(object: image)
        return preview
    }
}
