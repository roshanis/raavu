import Foundation
import RaavuEngine
import RingDiaryCore
import RingHealth
import RingKit
import RingProtocol
import RingStore
import RingSync
import RingTime
import XCTest

final class AndroidStateStoreTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("raavu-state-store-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDown() {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
        tempDir = nil
    }

    func testAtomicStateStorePersistsAllFieldsAcrossFreshReloadWithNoLeftoverTmpFiles() throws {
        let store = try AndroidStateStore(directoryURL: tempDir)
        let address = try XCTUnwrap(RingAddress(bytes: [0xAA, 0xBB, 0xCC, 0x11, 0x22, 0x33]))
        let peripheralID = UUID()
        let pin = RingPin(address: address, peripheralID: peripheralID)
        let now = Date(timeIntervalSince1970: 1_794_840_000)

        let syncLog = PhoneSyncLog(
            lastGoodSync: now,
            lastFullSync: now.addingTimeInterval(-3600),
            lastAttempt: now,
            lastAttemptFailed: false,
            heldBySystemAt: nil,
            stepsReadAt: now,
            yesterdaysStepsReadAt: now.addingTimeInterval(-7200),
            nightRereads: 2,
            nightTriedAt: now.addingTimeInterval(-1800),
            nightEndBeforeReread: now.addingTimeInterval(-10_800)
        )
        let lastSync = StoredLastSync(
            atUnixSeconds: now.timeIntervalSince1970,
            battery: 88,
            batteryAtUnixSeconds: now.timeIntervalSince1970,
            rows: 412
        )
        let prefs = RingLoggingPreferences(hrIntervalMinutes: 10, spo2Enabled: false, stressEnabled: true)

        try store.update { s in
            s.pinnedRing = pin
            s.phoneBindingTag = "tag-phone-alpha"
            s.ringName = "R09 synthetic"
            s.zoneOpen = false
            s.clockSetPin = pin
            s.clockSetLog = ["2026-11-16T07:30:00-06:00"]
            s.clockSetDay = "2026-11-16"
            s.clockSetOffsetSeconds = -21_600
            s.clockOtherRing = false
            s.batterySinceISO = "2026-11-16T07:31"
            s.syncLog = syncLog
            s.lastSync = lastSync
            s.loggingSummary = "Heart rate every 10 min · SpO2 off · Stress on · HRV on · Temperature on"
            s.loggingIsOn = true
            s.loggingUnread = false
            s.loggingPrefs = prefs
            s.wakeMinute = 420
            s.phoneHasData = true
        }

        // Verify atomic write left zero sibling .tmp files behind.
        let files = try FileManager.default.contentsOfDirectory(atPath: tempDir.path)
        XCTAssertEqual(files, [AndroidStateStore.defaultFileName])

        // Re-open with a brand-new instance from disk (simulating fresh launch).
        let reloaded = try AndroidStateStore(directoryURL: tempDir)
        XCTAssertEqual(reloaded.state, store.state)
        XCTAssertEqual(reloaded.state.pinnedRing, pin)
        XCTAssertEqual(reloaded.state.phoneBindingTag, "tag-phone-alpha")
        XCTAssertEqual(reloaded.state.ringName, "R09 synthetic")
        XCTAssertFalse(reloaded.isRingZoneOpen(for: pin, currentPhoneBindingTag: "tag-phone-alpha"))
        XCTAssertEqual(reloaded.state.clockSetLog, ["2026-11-16T07:30:00-06:00"])
        XCTAssertEqual(reloaded.state.clockSetDay, "2026-11-16")
        XCTAssertEqual(reloaded.state.clockSetOffsetSeconds, -21_600)
        XCTAssertEqual(reloaded.batterySince?.iso, "2026-11-16T07:31")
        XCTAssertEqual(reloaded.state.syncLog, syncLog)
        XCTAssertEqual(reloaded.state.lastSync, lastSync)
        XCTAssertEqual(reloaded.state.loggingPrefs, prefs)
        XCTAssertEqual(reloaded.state.loggingIsOn, true)
        XCTAssertEqual(reloaded.state.wakeMinute, 420)
        XCTAssertTrue(reloaded.state.phoneHasData)
    }

    func testResetDeviceSyncStateAndForgetRingMatchIPhoneRulesAndKeepReadingsUntouched() throws {
        // Seed a real ring.db alongside the state store to prove neither reset nor forget touches readings.
        let dbPath = tempDir.appendingPathComponent("sample-reset-check.db").path
        let seeded = SampleDatabase.seed(atPath: dbPath, throughDay: "2026-11-16")
        XCTAssertTrue(seeded.ok)
        let history = try RingHistory(path: dbPath)
        XCTAssertTrue(try history.hasReadings())
        let beforeScores = EngineBridge.dayScores(dbPath: dbPath, dayISO: "2026-11-16", timeZoneID: "America/Chicago")
        XCTAssertTrue(beforeScores.ok)

        let store = try AndroidStateStore(directoryURL: tempDir)
        let address = try XCTUnwrap(RingAddress(bytes: [0x02, 0x00, 0x00, 0x00, 0x01, 0x01]))
        let pin = RingPin(address: address, peripheralID: UUID())
        let now = Date(timeIntervalSince1970: 1_794_840_000)
        let customPrefs = RingLoggingPreferences(hrIntervalMinutes: 15, spo2Enabled: true, stressEnabled: false)

        try store.update { s in
            s.pinnedRing = pin
            s.phoneBindingTag = "tag-phone-alpha"
            s.ringName = "R09 A"
            s.zoneOpen = false
            s.clockSetPin = pin
            s.clockSetLog = ["2026-11-15T07:30:00-06:00"]
            s.clockSetDay = "2026-11-15"
            s.clockSetOffsetSeconds = -21_600
            s.clockOtherRing = false
            s.syncLog = PhoneSyncLog(lastGoodSync: now, lastFullSync: now, stepsReadAt: now)
            s.lastSync = StoredLastSync(atUnixSeconds: now.timeIntervalSince1970, battery: 91, batteryAtUnixSeconds: now.timeIntervalSince1970, rows: 50)
            s.loggingSummary = "Heart rate every 15 min · SpO2 on · Stress off · HRV on · Temperature on"
            s.loggingIsOn = true
            s.loggingUnread = true
            s.loggingPrefs = customPrefs
            s.wakeMinute = 480
            s.phoneHasData = true
        }

        let resetWall = try XCTUnwrap(WallSecond(iso: "2026-11-16T09:15:30"))
        try store.resetDeviceSyncState(wallNow: resetWall)

        let afterReset = try AndroidStateStore(directoryURL: tempDir).state
        XCTAssertEqual(afterReset.syncLog, PhoneSyncLog())
        XCTAssertNil(afterReset.lastSync)
        XCTAssertNil(afterReset.loggingSummary)
        XCTAssertNil(afterReset.loggingIsOn)
        XCTAssertFalse(afterReset.loggingUnread)
        XCTAssertTrue(afterReset.zoneOpen)
        XCTAssertNil(afterReset.clockSetPin)
        XCTAssertTrue(afterReset.clockOtherRing)
        // Provenance of earlier readings, user preferences, and ring.db must stay intact.
        XCTAssertEqual(afterReset.clockSetLog, ["2026-11-15T07:30:00-06:00"])
        XCTAssertEqual(afterReset.clockSetDay, "2026-11-15")
        XCTAssertEqual(afterReset.clockSetOffsetSeconds, -21_600)
        XCTAssertEqual(afterReset.batterySinceISO, "2026-11-16T09:16")
        XCTAssertEqual(afterReset.loggingPrefs, customPrefs)
        XCTAssertEqual(afterReset.wakeMinute, 480)
        XCTAssertEqual(afterReset.pinnedRing, pin)
        XCTAssertTrue(try history.hasReadings())
        XCTAssertEqual(
            EngineBridge.dayScores(dbPath: dbPath, dayISO: "2026-11-16", timeZoneID: "America/Chicago"),
            beforeScores
        )

        // Now forgetRing: clears pinnedRing, phoneBindingTag, ringName as well, still keeping ring.db.
        let forgetWall = try XCTUnwrap(WallSecond(iso: "2026-11-16T10:00:05"))
        try store.forgetRing(wallNow: forgetWall)
        let afterForget = try AndroidStateStore(directoryURL: tempDir).state
        XCTAssertNil(afterForget.pinnedRing)
        XCTAssertNil(afterForget.phoneBindingTag)
        XCTAssertNil(afterForget.ringName)
        XCTAssertEqual(afterForget.batterySinceISO, "2026-11-16T10:01")
        XCTAssertEqual(afterForget.clockSetLog, ["2026-11-15T07:30:00-06:00"])
        XCTAssertTrue(try history.hasReadings())
    }

    func testMovedAppDataToAnotherPhoneRefusesToConnectAndOpensZone() throws {
        let store = try AndroidStateStore(directoryURL: tempDir)
        let address = try XCTUnwrap(RingAddress(bytes: [0x12, 0x34, 0x56, 0x78, 0x9A, 0xBC]))
        let uuidOnPhoneA = UUID()
        let uuidOnPhoneB = UUID()
        let pinOnPhoneA = RingPin(address: address, peripheralID: uuidOnPhoneA)

        try store.update { s in
            s.pinnedRing = pinOnPhoneA
            s.phoneBindingTag = "phone-a-keystore-tag"
            s.ringName = "R09 mine"
            s.zoneOpen = false
            s.clockSetPin = pinOnPhoneA
            s.clockSetDay = "2026-11-16"
            s.clockSetOffsetSeconds = -21_600
        }

        // On Phone A, the pin matches and the ring zone is closed.
        XCTAssertTrue(store.isPinnedRingBoundToCurrentPhone("phone-a-keystore-tag"))
        XCTAssertFalse(store.isRingZoneOpen(for: pinOnPhoneA, currentPhoneBindingTag: "phone-a-keystore-tag"))
        let effectiveA = try XCTUnwrap(store.effectivePin(currentPhoneBindingTag: "phone-a-keystore-tag"))
        XCTAssertEqual(effectiveA.sighting(address: address, peripheralID: uuidOnPhoneA), .pinned)

        // State file copied to Phone B (different AndroidKeyStore key -> different tag & derived UUID).
        let reloadedOnPhoneB = try AndroidStateStore(directoryURL: tempDir)
        XCTAssertFalse(reloadedOnPhoneB.isPinnedRingBoundToCurrentPhone("phone-b-keystore-tag"))
        XCTAssertTrue(reloadedOnPhoneB.isRingZoneOpen(for: pinOnPhoneA, currentPhoneBindingTag: "phone-b-keystore-tag"))

        let effectiveB = try XCTUnwrap(reloadedOnPhoneB.effectivePin(currentPhoneBindingTag: "phone-b-keystore-tag"))
        XCTAssertNil(effectiveB.peripheralID)
        XCTAssertEqual(effectiveB.address, address)

        // Advertising sighting of the same physical ring on Phone B -> .lookalike (never .pinned).
        XCTAssertEqual(effectiveB.sighting(address: address, peripheralID: uuidOnPhoneB), .lookalike)
        // Even if the UUID somehow collided, stripping peripheralID still produces .lookalike.
        XCTAssertEqual(effectiveB.sighting(address: address, peripheralID: uuidOnPhoneA), .lookalike)

        // Bonded/connected ring on Phone B must NEVER classify as .pinned.
        let holdOnB = SystemHold.classify(
            pinID: effectiveB.peripheralID,
            held: [HeldPeripheral(id: uuidOnPhoneB, name: "R09 mine")]
        )
        XCTAssertEqual(holdOnB, .anotherRing)

        // Picking the ring again in Choose my ring requires explicit confirmation.
        let candidateOnB = RingCandidate(peripheralID: uuidOnPhoneB, address: address, name: "R09 mine", rssi: -45)
        XCTAssertTrue(RingPin.needsConfirmation(candidateOnB, current: effectiveB))

        // Paired-only pin (no address) copied to Phone B must also refuse to match.
        try store.update { s in
            s.pinnedRing = RingPin(address: nil, peripheralID: uuidOnPhoneA)
            s.phoneBindingTag = "phone-a-keystore-tag"
        }
        let pairedEffectiveB = try XCTUnwrap(store.effectivePin(currentPhoneBindingTag: "phone-b-keystore-tag"))
        XCTAssertNotEqual(pairedEffectiveB.peripheralID, uuidOnPhoneA)
        XCTAssertNotEqual(pairedEffectiveB.peripheralID, uuidOnPhoneB)
        XCTAssertEqual(
            SystemHold.classify(pinID: pairedEffectiveB.peripheralID, held: [HeldPeripheral(id: uuidOnPhoneB, name: "R09 mine")]),
            .anotherRing
        )

        // Transiently unavailable keystore (nil binding tag) also reports unbound & open zone.
        XCTAssertFalse(store.isPinnedRingBoundToCurrentPhone(nil))
        XCTAssertTrue(store.isRingZoneOpen(for: pinOnPhoneA, currentPhoneBindingTag: nil))
    }

    func testClockWriteSequenceUpdatesMemoryAndRevertsOnLateRejection() throws {
        let store = try AndroidStateStore(directoryURL: tempDir)
        let address = try XCTUnwrap(RingAddress(bytes: [0x02, 0x00, 0x00, 0x00, 0x02, 0x01]))
        let pin = RingPin(address: address, peripheralID: UUID())
        let tag = "phone-a-tag"
        try store.savePinnedRing(pin, phoneBindingTag: tag, ringName: "R09")

        let wall1 = try XCTUnwrap(WallSecond(iso: "2026-11-16T07:30:00"))
        let before1 = store.clockMemory(for: pin, currentPhoneBindingTag: tag)
        XCTAssertTrue(before1.zoneOpen)

        // 1. Sending opens zone on disk immediately.
        try store.recordClockWrite(
            ClockWrite(wall: wall1, offsetSeconds: -21_600, outcome: .sending),
            before: before1,
            pin: pin,
            currentPhoneBindingTag: tag
        )
        XCTAssertTrue(store.isRingZoneOpen(for: pin, currentPhoneBindingTag: tag))

        // 2. Acknowledged closes zone and records day, offset, and ClockSetLog entry.
        try store.recordClockWrite(
            ClockWrite(wall: wall1, offsetSeconds: -21_600, outcome: .acknowledged),
            before: before1,
            pin: pin,
            currentPhoneBindingTag: tag
        )
        let afterAck = try AndroidStateStore(directoryURL: tempDir)
        XCTAssertFalse(afterAck.isRingZoneOpen(for: pin, currentPhoneBindingTag: tag))
        XCTAssertEqual(afterAck.state.clockSetDay, "2026-11-16")
        XCTAssertEqual(afterAck.state.clockSetOffsetSeconds, -21_600)
        XCTAssertEqual(afterAck.state.clockSetLog.count, 1)

        // 3. Same day and offset -> clock not due; changed offset -> clock due.
        let chicagoZone = try XCTUnwrap(TimeZone(secondsFromGMT: -21_600))
        let kolkataZone = try XCTUnwrap(TimeZone(secondsFromGMT: 19_800))
        let instant = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-11-16T15:00:00Z"))
        XCTAssertFalse(afterAck.clockDue(now: instant, timeZone: chicagoZone, pin: pin, currentPhoneBindingTag: tag))
        XCTAssertTrue(afterAck.clockDue(now: instant, timeZone: kolkataZone, pin: pin, currentPhoneBindingTag: tag))

        // 4. Late rejection restores prior log/day/offset and leaves zone open.
        let before2 = afterAck.clockMemory(for: pin, currentPhoneBindingTag: tag)
        let wall2 = try XCTUnwrap(WallSecond(iso: "2026-11-17T08:00:00"))
        try afterAck.recordClockWrite(
            ClockWrite(wall: wall2, offsetSeconds: 19_800, outcome: .silent),
            before: before2,
            pin: pin,
            currentPhoneBindingTag: tag
        )
        XCTAssertEqual(afterAck.state.clockSetDay, "2026-11-17")
        XCTAssertTrue(afterAck.isRingZoneOpen(for: pin, currentPhoneBindingTag: tag))

        try afterAck.recordClockWrite(
            ClockWrite(wall: wall2, offsetSeconds: 19_800, outcome: .rejectedLate),
            before: before2,
            pin: pin,
            currentPhoneBindingTag: tag
        )
        XCTAssertEqual(afterAck.state.clockSetDay, "2026-11-16")
        XCTAssertEqual(afterAck.state.clockSetOffsetSeconds, -21_600)
        XCTAssertEqual(afterAck.state.clockSetLog.count, 1)
        XCTAssertTrue(afterAck.isRingZoneOpen(for: pin, currentPhoneBindingTag: tag))
    }

    func testCorruptAndNewerVersionStateFilesRefuseWithoutOverwriting() throws {
        let target = tempDir.appendingPathComponent(AndroidStateStore.defaultFileName)

        // 1. Corrupt JSON fails with .corrupt and leaves file bytes untouched.
        let corruptBytes = Data("{not valid json".utf8)
        try corruptBytes.write(to: target)
        XCTAssertThrowsError(try AndroidStateStore(directoryURL: tempDir)) { error in
            guard case AndroidStateStoreError.corrupt = error else {
                XCTFail("Expected .corrupt, got \(error)")
                return
            }
        }
        XCTAssertEqual(try Data(contentsOf: target), corruptBytes)

        // 2. Newer schema version fails with .newerVersion and leaves file bytes untouched.
        let newerBytes = Data(#"{"schemaVersion":99}"#.utf8)
        try newerBytes.write(to: target)
        XCTAssertThrowsError(try AndroidStateStore(directoryURL: tempDir)) { error in
            XCTAssertEqual(error as? AndroidStateStoreError, .newerVersion(99))
        }
        XCTAssertEqual(try Data(contentsOf: target), newerBytes)
    }

    func testForwardCompatibleDecodeAppliesDefaultsForMissingFieldsAndRejectsWrongTypes() throws {
        let target = tempDir.appendingPathComponent(AndroidStateStore.defaultFileName)

        // Minimal state file missing nearly all fields (as from an earlier release) must load with defaults.
        try Data(#"{"schemaVersion":1,"ringName":"R09 older"}"#.utf8).write(to: target)
        let loaded = try AndroidStateStore(directoryURL: tempDir)
        let defaults = AndroidSyncState()
        XCTAssertEqual(loaded.state.schemaVersion, 1)
        XCTAssertEqual(loaded.state.ringName, "R09 older")
        XCTAssertEqual(loaded.state.zoneOpen, defaults.zoneOpen)
        XCTAssertEqual(loaded.state.clockSetLog, [])
        XCTAssertEqual(loaded.state.syncLog, PhoneSyncLog())
        XCTAssertEqual(loaded.state.loggingPrefs, .standard)
        XCTAssertEqual(loaded.state.wakeMinute, defaults.wakeMinute)
        XCTAssertFalse(loaded.state.phoneHasData)
        // A name stored with the maker's in front (before 0.7.6) shows without it.
        try Data(#"{"schemaVersion":1,"ringName":"COLMI Ring 2"}"#.utf8).write(to: target)
        XCTAssertEqual(try AndroidStateStore(directoryURL: tempDir).state.ringName, "Ring 2")

        // Empty JSON object also decodes to full defaults.
        try Data("{}".utf8).write(to: target)
        let emptyObj = try AndroidStateStore(directoryURL: tempDir)
        XCTAssertEqual(emptyObj.state, defaults)

        // Wrong field type must still fail loudly as .corrupt.
        try Data(#"{"schemaVersion":1,"zoneOpen":"not-a-bool"}"#.utf8).write(to: target)
        XCTAssertThrowsError(try AndroidStateStore(directoryURL: tempDir)) { error in
            guard case AndroidStateStoreError.corrupt = error else {
                XCTFail("Expected .corrupt for invalid type, got \(error)")
                return
            }
        }
    }

    func testCommitReachedRingAtomicallyCommitsResetAndPinOrLeavesOldStateUntouchedOnFailure() throws {
        let store = try AndroidStateStore(directoryURL: tempDir)
        let addrA = try XCTUnwrap(RingAddress(bytes: [0x02, 0x00, 0x00, 0x00, 0x0A, 0x01]))
        let addrB = try XCTUnwrap(RingAddress(bytes: [0x02, 0x00, 0x00, 0x00, 0x0B, 0x02]))
        let pinA = RingPin(address: addrA, peripheralID: UUID())
        let pinB = RingPin(address: addrB, peripheralID: UUID())
        let now = Date(timeIntervalSince1970: 1_794_840_000)
        try store.update { s in
            s.pinnedRing = pinA
            s.phoneBindingTag = "tag-phone-a"
            s.ringName = "R09 A"
            s.zoneOpen = false
            s.clockSetPin = pinA
            s.lastSync = StoredLastSync(atUnixSeconds: now.timeIntervalSince1970, battery: 90, batteryAtUnixSeconds: now.timeIntervalSince1970, rows: 100)
            s.loggingIsOn = true
            s.loggingSummary = "Heart rate every 5 min"
        }

        // Make storage directory read-only so atomic temp-file creation fails.
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: tempDir.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: tempDir.path) }

        let wall = try XCTUnwrap(WallSecond(iso: "2026-11-16T09:15:30"))
        XCTAssertThrowsError(
            try store.commitReachedRing(
                pinB,
                phoneBindingTag: "tag-phone-a",
                ringName: "R09 B",
                switchedRing: true,
                wallNow: wall
            )
        )
        // Neither reset nor new pin may have taken effect on failure!
        XCTAssertEqual(store.state.pinnedRing, pinA)
        XCTAssertEqual(store.state.ringName, "R09 A")
        XCTAssertNotNil(store.state.lastSync)
        XCTAssertFalse(store.state.zoneOpen)

        // Restore write permission -> single atomic step resets old ring state AND saves pinB together.
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: tempDir.path)
        try store.commitReachedRing(
            pinB,
            phoneBindingTag: "tag-phone-a",
            ringName: "R09 B",
            switchedRing: true,
            wallNow: wall
        )
        let reloaded = try AndroidStateStore(directoryURL: tempDir).state
        XCTAssertEqual(reloaded.pinnedRing, pinB)
        XCTAssertEqual(reloaded.ringName, "R09 B")
        XCTAssertNil(reloaded.lastSync)
        XCTAssertNil(reloaded.loggingIsOn)
        XCTAssertTrue(reloaded.zoneOpen)
        XCTAssertTrue(reloaded.clockOtherRing)
        XCTAssertEqual(reloaded.batterySinceISO, "2026-11-16T09:16")
    }

    func testSavePinnedRingAndCommitReachedRingRefuseMissingOrMismatchedPhoneBindingTag() throws {
        let store = try AndroidStateStore(directoryURL: tempDir)
        let id = UUID()
        let initialPin = RingPin(address: nil, peripheralID: id)
        let learnedAddr = try XCTUnwrap(RingAddress(bytes: [0x02, 0x11, 0x22, 0x33, 0x44, 0x55]))
        let learnedPin = RingPin(address: learnedAddr, peripheralID: id)

        try store.savePinnedRing(initialPin, phoneBindingTag: "tag-phone-a", ringName: "R09 A")

        // Saving a non-nil pin with nil or empty binding tag must fail and leave disk untouched.
        XCTAssertThrowsError(try store.savePinnedRing(learnedPin, phoneBindingTag: nil)) { err in
            XCTAssertEqual(err as? AndroidStateStoreError, .missingPhoneBindingTag)
        }
        XCTAssertThrowsError(try store.savePinnedRing(learnedPin, phoneBindingTag: "")) { err in
            XCTAssertEqual(err as? AndroidStateStoreError, .missingPhoneBindingTag)
        }
        let wall = try XCTUnwrap(WallSecond(iso: "2026-11-16T09:15:30"))
        XCTAssertThrowsError(
            try store.commitReachedRing(learnedPin, phoneBindingTag: "", ringName: "R09 A", switchedRing: false, wallNow: wall)
        ) { err in
            XCTAssertEqual(err as? AndroidStateStoreError, .missingPhoneBindingTag)
        }

        // CheckedRingPinStore refuses nil tag, mismatched tag, and unwritable directory.
        final class TagBox: @unchecked Sendable {
            private let lock = NSLock()
            private var tag: String?
            init(_ tag: String?) { self.tag = tag }
            func get() -> String? { lock.withLock { tag } }
            func set(_ next: String?) { lock.withLock { tag = next } }
        }
        let tagBox = TagBox(nil)
        let checked = store.makePinStore { tagBox.get() }

        XCTAssertThrowsError(try checked.saveChecked(learnedPin)) { err in
            XCTAssertEqual(err as? AndroidStateStoreError, .missingPhoneBindingTag)
        }
        // Even plain RingPinStore.save must never write a pin with a nil tag!
        checked.save(learnedPin)
        var reloaded = try AndroidStateStore(directoryURL: tempDir).state
        XCTAssertEqual(reloaded.pinnedRing, initialPin)
        XCTAssertEqual(reloaded.phoneBindingTag, "tag-phone-a")

        // Different phone binding tag must throw .bindingTagMismatch and not overwrite.
        tagBox.set("tag-phone-b")
        XCTAssertThrowsError(try checked.saveChecked(learnedPin)) { err in
            XCTAssertEqual(err as? AndroidStateStoreError, .bindingTagMismatch)
        }
        reloaded = try AndroidStateStore(directoryURL: tempDir).state
        XCTAssertEqual(reloaded.pinnedRing, initialPin)
        XCTAssertEqual(reloaded.phoneBindingTag, "tag-phone-a")

        // Matching tag succeeds and updates the pin atomically.
        tagBox.set("tag-phone-a")
        try checked.saveChecked(learnedPin)
        reloaded = try AndroidStateStore(directoryURL: tempDir).state
        XCTAssertEqual(reloaded.pinnedRing, learnedPin)
        XCTAssertEqual(reloaded.phoneBindingTag, "tag-phone-a")
    }
}
