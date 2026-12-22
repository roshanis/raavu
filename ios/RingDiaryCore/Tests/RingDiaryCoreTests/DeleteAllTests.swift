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
                     "morning-checkins.json", "experiments.json", "health-export.db", "later/new-file"] {
            try write("Ring/" + name)
        }
        let mark = mark()
        XCTAssertTrue(mark.set())
        XCTAssertTrue(DeleteAllData.removeFolder(root.appendingPathComponent("Ring")))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), [DeleteAllMark.eraseName])
        XCTAssertTrue(DeleteAllData.removeFolder(root.appendingPathComponent("Ring")), "already gone")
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
        for left in [DeleteAllState.HealthLeft.interrupted, .failed, .olderMayRemain, .notAllowed(sleep: true, steps: false)] {
            XCTAssertTrue(DeleteAllWording.healthBody(left).contains("Nothing in Raavu is deleted yet."), "\(left)")
        }
        XCTAssertTrue(DeleteAllWording.healthBody(.notAllowed(sleep: true, steps: false)).contains("remove sleep."))
        XCTAssertTrue(DeleteAllWording.healthBody(.notAllowed(sleep: true, steps: true)).contains("remove sleep and steps."))
        // The widget's entry outlives the app, so deleting the app is no way out.
        XCTAssertTrue(DeleteAllWording.failedBody([.widget]).contains("Deleting the app does not remove"))
        XCTAssertFalse(DeleteAllWording.failedBody([.ringData]).contains("Deleting the app"))
        XCTAssertTrue(DeleteAllWording.doneBody.contains("Home button"))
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
        var health: Set<String> = ["old"]
        var healthAllowed = true
        var log: [String] = []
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
        var left: [DeleteAllData.Left] = []
        /// A save that was already on its way when the data was closed.
        var lateWrite: (() -> Void)?
        /// Called at each step, with its name: a test stops the app here by never coming back.
        var at: ((String) async -> Void)?
        private(set) var working = false
        private(set) var flow: DeleteAllFlow!

        init(_ phone: Phone) {
            self.phone = phone
            flow = DeleteAllFlow(folder: phone.folder, work: self)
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

        func removeFromHealth() async -> DeleteAllState.HealthLeft? {
            phone.log.append("health")
            await at?("health")
            if healthFails { return .failed }
            guard phone.healthAllowed else { return .notAllowed(sleep: true, steps: false) }
            phone.health = []
            return nil
        }

        func closeData() async {
            phone.log.append("close")
            lateWrite?()   // finishes while the closing waits for it
            lateWrite = nil
            working = false
        }

        func erase() async -> [DeleteAllData.Left] {
            XCTAssertTrue(phone.has(DeleteAllMark.eraseName), "never without the mark")
            phone.log.append("erase")
            await at?("erase")
            guard left.isEmpty else { return left }
            phone.data = []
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
            phone.health = ["old"]
            let app = App(phone)
            app.lateWrite = { self.phone.data.insert("late") }
            await app.flow.start(removeFromHealth: health)
            XCTAssertEqual(app.flow.state, .closeRaavu)
            XCTAssertEqual(phone.data, [])
            XCTAssertEqual(phone.health, health ? [] : ["old"])
            app.save("new")
            XCTAssertEqual(phone.data, [], "nothing is saved until the app has started again")
            // A write that slipped through all the same is gone after the second pass.
            phone.data = ["slipped through"]
            phone.log = []
            let next = App(phone)
            XCTAssertEqual(next.flow.state, .finishing)
            XCTAssertFalse(next.working)
            await next.flow.retry()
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
        for stop in ["confirm", "health", "erase"] {
            for name in [DeleteAllMark.eraseName, DeleteAllMark.healthName] {
                try? FileManager.default.removeItem(at: phone.folder.appendingPathComponent(name))
            }
            phone.data = ["old"]
            phone.health = ["old"]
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
                XCTAssertEqual(phone.data, ["old"])
            case "health":
                // Not opened and not deleted: the person decides.
                XCTAssertEqual(next.flow.state, .healthLeft(.interrupted))
                XCTAssertFalse(next.working)
                XCTAssertEqual(phone.data, ["old"])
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

    func test_D8_healthThatDoesNotFinishKeepsTheDataUntilThePersonDecides() async {
        // Tried again, and it works.
        var app = App(phone)
        app.healthFails = true
        await app.flow.start(removeFromHealth: true)
        XCTAssertEqual(app.flow.state, .healthLeft(.failed))
        XCTAssertEqual(phone.data, ["old"])
        app.healthFails = false
        await app.flow.retry()
        XCTAssertEqual(app.flow.state, .closeRaavu)
        await App(phone).flow.retry()

        // Kept.
        phone.data = ["old"]
        phone.health = ["old"]
        phone.healthAllowed = false
        app = App(phone)
        await app.flow.start(removeFromHealth: true)
        XCTAssertEqual(app.flow.state, .healthLeft(.notAllowed(sleep: true, steps: false)))
        app.flow.keepData()
        XCTAssertEqual(phone.data, ["old"])
        XCTAssertEqual(app.flow.message, DeleteAllWording.kept)
        assertOpen(app)

        // Deleted on the phone only.
        await app.flow.start(removeFromHealth: true)
        await app.flow.deleteOnPhoneOnly()
        XCTAssertEqual(app.flow.state, .closeRaavu)
        XCTAssertEqual(phone.data, [])
        XCTAssertEqual(phone.health, ["old"])
        XCTAssertFalse(phone.has(DeleteAllMark.healthName))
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
        for state in [DeleteAllState.unknown, .removingFromHealth, .healthLeft(.failed), .finishing, .erasing, .closeRaavu,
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
