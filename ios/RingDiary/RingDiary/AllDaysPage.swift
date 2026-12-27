import Foundation
import RingDiaryCore
import RingKit
import RingReport
import SwiftUI
import UIKit

/// The Settings page's "Your data" section: one row that opens the page (docs/EXPORT.md, "All your days in one file").
struct AllDaysSection: View {
    var body: some View {
        Section {
            NavigationLink {
                AllDaysPage()
            } label: {
                Label(AllDaysWording.title, systemImage: "tablecells")
            }
        } header: {
            Text(AllDaysWording.sectionHeader).foregroundStyle(Ink.secondary)
        } footer: {
            Text(AllDaysWording.entryFooter).foregroundStyle(Ink.secondary)
        }
        .listRowBackground(Surface.card)
    }
}

/// What the file holds, and Share, which makes it and opens the share sheet. The app sends it nowhere; the file is
/// removed when the share sheet closes and when the page closes.
struct AllDaysPage: View {
    @EnvironmentObject var ring: RingSyncModel
    @StateObject private var export = AllDaysModel()
    /// Privacy mode (P2): nothing is shared until it is off.
    @AppStorage(DisplayPreferences.privacyModeKey) private var privacyMode = false

    var body: some View {
        List {
            Section {
                ForEach(AllDaysWording.about, id: \.self) { line in
                    Text(line)
                        .font(DashFont.body)
                        .foregroundStyle(Ink.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .listRowBackground(Surface.card)

            Section {
                Button {
                    export.make(store: ring.dashboardStore)
                } label: {
                    HStack(spacing: Space.s) {
                        if export.making { ProgressView() }
                        Image(systemName: "square.and.arrow.up").accessibilityHidden(true)
                        Text(export.progress ?? AllDaysWording.button)
                    }
                    .frame(maxWidth: .infinity)
                }
                .tint(Ink.primary)
                .disabled(export.making || privacyMode || RingSyncModel.pretendsRings)
                if let problem = export.problem {
                    Text(problem).foregroundStyle(Status.fairInk)
                }
                if privacyMode {
                    Text(AllDaysWording.privacyFooter).foregroundStyle(Ink.secondary)
                }
            }
            .listRowBackground(Surface.card)
        }
        .scrollContentBackground(.hidden)
        .background(Surface.page)
        .navigationTitle(AllDaysWording.title)
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: Binding(get: { export.files != nil }, set: { if !$0 { export.sharingEnded() } })) {
            if let files = export.files {
                ShareSheet(items: files) { export.sharingEnded() }
                    .ignoresSafeArea()
            }
        }
        .onChange(of: privacyMode) { _, hidden in if hidden { export.cancel() } }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)) { _ in
            export.leftTheApp()
        }
        .onDisappear { export.cancel() }
    }
}

@MainActor
final class AllDaysModel: ObservableObject {
    @Published private(set) var making = false
    @Published private(set) var progress: String?
    @Published private(set) var problem: String?
    @Published private(set) var files: [URL]?

    /// How many files are being made, on any page, also one that was closed: Delete all my data waits.
    private static var writing = 0
    static var isWriting: Bool { writing > 0 }

    /// The request whose file may still be shown (`TempExport.Ticket`); closing the page ends it.
    private var ticket = TempExport.Ticket()

    private enum Stop: Error { case ended, empty, unreadable, damaged, notConfirmed }

    /// Asks for Face ID, Touch ID or the passcode, reads every day, a month at a time, writes the file and opens the
    /// share sheet.
    func make(store: PhoneRingStore?) {
        guard !RingSyncModel.pretendsRings, !making, !DeleteAllRun.shared.blocksWork else { return }
        guard let store else { problem = AllDaysWording.failed; return }
        making = true
        Self.writing += 1
        problem = nil
        let id = ticket.start()
        let dir = DoctorReportFiles.folder(for: id)
        Task {
            do {
                let urls = try await write(store: store, id: id, dir: dir)
                if ticket.isCurrent(id) { files = urls } else { DoctorReportFiles.remove(dir) }
            } catch Stop.ended {
                // The page closed: nothing to say.
            } catch Stop.empty {
                problem = AllDaysWording.empty
            } catch Stop.unreadable {
                problem = AllDaysWording.unreadable
            } catch Stop.damaged {
                problem = AllDaysWording.damaged
            } catch Stop.notConfirmed {
                problem = AppLockWording.notShared
            } catch PhoneRingStore.StoreError.busy {
                problem = AllDaysWording.busy
            } catch {
                problem = AllDaysWording.failed
            }
            making = false
            progress = nil
            Self.writing -= 1
        }
    }

    private func write(store: PhoneRingStore, id: UUID, dir: URL) async throws -> [URL] {
        let result = await DeviceOwner.confirm(AppLockWording.shareReason) { self.ticket.isCurrent(id) }
        guard result == .goAhead else { throw result == .notConfirmed ? Stop.notConfirmed : Stop.ended }
        progress = AllDaysWording.making
        guard let first = try await store.firstDay() else { throw Stop.empty }
        let tagged = DayTagStore.read(), checkedIn = MorningCheckInStore.read(), times = await store.sleepTimesProblem
        guard let tags = tagged.shownLog, let felt = checkedIn.shownLog, times != .notReadable else { throw Stop.unreadable }
        guard !tagged.isDamaged, !checkedIn.isDamaged, times == nil else { throw Stop.damaged }
        let last = DoctorReportModel.today()
        let total = last.days(since: first) + 1
        guard total > 0 else { throw Stop.empty }
        // Newest month first, as the store reads back from a day; the file is oldest first.
        var months: [[AllDaysRow]] = []
        var end = last, left = total
        while left > 0 {
            let count = min(30, left)
            months.append(try await store.allDaysRows(through: end, count: count))
            guard ticket.isCurrent(id) else { throw Stop.ended }
            left -= count
            progress = AllDaysWording.progress(total - left, of: total)
            guard let before = end.adding(days: -count) else { break }
            end = before
        }
        var rows = months.reversed().flatMap { $0 }
        for i in rows.indices {
            let day = rows[i].numbers.date.iso
            rows[i].tags = tags.names(on: day)
            rows[i].tagAmounts = tags.amounts(on: day)
            rows[i].felt = felt.feeling(on: day)?.label
        }
        let made = WallMinute(instant: Date(), timeZone: .current) ?? last.midnight
        let days = rows
        return try await Task.detached(priority: .userInitiated) {
            guard let text = AllDaysExport.csv(days, made: made) else { throw Stop.empty }
            return try TempExport.write(into: dir, files: [(AllDaysExport.fileName(last: last), { Data(text.utf8) })],
                                        folderAttributes: [.protectionKey: FileProtectionType.complete],
                                        options: [.atomic, .completeFileProtection])
        }.value
    }

    /// The confirmation was for this visit: what is being made is dropped.
    func leftTheApp() { ticket.invalidate() }

    /// The page closed or Privacy mode came on: what is being made is dropped, and an open share sheet closes.
    func cancel() {
        ticket.invalidate()
        sharingEnded()
    }

    /// The share sheet closed (shared or not): the file goes.
    func sharingEnded() {
        if let dir = files?.first?.deletingLastPathComponent() { DoctorReportFiles.remove(dir) }
        files = nil
    }
}
