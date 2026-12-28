#if canImport(Android)
import Android
#endif
import XCTest
@testable import RingDiaryCore

final class DeleteAllTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("delete-all-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: root) }

    private func write(_ path: String) throws {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: url)
    }

    private func mark(_ name: String = DeleteAllMark.eraseName) -> DeleteAllMark { DeleteAllMark(name, in: root) }

    func testTheMarkIsWrittenKeptAndRemoved() {
        let mark = DeleteAllMark(DeleteAllMark.eraseName, in: root.appendingPathComponent("Application Support"))
        XCTAssertEqual(mark.presence, .absent)
        XCTAssertTrue(mark.clear(), "nothing to remove is fine, also without the folder")
        XCTAssertTrue(mark.set())
        XCTAssertEqual(mark.presence, .present)
        XCTAssertTrue(mark.set(), "a second confirmation keeps the mark")
        XCTAssertTrue(mark.clear())
        XCTAssertEqual(mark.presence, .absent)
    }

    /// The disk says that it may not have the change, before the mark is removed or after it. Then the mark is there to
    /// see, so nothing opens and no power cut can bring back one that nobody knows of.
    func test_D8_aMarkWhoseRemovalMayNotBeOnTheDiskIsPutBack() {
        for failing in 1...2 {
            var mark = mark()
            XCTAssertTrue(mark.set())
            let calls = Counter()
            mark.flushed = { _ in calls.next() != failing }
            XCTAssertFalse(mark.clear())
            XCTAssertEqual(mark.presence, .present, "\(failing)")
        }
        for failing in 1...2 {
            var mark = mark()
            let calls = Counter()
            mark.flushed = { _ in calls.next() != failing }
            XCTAssertFalse(mark.set(), "\(failing)")
        }
    }

    /// A mark that was not there is never made by a removal: it would be a deletion nobody asked for.
    func test_D8_removingAMarkNeverMakesOne() {
        for failing in 1...3 {
            var mark = mark()
            let calls = Counter()
            mark.flushed = { _ in calls.next() != failing }
            for _ in 0..<3 {
                _ = mark.clear()
                XCTAssertEqual(mark.presence, .absent, "\(failing)")
            }
        }
    }

    /// Only an empty file is a mark. What else has its name confirms nothing, and a real mark takes its place without
    /// anything outside being changed.
    func test_D8_onlyAnEmptyFileIsAMark() throws {
        let mark = mark(), url = root.appendingPathComponent(DeleteAllMark.eraseName), fm = FileManager.default
        try write("elsewhere")
        fm.createFile(atPath: root.appendingPathComponent("empty").path, contents: nil)
        let others: [() throws -> Void] = [
            { try self.write(DeleteAllMark.eraseName) },
            { try self.write(DeleteAllMark.eraseName + "/in-it") },
            { try fm.createSymbolicLink(at: url, withDestinationURL: self.root.appendingPathComponent("elsewhere")) },
            { try fm.createSymbolicLink(at: url, withDestinationURL: self.root.appendingPathComponent("empty")) },
            { try fm.createSymbolicLink(at: url, withDestinationURL: self.root.appendingPathComponent("not-there")) },
        ]
        for make in others {
            try make()
            XCTAssertEqual(mark.presence, .absent)
            XCTAssertTrue(mark.clear())
            XCTAssertTrue(mark.set())
            XCTAssertEqual(mark.presence, .present)
            XCTAssertTrue(mark.clear())
            XCTAssertEqual(FilePresence.of(url.path), .absent)
        }
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("elsewhere")), Data("x".utf8))
        XCTAssertEqual(FilePresence.of(root.appendingPathComponent("not-there").path), .absent)
    }

    /// A full flush that failed is not made good by a plain one, unless the disk has no full one.
    func test_D8_aFailedFlushIsAFailure() {
        for (code, works) in [(EIO, false), (ENOSPC, false), (ENOTSUP, true)] {
            var plain = 0
            XCTAssertEqual(DiskFlush.flush(0, full: { _ in errno = code; return -1 }, plain: { _ in plain += 1; return 0 }), works)
            XCTAssertEqual(plain, works ? 1 : 0)
        }
        XCTAssertFalse(DiskFlush.flush(0, full: { _ in errno = ENOTSUP; return -1 }, plain: { _ in -1 }))
    }

    /// A path through a file is an error that is not "no such file": the answer is unknown, never "not there".
    func testAMarkThatCannotBeLookedUpIsUnknown() throws {
        try write("a-file")
        let mark = DeleteAllMark(DeleteAllMark.eraseName, in: root.appendingPathComponent("a-file"))
        XCTAssertEqual(mark.presence, .unknown)
        XCTAssertFalse(mark.set())
        XCTAssertFalse(mark.clear())
    }

    func testTheRingFolderGoesWithEveryFileInItAndTheMarkStays() throws {
        for name in ["ring.db", "ring.db-wal", "ring.db-shm", "day-tags.json", "day-tags.json.damaged-2",
                     "morning-checkins.json", "experiments.json", "health-export.db", "gesture-test.log",
                     "later/new-file"] {
            try write("Ring/" + name)
        }
        let mark = mark()
        XCTAssertTrue(mark.set())
        XCTAssertTrue(DeleteAllData.removeFolder(root.appendingPathComponent("Ring")))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), [DeleteAllMark.eraseName])
        XCTAssertTrue(DeleteAllData.removeFolder(root.appendingPathComponent("Ring")), "already gone")
    }

    /// The ring history goes also when the note about Apple Health can't be written; only the Health record waits for it.
    func test_D8_theHealthRecordWaitsForItsNoteAndNothingElseDoes() throws {
        let ring = root.appendingPathComponent("Ring"), record = "health-export.db"
        func names() -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: ring.path)) ?? []).sorted() }
        for name in ["ring.db", "day-tags.json", record, record + "-wal", "later/new-file"] { try write("Ring/" + name) }
        var asked: [String?] = []
        XCTAssertEqual(DeleteAllData.removeRing(ring, healthRecord: record) { asked.append($0); return false }, [.healthNote])
        XCTAssertEqual(names(), [record, record + "-wal"])
        XCTAssertEqual(DeleteAllData.removeRing(ring, healthRecord: record) {
            asked.append($0)
            XCTAssertEqual(names(), [record, record + "-wal"], "the record is there while the note is made")
            return true
        }, [])
        XCTAssertEqual(asked, Array(repeating: ring.appendingPathComponent(record).path, count: 2))
        XCTAssertEqual(FilePresence.of(ring.path), .absent)
        // No folder, and no record in it: an older note is still looked at.
        for make in [false, true] {
            if make { try write("Ring/ring.db") }
            asked = []
            XCTAssertEqual(DeleteAllData.removeRing(ring, healthRecord: record) { asked.append($0); return true }, [])
            XCTAssertEqual(asked, [nil])
        }
    }

    /// The record is a link or a folder: it goes, what a link leads to stays, and the note is asked about it each time.
    func test_D8_aDamagedHealthRecordGoes() throws {
        let ring = root.appendingPathComponent("Ring"), record = "health-export.db"
        try write("elsewhere.db")
        for link in [true, false] {
            try write("Ring/ring.db")
            if link {
                try FileManager.default.createSymbolicLink(at: ring.appendingPathComponent(record),
                                                           withDestinationURL: root.appendingPathComponent("elsewhere.db"))
            } else {
                try write("Ring/\(record)/in-it")
            }
            for works in [false, true] {
                XCTAssertEqual(DeleteAllData.removeRing(ring, healthRecord: record) {
                    XCTAssertEqual($0, ring.appendingPathComponent(record).path)
                    return works
                }, works ? [] : [.healthNote])
            }
            XCTAssertEqual(FilePresence.of(ring.path), .absent)
        }
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("elsewhere.db")), Data("x".utf8))
    }

    /// A file where the ring folder should be, or a link: it goes, and no try gets stuck on it.
    func test_D8_aFileInPlaceOfTheRingFolderGoes() throws {
        let ring = root.appendingPathComponent("Ring")
        try write("Ring")
        XCTAssertEqual(DeleteAllData.removeRing(ring, healthRecord: "health-export.db") { $0 == nil }, [])
        XCTAssertEqual(FilePresence.of(ring.path), .absent)
        try write("elsewhere/file")
        try FileManager.default.createSymbolicLink(at: ring, withDestinationURL: root.appendingPathComponent("elsewhere"))
        XCTAssertEqual(DeleteAllData.removeRing(ring, healthRecord: "health-export.db") { $0 == nil }, [])
        XCTAssertEqual(FilePresence.of(ring.path), .absent)
        XCTAssertEqual(FilePresence.of(root.appendingPathComponent("elsewhere/file").path), .present)
        // Where the phone can't say what is there, nothing is touched.
        try write("a-file")
        let under = root.appendingPathComponent("a-file/Ring")
        XCTAssertEqual(DeleteAllData.removeRing(under, healthRecord: "health-export.db") { _ in XCTFail("asked"); return true },
                       [.ringData])
    }

    func testOnlyTheAppsOwnTemporaryCopiesGo() throws {
        try write("tmp/phone-backup-1/ring.db")
        try write("tmp/of-ios")
        let tmp = root.appendingPathComponent("tmp"), isOurs = { (name: String) in name.hasPrefix("phone-backup-") }
        XCTAssertTrue(DeleteAllData.emptyTemporary(tmp, isOurs: isOurs))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: tmp.path), ["of-ios"])
        XCTAssertTrue(DeleteAllData.emptyTemporary(root.appendingPathComponent("none"), isOurs: isOurs))
        // Not a folder: it can't be read, so it can't be called empty.
        try write("file")
        XCTAssertFalse(DeleteAllData.emptyTemporary(root.appendingPathComponent("file"), isOurs: isOurs))
    }

    func testEverySettingGoesAndAnotherDomainStays() throws {
        let ours = "delete-all-test-" + UUID().uuidString, other = ours + "-other"
        let mine = try XCTUnwrap(UserDefaults(suiteName: ours)), theirs = try XCTUnwrap(UserDefaults(suiteName: other))
        defer { theirs.removePersistentDomain(forName: other) }
        mine.set("ring", forKey: "ringsync.ring-name")
        mine.set(true, forKey: "a-setting-added-later")
        theirs.set(1, forKey: "kept")
        XCTAssertTrue(DeleteAllData.removeSettings(domain: ours, from: mine))
        XCTAssertNil(mine.object(forKey: "ringsync.ring-name"))
        XCTAssertNil(mine.object(forKey: "a-setting-added-later"))
        XCTAssertEqual(theirs.integer(forKey: "kept"), 1)
    }

    func testWordsNameWhatIsLeftAndWhatStays() {
        XCTAssertTrue(DeleteAllWording.failedBody([.ringData, .settings]).contains("Still here: ring data, settings."))
        XCTAssertFalse(DeleteAllWording.failedBody([]).contains("Still here"))
        let stays = DeleteAllWording.stays.joined(separator: " ")
        for word in ["ring's own memory", "backups", "key", "Reports", "iCloud"] { XCTAssertTrue(stays.contains(word), word) }
        XCTAssertTrue(DeleteAllWording.staysInHealth.contains("Health app"))
        // Each reason for stopping says that nothing in Raavu was lost.
        for text in [DeleteAllWording.busy, DeleteAllWording.notConfirmed, DeleteAllWording.couldNotStart] {
            XCTAssertTrue(text.lowercased().contains("nothing"), text)
        }
        for left in [DeleteAllState.HealthLeft.interrupted, .couldNotGoOn, .removal(HealthRemoval(removed: 0, failed: true)), .removal(HealthRemoval(removed: 0, failed: false, refusedSleep: true))] {
            XCTAssertTrue(DeleteAllWording.healthBody(left).contains("Your data in Raavu is not deleted yet."), "\(left)")
            // Not said here: at a start, or after a failed save, nobody knows.
            XCTAssertFalse(DeleteAllWording.healthBody(left).contains("Sending to Health is off"), "\(left)")
        }
        // Everything that is left is named at once.
        let all = DeleteAllWording.healthBody(.removal(HealthRemoval(removed: 3, failed: true, refusedSleep: true,
                                                                     olderMayRemain: true)))
        for part in ["didn't remove everything", "remove sleep,", "Older ones"] { XCTAssertTrue(all.contains(part), part) }
        // Nothing found is no failure: the person is told how to go on, and what to look at.
        let none = HealthRemoval(removed: 4, failed: false, foundNoSteps: true)
        XCTAssertFalse(none.nothingLeft)
        XCTAssertEqual(DeleteAllWording.healthTitle(.removal(none)), "Check Apple Health first")
        XCTAssertTrue(DeleteAllWording.healthBody(.removal(none)).hasPrefix("Health found no steps from Raavu to remove."))
        XCTAssertTrue(DeleteAllWording.healthBody(.removal(none)).contains("tap \(DeleteAllWording.deleteHere)."))
        for left in [DeleteAllState.HealthLeft.interrupted, .removal(HealthRemoval(removed: 0, failed: true, foundNoSteps: true))] {
            XCTAssertEqual(DeleteAllWording.healthTitle(left), "Not everything is removed from Apple Health")
        }
        // The note with the date stays after every deletion, so the list of what stays names it, and so does the choice
        // that leaves entries in Health.
        XCTAssertTrue(stays.contains("One note with a date"))
        XCTAssertTrue(stays.contains(DeleteAllWording.healthDate))
        XCTAssertTrue(DeleteAllWording.healthStays.contains("one note with a date"))
        XCTAssertTrue(DeleteAllWording.healthNote.contains("First turns off sending"))
        XCTAssertTrue(DeleteAllWording.kept.contains("Sending to Apple Health is off"))
        XCTAssertTrue(DeleteAllWording.healthBody(.removal(HealthRemoval(removed: 0, failed: false, refusedSleep: true))).contains("remove sleep,"))
        XCTAssertTrue(DeleteAllWording.healthBody(.removal(HealthRemoval(removed: 0, failed: false, refusedSleep: true, refusedSteps: true))).contains("remove sleep and steps,"))
        XCTAssertTrue(DeleteAllWording.markNotSaved.contains("nothing was changed"))
        XCTAssertTrue(DeleteAllWording.healthAgain.contains("Health") && DeleteAllWording.healthAgain.contains("delete everything"))
        // The widget's entry outlives the app, so deleting the app is no way out.
        XCTAssertTrue(DeleteAllWording.failedBody([.widget]).contains("Deleting the app does not remove"))
        XCTAssertFalse(DeleteAllWording.failedBody([.ringData]).contains("Deleting the app"))
        XCTAssertTrue(DeleteAllWording.doneBody.contains("Home button"))
    }
}

private final class Counter: @unchecked Sendable {
    private var count = 0
    func next() -> Int {
        count += 1
        return count
    }
}

/// Promise D8, with a made-up app: data on the "phone", entries in "Health", a writer that is on its way, and a stop at
/// every step. A stop is a new flow over the same files, as a new start of the app is.
@MainActor
final class DeleteAllFlowTests: XCTestCase {
    /// What outlives a stop of the app.
    private final class Phone {
        let folder: URL
        var data: Set<String> = ["old"]
        var health: Set<String> = ["steps", "sleep"]
        /// What the app noted to leave alone in Health, once its record of it is gone.
        var note: Set<String>?
        var healthAllowed = true
        /// The stored switch: while it is on, a working app sends.
        var sending = true
        var log: [String] = []
        /// What each pass over the phone was told: when the deletion was confirmed.
        var confirmed: [Date] = []
        init(_ folder: URL) { self.folder = folder }

        func has(_ name: String) -> Bool {
            FilePresence.of(folder.appendingPathComponent(name).path) == .present
        }
    }

    /// One run of the app.
    private final class App: DeleteAllWork {
        let phone: Phone
        var isBusy = false
        var yes = true
        var healthFails = false
        /// The switch can't be saved for certain.
        var switchSticks = false
        var left: [DeleteAllData.Left] = []
        /// A save that was already on its way when the data was closed.
        var lateWrite: (() -> Void)?
        /// Called at each step, with its name: a test stops the app here by never coming back.
        var at: ((String) async -> Void)?
        private(set) var working = false
        private(set) var flow: DeleteAllFlow!

        init(_ phone: Phone, marks: DeleteAllFlow.Marks = .init()) {
            self.phone = phone
            flow = DeleteAllFlow(folder: phone.folder, work: self, marks: marks)
            working = flow.state == .none
        }

        /// What the app does by itself while nothing blocks it.
        func save(_ item: String) {
            guard !flow.state.blocksWork else { return }
            phone.data.insert(item)
        }

        func confirmed() async -> Bool {
            await at?("confirm")
            return yes
        }

        func turnOffHealth() -> Bool {
            if !switchSticks { phone.sending = false }
            return !switchSticks
        }

        func removeFromHealth() async -> DeleteAllState.HealthLeft? {
            XCTAssertFalse(phone.sending, "off before Health is touched")
            phone.log.append("health")
            await at?("health")
            if healthFails { return .removal(HealthRemoval(removed: 0, failed: true)) }
            guard phone.healthAllowed else { return .removal(HealthRemoval(removed: 0, failed: false, refusedSleep: true)) }
            phone.health.remove("steps")
            await at?("between kinds")
            phone.health = []
            return nil
        }

        func closeData() async {
            phone.log.append("close")
            lateWrite?()   // finishes while the closing waits for it
            lateWrite = nil
            working = false
        }

        func erase(confirmed: Date) async -> [DeleteAllData.Left] {
            phone.confirmed.append(confirmed)
            XCTAssertTrue(phone.has(DeleteAllMark.eraseName), "never without the mark")
            phone.log.append("erase")
            await at?("erase")
            guard left.isEmpty else { return left }
            phone.data.remove("old")
            await at?("before the note")
            if phone.data.contains("record") || phone.note == nil { phone.note = phone.health }
            await at?("before the record goes")
            phone.data.remove("record")
            await at?("before the settings go")
            phone.data = []
            await at?("after the settings")
            return []
        }

        func resume() { working = true }
    }

    private var phone: Phone!

    override func setUp() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("delete-flow-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        phone = Phone(folder)
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: phone.folder) }

    private func assertOpen(_ app: App, line: UInt = #line) {
        XCTAssertEqual(app.flow.state, .none, line: line)
        XCTAssertTrue(app.working, line: line)
        XCTAssertEqual(try? FileManager.default.contentsOfDirectory(atPath: phone.folder.path), [], line: line)
    }

    /// The whole deletion: closed once, gone over again at the next start, then like new.
    func test_D8_aConfirmedDeletionEndsWithNothingLeft() async {
        for health in [true, false] {
            phone.data = ["old"]
            phone.health = ["steps", "sleep"]
            let app = App(phone)
            app.lateWrite = { self.phone.data.insert("late") }
            await app.flow.start(removeFromHealth: health)
            XCTAssertEqual(app.flow.state, .closeRaavu)
            XCTAssertEqual(phone.data, [])
            XCTAssertEqual(phone.health, health ? [] : ["steps", "sleep"])
            app.save("new")
            XCTAssertEqual(phone.data, [], "nothing is saved until the app has started again")
            // A write that slipped through all the same is gone after the second pass.
            phone.data = ["slipped through"]
            phone.log = []
            // A week later: the pass that finishes it is told the day it was confirmed.
            let then = Date(timeIntervalSinceNow: -7 * 86_400)
            try? FileManager.default.setAttributes([.modificationDate: then],
                                                   ofItemAtPath: phone.folder.appendingPathComponent(DeleteAllMark.eraseName).path)
            let next = App(phone)
            XCTAssertEqual(next.flow.state, .finishing)
            XCTAssertFalse(next.working)
            await next.flow.retry()
            let told = Array(phone.confirmed.suffix(2))
            XCTAssertEqual(told[0].timeIntervalSinceNow, 0, accuracy: 60)
            XCTAssertEqual(told[1].timeIntervalSince(then), 0, accuracy: 1)
            XCTAssertEqual(phone.log, ["erase"], "nothing was open, so nothing is opened to be closed")
            XCTAssertEqual(phone.data, [])
            assertOpen(next)
            // What is saved from here on stays.
            next.save("new")
            let later = App(phone)
            assertOpen(later)
            XCTAssertEqual(phone.data, ["new"])
        }
    }

    func test_D8_aNoOrABusyAppDeletesNothingAndGoesOn() async {
        let app = App(phone)
        app.yes = false
        await app.flow.start(removeFromHealth: true)
        XCTAssertEqual(app.flow.message, DeleteAllWording.notConfirmed)
        assertOpen(app)
        app.isBusy = true
        await app.flow.start(removeFromHealth: true)
        XCTAssertEqual(app.flow.message, DeleteAllWording.busy)
        XCTAssertEqual(phone.log, [])
        XCTAssertEqual(phone.data, ["old"])
    }

    func test_D8_nothingIsSavedWhileFaceIDIsAsked() async {
        let app = App(phone)
        app.at = { step in if step == "confirm" { app.save("while asking") } }
        app.yes = false
        await app.flow.start(removeFromHealth: false)
        XCTAssertEqual(phone.data, ["old"])
    }

    /// The app is stopped at each step, then started again.
    func test_D8_aStopAtAnyStepNeverLosesTheChoiceOrNewData() async throws {
        let steps = ["confirm", "health", "between kinds", "erase", "before the note", "before the record goes",
                     "before the settings go", "after the settings"]
        for stop in steps {
            for name in [DeleteAllMark.eraseName, DeleteAllMark.healthName] {
                try? FileManager.default.removeItem(at: phone.folder.appendingPathComponent(name))
            }
            phone.data = ["old", "record"]
            phone.health = ["steps", "sleep"]
            phone.log = []
            let app = App(phone), reached = expectation(description: stop)
            app.at = { step in
                guard step == stop else { return }
                reached.fulfill()
                await withUnsafeContinuation { (_: UnsafeContinuation<Void, Never>) in }   // never comes back
            }
            Task { await app.flow.start(removeFromHealth: true) }
            await fulfillment(of: [reached], timeout: 5)

            let next = App(phone)
            switch stop {
            case "confirm":
                XCTAssertEqual(next.flow.state, .none)
                XCTAssertEqual(phone.data, ["old", "record"])
            case "health", "between kinds":
                // Not opened and not deleted: the person decides.
                XCTAssertEqual(next.flow.state, .healthLeft(.interrupted))
                XCTAssertFalse(next.working)
                XCTAssertEqual(phone.data, ["old", "record"])
                await next.flow.retry()
                XCTAssertEqual(next.flow.state, .closeRaavu)
                XCTAssertEqual(phone.data, [])
                XCTAssertEqual(phone.health, [])
            default:
                XCTAssertEqual(next.flow.state, .finishing)
                await next.flow.retry()
                XCTAssertEqual(phone.data, [])
                assertOpen(next)
            }
        }
    }

    /// Entries stay in Health, and the app is stopped at each step of the first pass and of the one after it: the note
    /// of what stays is there whenever the record is gone.
    func test_D8_aStopNeverLosesWhatStaysInHealth() async {
        let steps = ["erase", "before the note", "before the record goes", "before the settings go", "after the settings"]
        for pass in 1...2 {
            for stop in steps {
                for name in [DeleteAllMark.eraseName, DeleteAllMark.healthName] {
                    try? FileManager.default.removeItem(at: phone.folder.appendingPathComponent(name))
                }
                phone.data = ["old", "record"]
                phone.health = ["steps", "sleep"]
                phone.note = nil
                if pass == 2 { await App(phone).flow.start(removeFromHealth: false) }
                let app = App(phone), reached = expectation(description: "\(pass) \(stop)")
                app.at = { step in
                    guard step == stop else { return }
                    reached.fulfill()
                    await withUnsafeContinuation { (_: UnsafeContinuation<Void, Never>) in }   // never comes back
                }
                Task { pass == 1 ? await app.flow.start(removeFromHealth: false) : await app.flow.retry() }
                await fulfillment(of: [reached], timeout: 5)
                XCTAssertTrue(phone.data.contains("record") || phone.note == ["steps", "sleep"], "\(pass) \(stop)")
                let next = App(phone)
                XCTAssertEqual(next.flow.state, .finishing)
                await next.flow.retry()
                XCTAssertEqual(phone.data, [])
                XCTAssertEqual(phone.note, ["steps", "sleep"])
                assertOpen(next)
            }
        }
    }

    /// A full disk: the marks can't be written. Health is not asked a second time, and nothing on the phone goes
    /// without the mark.
    func test_D8_aMarkThatCannotBeWrittenIsSaidAsWhatItIs() async {
        let app = App(phone)
        app.flow.marks.set = { _ in false }
        await app.flow.start(removeFromHealth: true)
        XCTAssertEqual(app.flow.message, DeleteAllWording.couldNotStart)
        XCTAssertEqual(phone.log, [])
        assertOpen(app)
        app.flow.marks.set = { [folder = phone.folder] mark in
            mark.set() && FilePresence.of(folder.appendingPathComponent(DeleteAllMark.eraseName).path) == .absent
        }
        await app.flow.start(removeFromHealth: true)
        XCTAssertEqual(app.flow.state, .healthLeft(.couldNotGoOn))
        XCTAssertEqual(phone.data, ["old"])
        XCTAssertEqual(phone.health, [])
        await app.flow.retry()
        XCTAssertEqual(app.flow.state, .healthLeft(.couldNotGoOn))
        app.flow.marks = .init()
        await app.flow.retry()
        XCTAssertEqual(app.flow.state, .closeRaavu)
        XCTAssertEqual(phone.log, ["health", "close", "erase"])
        XCTAssertEqual(phone.data, [])
    }

    func test_D8_aMarkThatCannotBeRemovedIsNamedAndTriedAgain() async {
        let app = App(phone)
        app.flow.marks.clear = { _ in false }
        await app.flow.start(removeFromHealth: true)
        XCTAssertEqual(app.flow.state, .failed([.mark]), "the Health mark")
        app.flow.marks = .init()
        await app.flow.retry()
        XCTAssertEqual(app.flow.state, .closeRaavu)
        let next = App(phone)
        next.flow.marks.clear = { [folder = phone.folder] mark in
            FilePresence.of(folder.appendingPathComponent(DeleteAllMark.healthName).path) == .absent
                && mark.presence == .absent
        }
        await next.flow.retry()
        XCTAssertEqual(next.flow.state, .failed([.mark]), "the erase mark")
        XCTAssertFalse(next.working)
        XCTAssertTrue(DeleteAllWording.failedBody([.mark]).contains("note that a deletion was started"))
        next.flow.marks = .init()
        await next.flow.retry()
        assertOpen(next)
    }

    func test_D8_healthThatDoesNotFinishKeepsTheDataUntilThePersonDecides() async {
        // Tried again, and it works.
        var app = App(phone)
        app.healthFails = true
        await app.flow.start(removeFromHealth: true)
        XCTAssertEqual(app.flow.state, .healthLeft(.removal(HealthRemoval(removed: 0, failed: true))))
        XCTAssertEqual(phone.data, ["old"])
        app.healthFails = false
        await app.flow.retry()
        XCTAssertEqual(app.flow.state, .closeRaavu)
        await App(phone).flow.retry()

        // Kept.
        phone.data = ["old"]
        phone.health = ["steps", "sleep"]
        phone.healthAllowed = false
        app = App(phone)
        await app.flow.start(removeFromHealth: true)
        XCTAssertEqual(app.flow.state, .healthLeft(.removal(HealthRemoval(removed: 0, failed: false, refusedSleep: true))))
        app.flow.keepData()
        XCTAssertEqual(phone.data, ["old"])
        XCTAssertEqual(app.flow.message, DeleteAllWording.kept)
        assertOpen(app)

        // Deleted on the phone only.
        await app.flow.start(removeFromHealth: true)
        await app.flow.deleteOnPhoneOnly()
        XCTAssertEqual(app.flow.state, .closeRaavu)
        XCTAssertEqual(phone.data, [])
        XCTAssertEqual(phone.health, ["steps", "sleep"])
        XCTAssertFalse(phone.has(DeleteAllMark.healthName))
    }

    /// Closed during the Health part, and at the next start the person wants it gone on the phone only: this run never
    /// opened the data, so there is nothing to close and the app starts like new at once.
    func test_D8_deletingAfterAStopNeedsNoSecondStart() async {
        XCTAssertTrue(DeleteAllMark(DeleteAllMark.healthName, in: phone.folder).set())
        let app = App(phone)
        XCTAssertEqual(app.flow.state, .healthLeft(.interrupted))
        await app.flow.deleteOnPhoneOnly()
        assertOpen(app)
        XCTAssertEqual(phone.data, [])
        XCTAssertEqual(phone.log, ["erase"])
        XCTAssertEqual(phone.confirmed.count, 1)
        XCTAssertEqual(phone.confirmed[0].timeIntervalSinceNow, 0, accuracy: 60, "confirmed in this run")
    }

    /// Stopped right after the Health mark, with the switch still on (or on again, because it never reached the disk).
    /// Keep my data opens the app only once sending is off.
    func test_D8_keepingTheDataAfterAStopNeverSendsAgain() async {
        XCTAssertTrue(DeleteAllMark(DeleteAllMark.healthName, in: phone.folder).set())
        phone.sending = true
        let app = App(phone)
        XCTAssertEqual(app.flow.state, .healthLeft(.interrupted))
        app.switchSticks = true
        app.flow.keepData()
        XCTAssertEqual(app.flow.state, .healthLeft(.interrupted))
        XCTAssertEqual(app.flow.message, DeleteAllWording.switchStaysOn)
        XCTAssertTrue(phone.has(DeleteAllMark.healthName))
        await app.flow.retry()
        XCTAssertEqual(app.flow.state, .healthLeft(.interrupted), "and Health isn't touched either")
        XCTAssertEqual(phone.log, [])
        app.switchSticks = false
        app.flow.keepData()
        XCTAssertFalse(phone.sending)
        XCTAssertEqual(app.flow.message, DeleteAllWording.kept)
        assertOpen(app)
        // At the start of a deletion the same: no mark, and nothing touched.
        phone.sending = true
        app.switchSticks = true
        await app.flow.start(removeFromHealth: true)
        XCTAssertEqual(app.flow.message, DeleteAllWording.couldNotStart)
        XCTAssertEqual(phone.log, [])
        assertOpen(app)
    }

    /// The erase mark is gone but the disk may not know: tried again, it is there first, and nothing opens before its
    /// removal is certain.
    func test_D8_aMarkRemovedWithoutTheDiskKnowingIsNotTrusted() async {
        await App(phone).flow.start(removeFromHealth: false)
        let app = App(phone), folder = phone.folder
        app.flow.marks.clear = { mark in
            if mark.presence == .present { try? FileManager.default.removeItem(at: folder.appendingPathComponent(DeleteAllMark.eraseName)) }
            return false
        }
        await app.flow.retry()
        guard case .failed([.mark]) = app.flow.state else { return XCTFail("\(app.flow.state)") }
        app.flow.marks.set = { _ in false }
        let erased = phone.log.count
        await app.flow.retry()
        XCTAssertEqual(app.flow.state, .failed([.mark]))
        XCTAssertEqual(phone.log.count, erased, "nothing is deleted without a mark")
        app.flow.marks = .init()
        await app.flow.retry()   // `erase` looks for the mark itself
        assertOpen(app)

        // The same after a deletion that could not start: no mark to see, and no word from the disk.
        phone.data = ["old"]
        app.flow.marks = .init(set: { _ in false }, clear: { _ in false })
        await app.flow.start(removeFromHealth: false)
        XCTAssertEqual(app.flow.state, .unknown)
        await app.flow.retry()
        XCTAssertEqual(app.flow.state, .unknown)
        app.flow.marks = .init()
        await app.flow.retry()
        assertOpen(app)
        XCTAssertEqual(phone.data, ["old"])
    }

    /// The phone could not say, then both marks are readable and absent, and the disk fails: no deletion comes of it.
    func test_D8_aDoubtAboutTheMarksNeverStartsADeletion() async throws {
        for failing in 1...3 {
            let calls = Counter()
            let marks = DeleteAllFlow.Marks(set: { $0.set() }, clear: { mark in
                var mark = mark
                mark.flushed = { _ in calls.next() != failing }
                return mark.clear()
            })
            let app = App(phone, marks: marks)
            XCTAssertEqual(app.flow.state, failing <= 2 ? .unknown : .none, "\(failing)")
            await app.flow.retry()
            assertOpen(app)
            XCTAssertEqual(App(phone).flow.state, .none)
            XCTAssertEqual(phone.log, [])
            XCTAssertEqual(phone.data, ["old"])
        }
    }

    /// The last run removed its mark and stopped before the disk had that. A power cut could bring the mark back, so
    /// nothing opens, and nothing new is saved, until the disk has it.
    func test_D8_aColdStartWaitsUntilNoMarkCanComeBack() async {
        let app = App(phone, marks: .init(set: { _ in false }, clear: { _ in false }))
        XCTAssertEqual(app.flow.state, .unknown)
        XCTAssertFalse(app.working)
        app.save("new")
        XCTAssertEqual(phone.data, ["old"])
        app.flow.marks = .init()
        await app.flow.retry()
        assertOpen(app)
        app.save("new")
        XCTAssertEqual(phone.data, ["old", "new"])
    }

    /// A mark that is there to see but may not be on the disk: neither Health nor the phone's data is touched while it
    /// can't be written for certain, at a start, after a failed look and at every further try.
    func test_D8_aMarkThatIsOnlySeenStartsNothing() async {
        let fm = FileManager.default
        for name in [DeleteAllMark.eraseName, DeleteAllMark.healthName] {
            let path = phone.folder.appendingPathComponent(name).path
            // The confirmation leaves a mark to see, and neither writing nor removing it is certain.
            let app = App(phone)
            app.flow.marks = .init(set: { _ = $0.set(); return false }, clear: { _ in false })
            await app.flow.start(removeFromHealth: name == DeleteAllMark.healthName)
            XCTAssertEqual(app.flow.state, .unknown)
            XCTAssertTrue(phone.has(name))
            for _ in 0..<3 { await app.flow.retry() }
            let next = App(phone, marks: .init(set: { _ in false }, clear: { _ in false }))
            for _ in 0..<3 { await next.flow.retry() }
            XCTAssertEqual(next.flow.state, name == DeleteAllMark.eraseName ? .failed([.mark]) : .healthLeft(.interrupted))
            if name == DeleteAllMark.healthName { XCTAssertEqual(next.flow.message, DeleteAllWording.markNotSaved) }
            XCTAssertEqual(phone.log, [], name)
            XCTAssertEqual(phone.data, ["old"])
            XCTAssertEqual(phone.health, ["steps", "sleep"])
            try? fm.removeItem(atPath: path)
        }
    }

    /// The choices of the Health step do nothing at any other time.
    func test_D8_theHealthChoicesOnlyWorkInTheHealthStep() async {
        let app = App(phone)
        app.flow.keepData()
        await app.flow.deleteOnPhoneOnly()
        await app.flow.retry()
        assertOpen(app)
        XCTAssertEqual(phone.data, ["old"])
        XCTAssertEqual(phone.log, [])
    }

    func test_D8_whatCouldNotBeDeletedIsTriedAgainAndNothingOpens() async {
        let app = App(phone)
        app.left = [.widget]
        await app.flow.start(removeFromHealth: false)
        XCTAssertEqual(app.flow.state, .failed([.widget]))
        let next = App(phone)
        next.left = [.notifications]
        await next.flow.retry()
        XCTAssertEqual(next.flow.state, .failed([.notifications]))
        XCTAssertFalse(next.working)
        next.left = []
        await next.flow.retry()
        assertOpen(next)
    }

    /// The phone can't say whether the mark is there: nothing opens and nothing is deleted, also when a mark can't be
    /// written for certain. Once it can say, the app goes on as the marks tell.
    func test_D8_anUnknownMarkOpensNothingAndDeletesNothing() async throws {
        let real = phone.folder, moved = real.appendingPathExtension("moved")
        let app = App(phone)
        // The folder becomes a file, so every look into it fails with an error that isn't "no such file".
        try FileManager.default.moveItem(at: real, to: moved)
        try Data("x".utf8).write(to: real)
        defer { try? FileManager.default.removeItem(at: moved) }
        await app.flow.start(removeFromHealth: false)
        XCTAssertEqual(app.flow.state, .unknown)
        XCTAssertEqual(phone.data, ["old"])
        let next = App(phone)
        XCTAssertEqual(next.flow.state, .unknown)
        await next.flow.retry()
        XCTAssertEqual(next.flow.state, .unknown)
        XCTAssertFalse(next.working)
        XCTAssertEqual(phone.log, [])

        try FileManager.default.removeItem(at: real)
        try FileManager.default.moveItem(at: moved, to: real)
        await next.flow.retry()
        XCTAssertEqual(next.flow.state, .none)
        XCTAssertTrue(next.working)
        XCTAssertEqual(phone.data, ["old"])

        // The same, with a mark there after all.
        XCTAssertTrue(DeleteAllMark(DeleteAllMark.eraseName, in: real).set())
        try FileManager.default.moveItem(at: real, to: moved)
        try Data("x".utf8).write(to: real)
        let third = App(phone)
        XCTAssertEqual(third.flow.state, .unknown)
        try FileManager.default.removeItem(at: real)
        try FileManager.default.moveItem(at: moved, to: real)
        await third.flow.retry()
        XCTAssertEqual(phone.data, [])
        assertOpen(third)
    }

    /// Both marks at once (stopped between writing the second and removing the first): the deletion goes on.
    func test_D8_theEraseMarkCountsBeforeTheHealthMark() async {
        XCTAssertTrue(DeleteAllMark(DeleteAllMark.eraseName, in: phone.folder).set())
        XCTAssertTrue(DeleteAllMark(DeleteAllMark.healthName, in: phone.folder).set())
        let app = App(phone)
        XCTAssertEqual(app.flow.state, .finishing)
        await app.flow.retry()
        XCTAssertEqual(phone.log, ["erase"])
        assertOpen(app)
    }

    func testEveryStateButNoneBlocksAndOnlyTheQuestionLeavesTheScreen() {
        XCTAssertFalse(DeleteAllState.none.blocksWork)
        XCTAssertFalse(DeleteAllState.none.hidesApp)
        XCTAssertTrue(DeleteAllState.working.blocksWork)
        XCTAssertFalse(DeleteAllState.working.hidesApp)
        for state in [DeleteAllState.unknown, .removingFromHealth, .healthLeft(.removal(HealthRemoval(removed: 0, failed: true))), .finishing, .erasing, .closeRaavu,
                      .failed([])] {
            XCTAssertTrue(state.blocksWork && state.hidesApp, "\(state)")
        }
    }

    func test_D8_theFolderStaysShutWhileTheGateIs() throws {
        let gate = DataGate()
        XCTAssertNoThrow(try gate.check())
        gate.set(shut: true)
        XCTAssertThrowsError(try gate.check())
        gate.set(shut: false)
        XCTAssertNoThrow(try gate.check())
    }
}
