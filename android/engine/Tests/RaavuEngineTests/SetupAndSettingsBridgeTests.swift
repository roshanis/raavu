import Foundation
import XCTest
import RingDiaryCore
import RingHealth
import RingKit
import RingScores
import RingStore
import RingSync
import RingTime
@testable import RaavuEngine
@testable import RaavuEngineJNI

final class SetupAndSettingsBridgeTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("raavu-4a-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        AndroidSyncRuntime.resetForTests()
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
        try super.tearDownWithError()
    }

    private func unixSeconds(
        year: Int, month: Int, day: Int, hour: Int, minute: Int, timeZoneID: String
    ) throws -> Int64 {
        let tz = try XCTUnwrap(EngineBridge.resolveTimeZone(timeZoneID))
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = tz
        let date = try XCTUnwrap(cal.date(from: DateComponents(
            year: year, month: month, day: day, hour: hour, minute: minute
        )))
        return Int64(date.timeIntervalSince1970)
    }

    private final class DummyIdleRadio: AndroidRadioTransport, @unchecked Sendable {
        func queryState() -> RadioStateSnapshot {
            RadioStateSnapshot(
                bluetoothSupported: true,
                bluetoothOn: true,
                scanPermissionGranted: true,
                connectPermissionGranted: true,
                phoneBindingTag: "test-4a-binding-tag",
                heldDevices: []
            )
        }
        func startScan(scanID: Int64) -> String? { nil }
        func stopScan(scanID: Int64) {}
        func connect(connGen: Int64, peripheralID: UUID, timeoutMs: Int64) -> String? { nil }
        func discover(connGen: Int64, timeoutMs: Int64) -> String? { nil }
        func write(connGen: Int64, opID: Int64, characteristicUUID: String, writeKind: WriteKind, bytes: [UInt8], timeoutMs: Int64) -> String? { nil }
        func disconnect(connGen: Int64) {}
    }

    // MARK: - 1. AndroidSettingsStore persistence, migration, damaged backup, unreadable & newerVersion refusal

    func testSettingsStorePersistenceMigrationAndCorruptUnreadableSafety() throws {
        // Legacy wakeMinute in AndroidStateStore migrates in memory when raavu-settings.json is absent.
        let stateStore = try AndroidStateStore(storageDir: tempDir.path)
        try stateStore.update { $0.wakeMinute = 6 * 60 + 45 }

        let migratedState = AndroidSettingsStore.read(storageDir: tempDir.path)
        XCTAssertEqual(migratedState.effectiveSettings.wakeMinute, 6 * 60 + 45)
        XCTAssertNil(migratedState.problemCode)
        XCTAssertTrue(migratedState.canSave)

        // Update persists atomically and reloads identically.
        let saved = try AndroidSettingsStore.update(storageDir: tempDir.path) { s in
            s.ownSleepNeedMinutes = 8 * 60 + 15
            s.pickedUnits = UnitSystem.imperial.rawValue
            s.look = AmbientLook.Look.plain.rawValue
            s.compactDashboard = true
            s.foldCards = false
            s.sameOrderAllDay = true
            s.hideStress = true
            s.hideCalories = true
            s.privacyMode = true
            s.setupStep = FirstSetup.Step.tour.rawValue
            s.tourPage = 2
        }
        XCTAssertEqual(saved.ownSleepNeedMinutes, 8 * 60 + 15)
        let reloaded = AndroidSettingsStore.read(storageDir: tempDir.path)
        XCTAssertEqual(reloaded, .loaded(saved))

        // Unparseable damaged file: untouched on read, fails closed to privacyMode=true, refuses
        // silent overwrite on normal update, and recovers via explicit resetPreservingOld.
        let settingsURL = try AndroidSettingsStore.fileURL(in: tempDir.path)
        let corruptBytes = Data("{not valid json".utf8)
        try corruptBytes.write(to: settingsURL)

        let damagedState = AndroidSettingsStore.read(storageDir: tempDir.path)
        XCTAssertEqual(damagedState.problemCode, "damaged")
        XCTAssertNotNil(damagedState.problemMessage)
        XCTAssertFalse(damagedState.canSave)
        XCTAssertTrue(damagedState.effectiveSettings.privacyMode)
        XCTAssertEqual(try Data(contentsOf: settingsURL), corruptBytes, "Read must never overwrite a damaged file")
        XCTAssertFalse(FileManager.default.fileExists(atPath: AndroidSettingsStore.damagedCopyURL(for: settingsURL, number: 1).path))
        XCTAssertThrowsError(try AndroidSettingsStore.update(storageDir: tempDir.path) { $0.compactDashboard = true })
        XCTAssertEqual(try Data(contentsOf: settingsURL), corruptBytes, "Normal update must refuse unparseable damaged file")

        // Partially damaged schema-1 file ("look":"oops"): keeps other valid fields and copies to .damaged on save.
        let partialBytes = Data(#"{"kind":"raavu-android-settings","schema":1,"privacyMode":false,"hideStress":true,"look":"oops"}"#.utf8)
        try partialBytes.write(to: settingsURL)
        let partialState = AndroidSettingsStore.read(storageDir: tempDir.path)
        XCTAssertEqual(partialState.problemCode, "damaged")
        XCTAssertTrue(partialState.canSave)
        XCTAssertTrue(partialState.effectiveSettings.hideStress)
        _ = try AndroidSettingsStore.update(storageDir: tempDir.path) { $0.compactDashboard = true }
        let damagedCopy = AndroidSettingsStore.damagedCopyURL(for: settingsURL, number: 1)
        XCTAssertEqual(try Data(contentsOf: damagedCopy), partialBytes, "Explicit save must preserve partially damaged copy first")
        let afterPartialSave = AndroidSettingsStore.read(storageDir: tempDir.path).effectiveSettings
        XCTAssertTrue(afterPartialSave.compactDashboard)
        XCTAssertTrue(afterPartialSave.hideStress, "Valid fields from partially damaged file must survive save")

        // Newer schema version: never overwritten and refuses saves.
        let newerBytes = Data(#"{"kind":"raavu-android-settings","schema":99,"privacyMode":true}"#.utf8)
        try newerBytes.write(to: settingsURL)
        let newerState = AndroidSettingsStore.read(storageDir: tempDir.path)
        XCTAssertEqual(newerState.problemCode, "newer_version")
        XCTAssertFalse(newerState.canSave)
        XCTAssertThrowsError(try AndroidSettingsStore.update(storageDir: tempDir.path) { $0.compactDashboard = false })
        XCTAssertEqual(try Data(contentsOf: settingsURL), newerBytes, "Newer-version settings must never be overwritten")

        // Unreadable (directory in place of file): never overwritten and refuses saves.
        let unreadableDir = tempDir.appendingPathComponent("unreadable-case", isDirectory: true)
        try FileManager.default.createDirectory(at: unreadableDir, withIntermediateDirectories: true)
        let dirAsFile = try AndroidSettingsStore.fileURL(in: unreadableDir.path)
        try FileManager.default.createDirectory(at: dirAsFile, withIntermediateDirectories: true)
        let unreadableState = AndroidSettingsStore.read(storageDir: unreadableDir.path)
        XCTAssertEqual(unreadableState.problemCode, "unreadable")
        XCTAssertFalse(unreadableState.canSave)
        XCTAssertThrowsError(try AndroidSettingsStore.update(storageDir: unreadableDir.path) { $0.compactDashboard = true })
    }

    // MARK: - 2. AndroidFeatureTour omits every unimplemented 0.7.5 feature and tracks seen/unseen

    func testAndroidFeatureTourMatchesOnlyShippedAndroid075Features() throws {
        XCTAssertEqual(AndroidFeatureTour.pages.count, 4)
        XCTAssertGreaterThanOrEqual(AndroidFeatureTour.all.count, 9)

        let forbiddenIds: Set<String> = [
            "check-in", "dreams", "tags", "experiments", "ask", "starlings", "fly-again",
            "widget", "reminders", "watch-workouts", "health", "files", "ring-help",
        ]
        for id in forbiddenIds {
            XCTAssertFalse(AndroidFeatureTour.all.contains { $0.id == id }, "Tour must omit '\(id)'")
            XCTAssertFalse(AndroidFeatureTour.unseen(seen: nil).contains { $0.id == id }, "News must omit '\(id)'")
        }

        let forbiddenTerms = [
            "check-in", "Morning check-in", "Daily tags", "Experiments", "Ask Raavu",
            "Widgets", "Home Screen", "Lock Screen", "Reminders", "Dream diary", "dream",
            "Starlings", "starling", "Fly again", "fireflies", "firefly", "Low Power Mode",
            "butterflies", "butterfly",
            "Apple Watch", "watch workouts", "sparkle", "sparkles",
            "Apple Health", "App lock", "Face ID", "Touch ID", "doctor",
            "All your days", "Ring nearby", "Setup check",
            "iPhone", "iOS", "iCloud", "Files app", "Control Center"
        ]
        XCTAssertTrue(AndroidFeatureTour.all.contains { $0.id == "backups" })
        for page in AndroidFeatureTour.pages {
            for item in page.features {
                let combined = [page.title, item.title, item.line, item.place, item.symbol].joined(separator: " ")
                for term in forbiddenTerms {
                    let pattern = "\\b" + NSRegularExpression.escapedPattern(for: term) + "\\b"
                    let matches = combined.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
                    XCTAssertFalse(
                        matches,
                        "AndroidFeatureTour entry '\(item.id)' must not mention omitted/iOS term '\(term)': \(combined)"
                    )
                }
            }
        }

        // Also check the full serialized settings snapshot (tour + "New in Raavu" news for an upgrading user).
        let snap = try XCTUnwrap(AndroidSettingsBuilder.buildSnapshot(
            storageDir: tempDir.path,
            appVersion: "0.7.5",
            buildNumber: "1",
            use24HourClock: false,
            phoneUseImperial: false
        ).data)
        let snapJSON = String(decoding: try JSONEncoder().encode(snap), as: UTF8.self)
        for term in [
            "starling", "Fly again", "fly-again", "firefl", "Low Power Mode", "0.7.4",
            "butterfl", "Apple Watch", "watch workout", "Dream diary", "sparkle"
        ] {
            XCTAssertFalse(
                snapJSON.localizedCaseInsensitiveContains(term),
                "Settings snapshot (tour + news) must not contain '\(term)'"
            )
        }
        // ReleaseNotes.current is the iPhone 0.7.4 release; none of its lines may appear in Android's
        // About/Settings snapshot or "New in Raavu" news for Android 0.7.5.
        XCTAssertNil(ReleaseNotes.shown(appVersion: "0.7.5"))
        for change in ReleaseNotes.current.changes {
            XCTAssertFalse(
                snapJSON.contains(change),
                "Android 0.7.5 settings/news must never show iPhone 0.7.4 release note: \(change)"
            )
        }

        // Unseen / noted tracking: an existing user upgrading from pre-4a (seen == nil) sees
        // the 4 new 0.7.5 features once, and noting them clears unseen completely.
        XCTAssertEqual(
            AndroidFeatureTour.unseen(seen: nil).map(\.id),
            ["sleep-times", "sleep-need", "day-order", "privacy"]
        )
        let noted = AndroidFeatureTour.noted(seen: nil)
        XCTAssertEqual(Set(noted), Set(AndroidFeatureTour.all.map(\.id)))
        XCTAssertTrue(AndroidFeatureTour.unseen(seen: noted).isEmpty)

        // Synthetic future feature with `since: "0.8.0"` surfaces in unseen until noted.
        let futureFeature = Feature(
            id: "future-test", title: "Future item", line: "Coming soon.", place: "Today", symbol: "star", since: "0.8.0"
        )
        let unseen = AndroidFeatureTour.unseen(seen: noted, in: AndroidFeatureTour.all + [futureFeature])
        XCTAssertEqual(unseen.map(\.id), ["future-test"])
    }

    // MARK: - 3. FirstSetup state machine, mid-setup & mid-tour persistence, existing-user skip

    func testFirstSetupStateTransitionsPersistenceAndExistingUserSkip() throws {
        // Fresh install: FirstSetup.isShown == true at Question (step == nil).
        let fresh = try XCTUnwrap(AndroidSettingsBuilder.buildSnapshot(
            storageDir: tempDir.path,
            appVersion: "0.7.5",
            buildNumber: "1",
            use24HourClock: false,
            phoneUseImperial: true
        ).data)
        XCTAssertTrue(fresh.setup.isShown)
        XCTAssertNil(fresh.setup.step)
        XCTAssertEqual(fresh.about.versionText, "0.7.5 (1)")
        XCTAssertEqual(fresh.effectiveUnits, "imperial")

        // Tap "Not yet, show me the app" -> example morning; persists across reload.
        func sendPatch(_ patch: SettingsUpdatePatch) throws -> SettingsSnapshotPayload {
            let data = try JSONEncoder().encode(patch)
            let json = String(decoding: data, as: UTF8.self)
            return try XCTUnwrap(AndroidSettingsBuilder.applyUpdate(storageDir: tempDir.path, patchJSON: json).data)
        }

        let onExample = try sendPatch(SettingsUpdatePatch(action: "show_example"))
        XCTAssertTrue(onExample.setup.isShown)
        XCTAssertEqual(onExample.setup.step, "example")
        XCTAssertEqual(onExample.exampleMorning.readiness, 86)
        XCTAssertEqual(onExample.exampleMorning.sleep, 78)
        XCTAssertEqual(onExample.exampleMorning.activity, 9)

        // Continue to tour -> turn to page 2 -> restart -> resumes on page 2.
        let onTour0 = try sendPatch(SettingsUpdatePatch(action: "leave_setup"))
        XCTAssertTrue(onTour0.setup.isShown)
        XCTAssertEqual(onTour0.setup.step, "tour")
        XCTAssertEqual(onTour0.tour.currentPage, 0)

        let onTour2 = try sendPatch(SettingsUpdatePatch(action: "turn_tour", tourPage: 2))
        XCTAssertEqual(onTour2.tour.currentPage, 2)
        XCTAssertEqual(onTour2.tour.positionLabel, "3 of 4")

        // Reload fresh snapshot: still on tour page 2.
        let reloadedMidTour = try XCTUnwrap(AndroidSettingsBuilder.buildSnapshot(
            storageDir: tempDir.path, appVersion: "0.7.5", buildNumber: "1",
            use24HourClock: true, phoneUseImperial: false
        ).data)
        XCTAssertTrue(reloadedMidTour.setup.isShown)
        XCTAssertEqual(reloadedMidTour.setup.step, "tour")
        XCTAssertEqual(reloadedMidTour.tour.currentPage, 2)

        // Finish setup -> records seenFeatures BEFORE clearing setupStep so "New in Raavu" never follows.
        let finished = try sendPatch(SettingsUpdatePatch(action: "finish_setup"))
        XCTAssertFalse(finished.setup.isShown)
        XCTAssertNil(finished.setup.step)
        XCTAssertTrue(finished.tourSeen)
        XCTAssertTrue(finished.tour.unseenFeatures.isEmpty)

        // Existing user (has pinned ring, no raavu-settings.json): skips setup immediately.
        let existingDir = tempDir.appendingPathComponent("existing-user", isDirectory: true)
        try FileManager.default.createDirectory(at: existingDir, withIntermediateDirectories: true)
        let st = try AndroidStateStore(storageDir: existingDir.path)
        try st.savePinnedRing(RingPin(address: nil, peripheralID: UUID()), phoneBindingTag: "tag-1", ringName: "R09 Saved")
        let existingSnap = try XCTUnwrap(AndroidSettingsBuilder.buildSnapshot(
            storageDir: existingDir.path, appVersion: "0.7.5", buildNumber: "1",
            use24HourClock: true, phoneUseImperial: false
        ).data)
        XCTAssertFalse(existingSnap.setup.isShown, "Existing user with saved ring must skip first setup")
    }

    // MARK: - 4. Display settings & Privacy mode on Today & Trends

    func testDisplaySettingsAndPrivacyModeAffectTodayAndTrends() throws {
        #if DEBUG
        let dbPath = tempDir.appendingPathComponent("sample-display-settings.db").path
        XCTAssertTrue(SampleDatabase.seed(atPath: dbPath, throughDay: "2026-11-16").ok)
        let morningSec = try unixSeconds(year: 2026, month: 11, day: 16, hour: 9, minute: 0, timeZoneID: "America/Chicago")

        // Baseline (defaults: metric, Ambient, foldCards=true, sameOrderAllDay=false, hideStress=false, hideCalories=false).
        let baselineToday = try XCTUnwrap(TodayPageBuilder.build(
            storageDir: tempDir.path, dbPath: dbPath, dayISO: "", timeZoneID: "America/Chicago",
            nowUnixSeconds: morningSec, momentNowUnixSeconds: morningSec,
            use24HourClock: true, useImperialUnits: false, alwaysOpen: false, isSampleData: true
        ).data)
        XCTAssertNotNil(baselineToday.hero?.ambientMood)
        XCTAssertNotNil(baselineToday.momentGlow)
        XCTAssertEqual(baselineToday.moment, "morning")
        XCTAssertFalse(baselineToday.compactDashboard)
        XCTAssertTrue(baselineToday.vitals?.rows.contains(where: { $0.kind == "stress" }) == true)
        XCTAssertTrue(baselineToday.activity?.detailsLine?.contains("kcal") == true)
        XCTAssertTrue(baselineToday.activity?.detailsLine?.contains("km") == true)

        // Apply Display settings: Imperial, Plain, Compact, foldCards=false, sameOrderAllDay=true, hideStress=true, hideCalories=true.
        try AndroidSettingsStore.update(storageDir: tempDir.path) { s in
            s.pickedUnits = UnitSystem.imperial.rawValue
            s.look = AmbientLook.Look.plain.rawValue
            s.compactDashboard = true
            s.foldCards = false
            s.sameOrderAllDay = true
            s.hideStress = true
            s.hideCalories = true
            s.ownSleepNeedMinutes = 9 * 60
            s.wakeMinute = 6 * 60 + 30
        }

        let styledToday = try XCTUnwrap(TodayPageBuilder.build(
            storageDir: tempDir.path, dbPath: dbPath, dayISO: "", timeZoneID: "America/Chicago",
            nowUnixSeconds: morningSec, momentNowUnixSeconds: morningSec,
            use24HourClock: true, useImperialUnits: false, alwaysOpen: false, isSampleData: true
        ).data)
        XCTAssertNil(styledToday.hero?.ambientMood, "Plain look must omit ambientMood")
        XCTAssertNil(styledToday.momentGlow, "Plain look must omit momentGlow")
        XCTAssertNil(styledToday.moment, "Same order all day must set moment = nil")
        XCTAssertTrue(styledToday.compactDashboard)
        XCTAssertTrue(styledToday.slots.allSatisfy { $0.isOpen && !$0.foldable }, "foldCards=false must keep all cards open")
        XCTAssertFalse(styledToday.vitals?.rows.contains(where: { $0.kind == "stress" }) == true, "hideStress hides stress in Vitals")
        XCTAssertFalse(styledToday.throughTheDay?.series.contains(where: { $0.title == "Stress" }) == true, "hideStress hides Stress chart")
        XCTAssertTrue(styledToday.activity?.detailsLine?.contains("mi") == true, "Imperial units must override metric phone default")
        XCTAssertFalse(styledToday.activity?.detailsLine?.contains("kcal") == true, "hideCalories must omit kcal estimate")
        XCTAssertTrue(styledToday.lastNight?.sleepBalance?.debtCaption.contains("9\u{00A0}h") == true ||
                      styledToday.lastNight?.sleepBalance?.debtCaption.contains("9 h") == true,
                      "ownSleepNeed=9h must flow into Sleep debt caption: \(styledToday.lastNight?.sleepBalance?.debtCaption ?? "")")

        let styledTrends = try XCTUnwrap(TrendsPageBuilder.build(
            storageDir: tempDir.path, dbPath: dbPath, rangeDays: 7, timeZoneID: "America/Chicago",
            nowUnixSeconds: morningSec, use24HourClock: true, useImperialUnits: false, isSampleData: true
        ).data)
        XCTAssertNil(styledTrends.stress, "hideStress must omit Stress trend chart")
        XCTAssertEqual(styledTrends.stressAndStepsTitle, "Steps", "hideStress must title card 'Steps'")

        // Turn Privacy mode ON -> both Today and Trends omit every reading, chart, explainer, and moment.
        try AndroidSettingsStore.update(storageDir: tempDir.path) { $0.privacyMode = true }

        let privateToday = try XCTUnwrap(TodayPageBuilder.build(
            storageDir: tempDir.path, dbPath: dbPath, dayISO: "", timeZoneID: "America/Chicago",
            nowUnixSeconds: morningSec, momentNowUnixSeconds: morningSec,
            use24HourClock: true, useImperialUnits: false, alwaysOpen: false, isSampleData: true
        ).data)
        XCTAssertEqual(privateToday.emptyState, "privacy_mode")
        XCTAssertEqual(privateToday.privacyCover?.title, "Readings hidden")
        XCTAssertNil(privateToday.hero)
        XCTAssertNil(privateToday.moment)
        XCTAssertNil(privateToday.momentGlow)
        XCTAssertTrue(privateToday.slots.isEmpty)
        XCTAssertTrue(privateToday.scoreCards.isEmpty)
        XCTAssertTrue(privateToday.explainers.isEmpty)
        XCTAssertNil(privateToday.scoreRevision)

        let privateTrends = try XCTUnwrap(TrendsPageBuilder.build(
            storageDir: tempDir.path, dbPath: dbPath, rangeDays: 7, timeZoneID: "America/Chicago",
            nowUnixSeconds: morningSec, use24HourClock: true, useImperialUnits: false, isSampleData: true
        ).data)
        XCTAssertEqual(privateTrends.emptyState, "privacy_mode")
        XCTAssertEqual(privateTrends.privacyCover?.title, "Readings hidden")
        XCTAssertNil(privateTrends.weekReview, "Privacy mode must omit Last week so markWeekSeen cannot run")
        XCTAssertNil(privateTrends.scores)
        XCTAssertTrue(privateTrends.recovery.isEmpty)
        XCTAssertNil(privateTrends.steps)
        XCTAssertTrue(privateTrends.explainers.isEmpty)
        #endif
    }

    // MARK: - 5. Sleep time corrections (file compatibility, undo, damaged preservation, sync conflict)

    func testSleepTimeCorrectionUpdatesScoresUndoesCleanlyAndPreservesDamagedFile() throws {
        #if DEBUG
        let dbPath = tempDir.appendingPathComponent("sample-sleep-times.db").path
        XCTAssertTrue(SampleDatabase.seed(atPath: dbPath, throughDay: "2026-11-16").ok)
        let morningSec = try unixSeconds(year: 2026, month: 11, day: 16, hour: 9, minute: 0, timeZoneID: "America/Chicago")

        let beforeToday = try XCTUnwrap(TodayPageBuilder.build(
            storageDir: tempDir.path, dbPath: dbPath, dayISO: "2026-11-16", timeZoneID: "America/Chicago",
            nowUnixSeconds: morningSec, momentNowUnixSeconds: morningSec,
            use24HourClock: true, useImperialUnits: false, alwaysOpen: false, isSampleData: true
        ).data)
        XCTAssertEqual(beforeToday.lastNight?.canCorrectSleepTimes, true)
        XCTAssertEqual(beforeToday.lastNight?.isCorrected, false)
        let originalAsleep = beforeToday.lastNight?.asleepText

        let choices = try XCTUnwrap(AndroidSettingsBuilder.sleepTimeChoices(
            storageDir: tempDir.path, dbPath: dbPath, dayISO: "2026-11-16", use24HourClock: true
        ).data)
        XCTAssertTrue(choices.available)
        XCTAssertGreaterThan(choices.starts.count, 1)
        XCTAssertFalse(choices.corrected)

        // Pick a later start that still fits.
        let pickedStart = choices.starts[1].iso
        let pickedEnd = try XCTUnwrap(choices.currentEndIso)
        let saveRes = try XCTUnwrap(AndroidSettingsBuilder.correctSleepTimes(
            storageDir: tempDir.path, dbPath: dbPath, dayISO: "2026-11-16",
            startISO: pickedStart, endISO: pickedEnd, resetToRing: false, use24HourClock: true
        ).data)
        XCTAssertTrue(saveRes.saved)

        // Verify on-disk sleep-times.json matches iPhone RingKit.SleepTimes schema verbatim!
        let sleepTimesURL = tempDir.appendingPathComponent(SleepTimes.fileName)
        let readBack = try SleepTimes.read(sleepTimesURL)
        let day = try XCTUnwrap(RingDay(iso: "2026-11-16"))
        XCTAssertEqual(readBack[day]?.start?.iso, pickedStart)
        XCTAssertNil(readBack[day]?.end, "Unchanged end side must stay nil so it keeps following the ring")

        let afterToday = try XCTUnwrap(TodayPageBuilder.build(
            storageDir: tempDir.path, dbPath: dbPath, dayISO: "2026-11-16", timeZoneID: "America/Chicago",
            nowUnixSeconds: morningSec, momentNowUnixSeconds: morningSec,
            use24HourClock: true, useImperialUnits: false, alwaysOpen: false, isSampleData: true
        ).data)
        XCTAssertEqual(afterToday.lastNight?.isCorrected, true)
        XCTAssertTrue(afterToday.lastNight?.correctedLine?.contains("You corrected these times.") == true)
        XCTAssertNotEqual(afterToday.lastNight?.asleepText, originalAsleep)

        // Undo ("Use the ring's times") restores the exact original night.
        let undoRes = try XCTUnwrap(AndroidSettingsBuilder.correctSleepTimes(
            storageDir: tempDir.path, dbPath: dbPath, dayISO: "2026-11-16",
            startISO: nil, endISO: nil, resetToRing: true, use24HourClock: true
        ).data)
        XCTAssertTrue(undoRes.saved)
        let restoredToday = try XCTUnwrap(TodayPageBuilder.build(
            storageDir: tempDir.path, dbPath: dbPath, dayISO: "2026-11-16", timeZoneID: "America/Chicago",
            nowUnixSeconds: morningSec, momentNowUnixSeconds: morningSec,
            use24HourClock: true, useImperialUnits: false, alwaysOpen: false, isSampleData: true
        ).data)
        XCTAssertEqual(restoredToday.lastNight?.isCorrected, false)
        XCTAssertNil(restoredToday.lastNight?.correctedLine)
        XCTAssertEqual(restoredToday.lastNight?.asleepText, originalAsleep)

        // Damaged sleep-times.json: surfaces earlierLost=true with Android wording and preserves .damaged on save.
        let corrupt = Data("not-json".utf8)
        try corrupt.write(to: sleepTimesURL)
        let damagedChoices = try XCTUnwrap(AndroidSettingsBuilder.sleepTimeChoices(
            storageDir: tempDir.path, dbPath: dbPath, dayISO: "2026-11-16", use24HourClock: true
        ).data)
        XCTAssertTrue(damagedChoices.earlierLost)
        XCTAssertTrue(damagedChoices.earlierLostMessage.contains("this phone"))
        XCTAssertFalse(damagedChoices.earlierLostMessage.contains("iPhone"))

        let resAfterDamaged = try XCTUnwrap(AndroidSettingsBuilder.correctSleepTimes(
            storageDir: tempDir.path, dbPath: dbPath, dayISO: "2026-11-16",
            startISO: pickedStart, endISO: pickedEnd, resetToRing: false, use24HourClock: true
        ).data)
        XCTAssertTrue(resAfterDamaged.saved)
        let damagedBackup = sleepTimesURL.appendingPathExtension("damaged")
        XCTAssertEqual(try Data(contentsOf: damagedBackup), corrupt)
        #endif
    }

    // MARK: - 6. Score revision notice (real sync revision vs sleep correction vs build change vs sample)

    func testScoreRevisionNoticeFiresOnSyncChangeButNotOnSleepCorrectionBuildChangeOrSample() throws {
        let dbPath = tempDir.appendingPathComponent("ring.db").path
        let history = try RingHistory(path: dbPath)
        let day = try XCTUnwrap(RingDay(iso: "2026-11-16"))

        // Seed an initial 5-hour night -> first Today load records baseline snapshot (no revision notice yet).
        let bed1 = try XCTUnwrap(day.midnight.adding(minutes: 60))   // 01:00
        let wake1 = try XCTUnwrap(bed1.adding(minutes: 300))         // 06:00 (5 h)
        try history.database.connection.transaction {
            _ = try history.database.upsertSleep([
                RingStore.SleepSession(start: bed1, end: wake1, stages: [
                    RingStore.SleepStage(start: bed1, stage: "light", minutes: 180),
                    RingStore.SleepStage(start: bed1.adding(minutes: 180)!, stage: "deep", minutes: 60),
                    RingStore.SleepStage(start: bed1.adding(minutes: 240)!, stage: "rem", minutes: 60),
                ])
            ])
        }
        let sec08 = try unixSeconds(year: 2026, month: 11, day: 16, hour: 8, minute: 0, timeZoneID: "America/Chicago")
        let firstLoad = try XCTUnwrap(TodayPageBuilder.build(
            storageDir: tempDir.path, dbPath: dbPath, dayISO: "2026-11-16", timeZoneID: "America/Chicago",
            nowUnixSeconds: sec08, momentNowUnixSeconds: sec08,
            use24HourClock: true, useImperialUnits: false, alwaysOpen: false,
            isSampleData: false, installedBuild: "build-100"
        ).data)
        XCTAssertNil(firstLoad.scoreRevision, "First observation must never show a score-changed notice")

        // Simulate a later sync bringing a longer 7h30m night -> Sleep score changes -> notice appears!
        let wake2 = try XCTUnwrap(bed1.adding(minutes: 450))         // 08:30 (7h 30m)
        try history.database.connection.transaction {
            _ = try history.database.upsertSleep([
                RingStore.SleepSession(start: bed1, end: wake2, stages: [
                    RingStore.SleepStage(start: bed1, stage: "light", minutes: 240),
                    RingStore.SleepStage(start: bed1.adding(minutes: 240)!, stage: "deep", minutes: 100),
                    RingStore.SleepStage(start: bed1.adding(minutes: 340)!, stage: "rem", minutes: 110),
                ])
            ])
        }
        let sec09 = try unixSeconds(year: 2026, month: 11, day: 16, hour: 9, minute: 0, timeZoneID: "America/Chicago")
        let afterSync = try XCTUnwrap(TodayPageBuilder.build(
            storageDir: tempDir.path, dbPath: dbPath, dayISO: "2026-11-16", timeZoneID: "America/Chicago",
            nowUnixSeconds: sec09, momentNowUnixSeconds: sec09,
            use24HourClock: true, useImperialUnits: false, alwaysOpen: false,
            isSampleData: false, installedBuild: "build-100"
        ).data)
        let rev = try XCTUnwrap(afterSync.scoreRevision, "Sync score change must produce a ScoreRevision notice")
        XCTAssertEqual(rev.day, "2026-11-16")
        XCTAssertTrue(rev.headline.contains("Sleep"))
        XCTAssertTrue(rev.caption.contains("Stored only on this phone."))
        XCTAssertFalse(rev.caption.contains("iPhone"))
        XCTAssertFalse(rev.rows.isEmpty)

        // A user sleep-time correction changes correctionStamp -> clears notice rather than raising a false one!
        let choices = try XCTUnwrap(AndroidSettingsBuilder.sleepTimeChoices(
            storageDir: tempDir.path, dbPath: dbPath, dayISO: "2026-11-16", use24HourClock: true
        ).data)
        let corrRes = try XCTUnwrap(AndroidSettingsBuilder.correctSleepTimes(
            storageDir: tempDir.path, dbPath: dbPath, dayISO: "2026-11-16",
            startISO: choices.starts[1].iso, endISO: choices.currentEndIso,
            resetToRing: false, use24HourClock: true
        ).data)
        XCTAssertTrue(corrRes.saved)
        let afterCorrection = try XCTUnwrap(TodayPageBuilder.build(
            storageDir: tempDir.path, dbPath: dbPath, dayISO: "2026-11-16", timeZoneID: "America/Chicago",
            nowUnixSeconds: sec09 + 60, momentNowUnixSeconds: sec09 + 60,
            use24HourClock: true, useImperialUnits: false, alwaysOpen: false,
            isSampleData: false, installedBuild: "build-100"
        ).data)
        XCTAssertNil(afterCorrection.scoreRevision, "Sleep-time correction must NOT show a 'newer sync' score revision notice")

        // A build change also resets silently with no notice.
        let afterBuildChange = try XCTUnwrap(TodayPageBuilder.build(
            storageDir: tempDir.path, dbPath: dbPath, dayISO: "2026-11-16", timeZoneID: "America/Chicago",
            nowUnixSeconds: sec09 + 120, momentNowUnixSeconds: sec09 + 120,
            use24HourClock: true, useImperialUnits: false, alwaysOpen: false,
            isSampleData: false, installedBuild: "build-101"
        ).data)
        XCTAssertNil(afterBuildChange.scoreRevision)
    }

    // MARK: - 7. Bridge-wide Android wording audit across EVERY surfaced payload (72 iPhone/iOS occurrences)

    private final class AuditMockRadio: AndroidRadioTransport, @unchecked Sendable {
        let bluetoothOn: Bool
        let permissionsGranted: Bool
        let heldDevices: [RadioHeldDevice]
        let failConnectError: String?
        var onScanStart: ((Int64) -> Void)?

        init(
            bluetoothOn: Bool = true,
            permissionsGranted: Bool = true,
            heldDevices: [RadioHeldDevice] = [],
            failConnectError: String? = nil
        ) {
            self.bluetoothOn = bluetoothOn
            self.permissionsGranted = permissionsGranted
            self.heldDevices = heldDevices
            self.failConnectError = failConnectError
        }

        func queryState() -> RadioStateSnapshot {
            RadioStateSnapshot(
                bluetoothSupported: true,
                bluetoothOn: bluetoothOn,
                scanPermissionGranted: permissionsGranted,
                connectPermissionGranted: permissionsGranted,
                phoneBindingTag: "test-4a-binding-tag",
                heldDevices: heldDevices
            )
        }

        func startScan(scanID: Int64) -> String? {
            if !permissionsGranted { return "permission_denied" }
            if !bluetoothOn { return "bluetooth_off" }
            onScanStart?(scanID)
            return nil
        }

        func stopScan(scanID: Int64) {}
        func connect(connGen: Int64, peripheralID: UUID, timeoutMs: Int64) -> String? { failConnectError }
        func discover(connGen: Int64, timeoutMs: Int64) -> String? { nil }
        func write(connGen: Int64, opID: Int64, characteristicUUID: String, writeKind: WriteKind, bytes: [UInt8], timeoutMs: Int64) -> String? { nil }
        func disconnect(connGen: Int64) {}
    }

    func testAllBridgePayloadsContainZeroForbiddenIPhoneOrIOSWording() async throws {
        #if DEBUG
        let dbPath = tempDir.appendingPathComponent("sample-wording-audit.db").path
        XCTAssertTrue(SampleDatabase.seed(atPath: dbPath, throughDay: "2026-11-16").ok)
        let morningSec = try unixSeconds(year: 2026, month: 11, day: 16, hour: 9, minute: 0, timeZoneID: "America/Chicago")
        let tz = TimeZone(identifier: "America/Chicago")!
        let encoder = JSONEncoder()
        func encodeJSON<T: Encodable>(_ value: T) throws -> String {
            String(decoding: try encoder.encode(value), as: UTF8.self)
        }

        var payloads: [(String, String)] = []
        payloads.append(("settingsSnapshot", AndroidSyncRuntime.settingsSnapshotJSON(
            storageDir: tempDir.path, appVersion: "0.7.5", buildNumber: "1",
            use24HourClock: false, phoneUseImperial: false, localeID: "en-US"
        )))
        payloads.append(("sleepTimeChoices", AndroidSyncRuntime.sleepTimeChoicesJSON(
            storageDir: tempDir.path, dbPath: dbPath, dayISO: "2026-11-16", use24HourClock: false
        )))
        payloads.append(("todayPage", AndroidSyncRuntime.todayPageJSON(
            storageDir: tempDir.path, dbPath: dbPath, dayISO: "", timeZoneID: "America/Chicago",
            nowUnixSeconds: morningSec, momentNowUnixSeconds: morningSec, heldNeedMinutes: nil,
            use24HourClock: false, useImperialUnits: false, alwaysOpen: false,
            localeID: "en-US", isSampleData: true, installedBuild: "1"
        )))
        payloads.append(("trendsPage", AndroidSyncRuntime.trendsPageJSON(
            storageDir: tempDir.path, dbPath: dbPath, rangeDays: 7, timeZoneID: "America/Chicago",
            nowUnixSeconds: morningSec, use24HourClock: false, useImperialUnits: false,
            localeID: "en-US", isSampleData: true
        )))
        payloads.append(("ringBattery", AndroidSyncRuntime.ringBatteryJSON(
            storageDir: tempDir.path, dbPath: dbPath, timeZoneID: "America/Chicago",
            nowUnixSeconds: morningSec, use24HourClock: false, localeID: "en-US"
        )))
        let emptyDb = tempDir.appendingPathComponent("empty-audit.db").path
        payloads.append(("todayEmptyNoRing", AndroidSyncRuntime.todayPageJSON(
            storageDir: tempDir.path, dbPath: emptyDb, dayISO: "", timeZoneID: "America/Chicago",
            nowUnixSeconds: morningSec, momentNowUnixSeconds: morningSec, heldNeedMinutes: nil,
            use24HourClock: false, useImperialUnits: false, alwaysOpen: false,
            localeID: "en-US", isSampleData: false, installedBuild: "1"
        )))

        // Round 1 Point 22: Also audit live SyncStatusSnapshot payloads across every user-visible
        // state (`tapYourRingText`, `choiceMessage`, `confirmMessage`, `nothingFoundText`,
        // `candidates`, `sameNamesNote`, `connectingMessage`, `footerText`, logging wording, etc.).
        let syncDir = tempDir.appendingPathComponent("sync-wording-audit", isDirectory: true)
        try FileManager.default.createDirectory(at: syncDir, withIntermediateDirectories: true)
        let syncDB = syncDir.appendingPathComponent("ring.db").path

        // 1. Idle + permission-denied SyncStatus + refused Setup snapshot.
        let deniedRadio = AuditMockRadio(bluetoothOn: true, permissionsGranted: false)
        let deniedController = try AndroidSyncController(
            storageDir: syncDir.path, dbPath: syncDB, timeZone: tz,
            radio: deniedRadio, searchDuration: .milliseconds(25), bondedScanWindow: .milliseconds(20)
        )
        let idleStatus = deniedController.statusSnapshot(timeZone: tz, use24HourClock: false, locale: Locale(identifier: "en-US"))
        XCTAssertFalse(idleStatus.tapYourRingText.isEmpty)
        XCTAssertFalse(idleStatus.footerText.isEmpty)
        payloads.append(("syncStatus.idle", try encodeJSON(idleStatus)))

        _ = AndroidSettingsBuilder.applyUpdate(
            storageDir: syncDir.path, patchJSON: #"{"action":"start_with_ring"}"#, liveController: deniedController
        )
        _ = deniedController.startSearch(timeZone: tz)
        await deniedController.waitForIdle()
        let deniedStatus = deniedController.statusSnapshot(timeZone: tz, use24HourClock: false, locale: Locale(identifier: "en-US"))
        XCTAssertNotNil(deniedStatus.choiceMessage)
        payloads.append(("syncStatus.permissionDenied", try encodeJSON(deniedStatus)))
        let refusedSettings = try XCTUnwrap(AndroidSettingsBuilder.buildSnapshot(
            storageDir: syncDir.path, appVersion: "0.7.5", buildNumber: "1",
            use24HourClock: false, phoneUseImperial: false, localeID: "en-US", liveController: deniedController
        ).data)
        payloads.append(("settingsSnapshot.setupRefused", try encodeJSON(refusedSettings)))

        // 2. Bluetooth off search -> choiceMessage.
        let btOffRadio = AuditMockRadio(bluetoothOn: false, permissionsGranted: true)
        let btOffController = try AndroidSyncController(
            storageDir: syncDir.path, dbPath: syncDB, timeZone: tz,
            radio: btOffRadio, searchDuration: .milliseconds(25), bondedScanWindow: .milliseconds(20)
        )
        _ = btOffController.startSearch(timeZone: tz)
        await btOffController.waitForIdle()
        let btOffStatus = btOffController.statusSnapshot(timeZone: tz, use24HourClock: false, locale: Locale(identifier: "en-US"))
        XCTAssertNotNil(btOffStatus.choiceMessage)
        payloads.append(("syncStatus.bluetoothOff", try encodeJSON(btOffStatus)))

        // 3. Nothing found search -> nothingFoundText.
        let emptyRadio = AuditMockRadio(bluetoothOn: true, permissionsGranted: true)
        let emptyController = try AndroidSyncController(
            storageDir: syncDir.path, dbPath: syncDB, timeZone: tz,
            radio: emptyRadio, searchDuration: .milliseconds(25), bondedScanWindow: .milliseconds(20)
        )
        _ = emptyController.startSearch(timeZone: tz)
        await emptyController.waitForIdle()
        let nothingFoundStatus = emptyController.statusSnapshot(timeZone: tz, use24HourClock: false, locale: Locale(identifier: "en-US"))
        XCTAssertNotNil(nothingFoundStatus.nothingFoundText)
        payloads.append(("syncStatus.nothingFound", try encodeJSON(nothingFoundStatus)))

        // 4. Candidates (paired, duplicate names -> sameNamesNote + looksTheSameNote, unknown model)
        //    + confirmOtherRing (`confirmTitle`, `confirmMessage`, `confirmActionLabel`)
        //    + failed tryout (`choiceMessage`).
        let savedID = UUID()
        let otherPairedID = UUID()
        let dupID1 = UUID()
        let dupID2 = UUID()
        let candStateStore = try AndroidStateStore(storageDir: syncDir.path)
        try candStateStore.savePinnedRing(
            RingPin(address: RingAddress(text: "00:FF:00:FF:00:FF")!, peripheralID: savedID),
            phoneBindingTag: "test-4a-binding-tag",
            ringName: "COLMI R09"
        )
        let candRadio = AuditMockRadio(
            bluetoothOn: true,
            permissionsGranted: true,
            heldDevices: [
                RadioHeldDevice(peripheralID: otherPairedID, name: "COLMI R09", isConnected: false, isBonded: true),
            ],
            failConnectError: "connect_failed"
        )
        let candController = try AndroidSyncController(
            storageDir: syncDir.path, dbPath: syncDB, timeZone: tz,
            radio: candRadio, searchDuration: .milliseconds(40), bondedScanWindow: .milliseconds(25)
        )
        candRadio.onScanStart = { [weak candController] (scanID: Int64) in
            DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(5)) {
                candController?.handleRadioEvent(.scanResult(
                    scanID: scanID, peripheralID: otherPairedID, name: "COLMI R09", rssi: -50,
                    manufacturerData: [0x34, 0x12, 0xFE, 0xE7, 0xFF, 0xFF, 0x00, 0x00, 0xFF, 0x00]
                ))
                candController?.handleRadioEvent(.scanResult(
                    scanID: scanID, peripheralID: dupID1, name: "R09_DUP", rssi: -55,
                    manufacturerData: [0x34, 0x12, 0xFE, 0xE7, 0xFF, 0x00, 0xFF, 0x00, 0xFF, 0x00]
                ))
                candController?.handleRadioEvent(.scanResult(
                    scanID: scanID, peripheralID: dupID2, name: "R09_DUP", rssi: -58,
                    manufacturerData: [0x34, 0x12, 0xFE, 0xE7, 0x00, 0xFF, 0xFF, 0x00, 0x00, 0xFF]
                ))
            }
        }
        _ = candController.startSearch(timeZone: tz)
        await candController.waitForIdle()
        let foundStatus = candController.statusSnapshot(timeZone: tz, use24HourClock: false, locale: Locale(identifier: "en-US"))
        XCTAssertNotNil(foundStatus.sameNamesNote)
        XCTAssertTrue(foundStatus.candidates.contains { $0.subtitle?.contains("Paired to this phone") == true })
        payloads.append(("syncStatus.candidates", try encodeJSON(foundStatus)))

        let confirmStatus = candController.chooseRing(peripheralID: otherPairedID, confirmed: false, timeZone: tz)
        XCTAssertNotNil(confirmStatus.confirmTitle)
        XCTAssertNotNil(confirmStatus.confirmMessage)
        XCTAssertNotNil(confirmStatus.confirmActionLabel)
        payloads.append(("syncStatus.confirmOtherRing", try encodeJSON(confirmStatus)))

        _ = candController.chooseRing(peripheralID: otherPairedID, confirmed: true, timeZone: tz)
        await candController.waitForIdle()
        let tryoutFailStatus = candController.statusSnapshot(timeZone: tz, use24HourClock: false, locale: Locale(identifier: "en-US"))
        XCTAssertNotNil(tryoutFailStatus.choiceMessage)
        payloads.append(("syncStatus.tryoutFailed", try encodeJSON(tryoutFailStatus)))

        // Also check every SyncProblem text through both AndroidWording.syncProblemText and setupProblemText,
        // plus remaining SyncStatus helper sentences.
        let allProblems: [SyncProblem] = [
            .bluetoothOff, .bluetoothNotAllowed, .anotherRingPaired, .ringNotRecognised,
            .noRingChosen, .notFound, .partial, .interrupted, .cannotOpenData, .dataFromNewerVersion
        ]
        for p in allProblems {
            if let t = AndroidWording.syncProblemText(for: p) { payloads.append(("syncProblem.\(p)", t)) }
            if let t = AndroidWording.setupProblemText(p) { payloads.append(("setupProblem.\(p)", t)) }
        }
        payloads.append(("connectingMessage", RingWording.connecting(to: "R09")))
        payloads.append(("severalRingsMatch", RingWording.severalRingsMatch(["R09 A", "R09 B"])))
        if let notRead = RingWording.settingsNotRead(after: nil) {
            payloads.append(("settingsNotRead", notRead))
        }
        payloads.append(("loggingApplied", AndroidWording.loggingAppliedMessage(for: .standard)))
        payloads.append(("loggingAppliedPending", AndroidWording.loggingAppliedWithPendingChangesMessage(for: .standard)))
        payloads.append(("setupAllowNearbyDevicesTitle", AndroidWording.setupAllowNearbyDevicesTitle))
        payloads.append(("scoreRevisionCaption", AndroidWording.scoreRevisionCaption(previousRecordedAt: "07:00", updatedAt: "08:30")))
        payloads.append(("wakeNote", AndroidWording.wakeNote(wakeMinute: 450)))

        let forbidden = ["iPhone", "iOS", "iCloud", "Face ID", "Touch ID", "Files app", "Control Center", "Apple Health", "TestFlight"]
        for (name, text) in payloads {
            for word in forbidden {
                XCTAssertFalse(
                    text.localizedCaseInsensitiveContains(word),
                    "Payload '\(name)' contains forbidden iPhone/iOS word '\(word)'"
                )
            }
        }
        #endif
    }

    // MARK: - 8. New Part 4a JNI dispatch & exception safety

    func testNewPart4aJNIDispatchAndPendingExceptionShortCircuit() throws {
        var dispatchCalled = false
        let throwingEnv = JNIBridgeEnv(
            exceptionCheck: { true },
            getStringLength: { _ in 0 },
            getStringChars: { _ in nil },
            releaseStringChars: { _, _ in },
            newString: { _, _ in nil }
        )
        XCTAssertNil(JNIBridgeCore.handleSettingsSnapshot(
            env: throwingEnv, storageDir: nil, appVersion: nil, buildNumber: nil,
            use24HourClock: true, phoneUseImperial: false, localeId: nil, timeZoneId: nil,
            dispatch: { _, _, _, _, _, _, _ in dispatchCalled = true; return "{}" }
        ))
        XCTAssertNil(JNIBridgeCore.handleUpdateSettings(
            env: throwingEnv, storageDir: nil, patchJson: nil,
            dispatch: { _, _ in dispatchCalled = true; return "{}" }
        ))
        XCTAssertNil(JNIBridgeCore.handleSleepTimeChoices(
            env: throwingEnv, storageDir: nil, dbPath: nil, dayIso: nil, use24HourClock: true,
            dispatch: { _, _, _, _ in dispatchCalled = true; return "{}" }
        ))
        XCTAssertNil(JNIBridgeCore.handleCorrectSleepTimes(
            env: throwingEnv, storageDir: nil, dbPath: nil, dayIso: nil,
            startIso: nil, endIso: nil, resetToRing: false, use24HourClock: true,
            dispatch: { _, _, _, _, _, _, _ in dispatchCalled = true; return "{}" }
        ))
        XCTAssertFalse(dispatchCalled)
    }

    // MARK: - 9. Round 1 Point 1: Privacy fail-closed & single bad field preservation

    func testPrivacyModeNeverTurnsOffOnUntrustedSettingsAndSingleBadFieldPreservesOtherSettings() throws {
        let settingsURL = try AndroidSettingsStore.fileURL(in: tempDir.path)
        let dbURL = tempDir.appendingPathComponent("sample-privacy-r1.db")
        XCTAssertTrue(SampleDatabase.seed(atPath: dbURL.path, throughDay: "2026-11-16").ok)
        let tz = "America/Chicago"
        let morningUnix = try unixSeconds(year: 2026, month: 11, day: 16, hour: 8, minute: 30, timeZoneID: tz)

        // 1. One bad field ("look":"oops") preserves privacyMode=true AND compactDashboard/hideStress/startedWithRing!
        let oneBadFieldJSON = """
        {"kind":"raavu-android-settings","schema":1,"privacyMode":true,"compactDashboard":true,"hideStress":true,"startedWithRing":true,"look":"oops"}
        """
        try Data(oneBadFieldJSON.utf8).write(to: settingsURL)
        let oneBadState = AndroidSettingsStore.read(storageDir: tempDir.path)
        XCTAssertEqual(oneBadState.problemCode, "damaged")
        XCTAssertTrue(oneBadState.effectiveSettings.privacyMode, "One bad field must NOT turn Privacy mode off")
        XCTAssertTrue(oneBadState.effectiveSettings.compactDashboard, "One bad field must preserve compactDashboard")
        XCTAssertTrue(oneBadState.effectiveSettings.hideStress, "One bad field must preserve hideStress")
        XCTAssertTrue(oneBadState.effectiveSettings.startedWithRing, "One bad field must preserve startedWithRing")
        XCTAssertEqual(oneBadState.effectiveSettings.resolvedLook, .ambient, "Only the invalid look falls back to default")

        let todayOneBad = try XCTUnwrap(TodayPageBuilder.build(
            storageDir: tempDir.path, dbPath: dbURL.path, dayISO: "2026-11-16",
            timeZoneID: tz, nowUnixSeconds: morningUnix, momentNowUnixSeconds: morningUnix,
            heldNeedMinutes: nil, use24HourClock: false, useImperialUnits: false,
            alwaysOpen: false, localeID: "en-US", isSampleData: true
        ).data)
        XCTAssertEqual(todayOneBad.emptyState, "privacy_mode")
        XCTAssertNil(todayOneBad.hero)
        XCTAssertTrue(todayOneBad.privacyCover?.detail.contains("Settings") == true)

        let trendsOneBad = try XCTUnwrap(TrendsPageBuilder.build(
            storageDir: tempDir.path, dbPath: dbURL.path, rangeDays: 7,
            timeZoneID: tz, nowUnixSeconds: morningUnix,
            use24HourClock: false, useImperialUnits: false, localeID: "en-US", isSampleData: true
        ).data)
        XCTAssertEqual(trendsOneBad.emptyState, "privacy_mode")
        XCTAssertNil(trendsOneBad.scores)

        // 2. One bad field with privacyMode=false respects explicit false while keeping other valid fields!
        let oneBadFalseJSON = """
        {"kind":"raavu-android-settings","schema":1,"privacyMode":false,"compactDashboard":true,"look":"oops"}
        """
        try Data(oneBadFalseJSON.utf8).write(to: settingsURL)
        let oneBadFalseState = AndroidSettingsStore.read(storageDir: tempDir.path)
        XCTAssertFalse(oneBadFalseState.effectiveSettings.privacyMode)
        XCTAssertTrue(oneBadFalseState.effectiveSettings.compactDashboard)

        // 3. Malformed JSON -> privacyMode cannot be read -> MUST keep readings covered (true) and explain why!
        try Data("{corrupt json".utf8).write(to: settingsURL)
        let corruptState = AndroidSettingsStore.read(storageDir: tempDir.path)
        XCTAssertTrue(corruptState.effectiveSettings.privacyMode, "Corrupt settings must fail closed to privacyMode=true")
        XCTAssertTrue(corruptState.privacyCoverPayload().detail.contains("couldn't be read"))

        // 4. Schema 99 with privacyMode:true -> stays true; schema 99 with privacyMode:false -> stays false;
        //    schema 99 omitting privacyMode -> fails closed to true!
        try Data(#"{"kind":"raavu-android-settings","schema":99,"privacyMode":true}"#.utf8).write(to: settingsURL)
        XCTAssertTrue(AndroidSettingsStore.read(storageDir: tempDir.path).effectiveSettings.privacyMode)

        try Data(#"{"kind":"raavu-android-settings","schema":99,"privacyMode":false}"#.utf8).write(to: settingsURL)
        XCTAssertFalse(AndroidSettingsStore.read(storageDir: tempDir.path).effectiveSettings.privacyMode)

        try Data(#"{"kind":"raavu-android-settings","schema":99,"compactDashboard":true}"#.utf8).write(to: settingsURL)
        XCTAssertTrue(AndroidSettingsStore.read(storageDir: tempDir.path).effectiveSettings.privacyMode)

        // 4b. Wrong kind: readable boolean privacyMode is honored; absent fails closed to true!
        try Data(#"{"kind":"wrong-kind","schema":1,"privacyMode":true}"#.utf8).write(to: settingsURL)
        XCTAssertTrue(AndroidSettingsStore.read(storageDir: tempDir.path).effectiveSettings.privacyMode)
        try Data(#"{"kind":"wrong-kind","schema":1,"privacyMode":false}"#.utf8).write(to: settingsURL)
        XCTAssertFalse(AndroidSettingsStore.read(storageDir: tempDir.path).effectiveSettings.privacyMode)
        try Data(#"{"kind":"wrong-kind","schema":1}"#.utf8).write(to: settingsURL)
        XCTAssertTrue(AndroidSettingsStore.read(storageDir: tempDir.path).effectiveSettings.privacyMode)

        // 5. Unreadable (directory in place of file) -> fails closed to privacyMode=true!
        try FileManager.default.removeItem(at: settingsURL)
        try FileManager.default.createDirectory(at: settingsURL, withIntermediateDirectories: true)
        let unreadableState = AndroidSettingsStore.read(storageDir: tempDir.path)
        XCTAssertEqual(unreadableState.problemCode, "unreadable")
        XCTAssertTrue(unreadableState.effectiveSettings.privacyMode)
        XCTAssertTrue(unreadableState.privacyCoverPayload().detail.contains("couldn't open"))
    }

    // MARK: - 10. Round 1 Point 3: Confirmed reset_settings works for damaged, unreadable, and newer files

    func testResetSettingsRecoversDamagedUnreadableAndNewerFilesKeepingOldBesideNew() throws {
        // 1. Corrupt file: "Not yet" (show_example) refuses (canSave==false); only confirmed reset_settings resets it.
        let damagedDir = tempDir.appendingPathComponent("reset-damaged", isDirectory: true)
        try FileManager.default.createDirectory(at: damagedDir, withIntermediateDirectories: true)
        let damagedURL = try AndroidSettingsStore.fileURL(in: damagedDir.path)
        try Data("{broken".utf8).write(to: damagedURL)

        let refusedShowExample = AndroidSettingsBuilder.applyUpdate(
            storageDir: damagedDir.path,
            patchJSON: #"{"action":"show_example"}"#
        )
        XCTAssertFalse(refusedShowExample.ok, "'Not yet' must refuse while settings file is unparseable")
        XCTAssertEqual(try Data(contentsOf: damagedURL), Data("{broken".utf8), "Damaged file must stay untouched until confirmed reset")

        // Round 2 Point 6: Partly damaged schema-1 file (canSave==true, e.g. one bad "look" field)
        // MUST let setup go on and keep a .damaged copy beside the new file!
        let partialDir = tempDir.appendingPathComponent("partial-setup-p6", isDirectory: true)
        try FileManager.default.createDirectory(at: partialDir, withIntermediateDirectories: true)
        let partialURL = try AndroidSettingsStore.fileURL(in: partialDir.path)
        let partialBytes = Data(#"{"kind":"raavu-android-settings","schema":1,"privacyMode":false,"setupStep":"tour","tourPage":1,"look":"oops"}"#.utf8)
        try partialBytes.write(to: partialURL)
        let partialProceed = AndroidSettingsBuilder.applyUpdate(
            storageDir: partialDir.path,
            patchJSON: #"{"action":"turn_tour","tourPage":2}"#
        )
        XCTAssertTrue(partialProceed.ok, "Partly damaged file (canSave==true) must let setup proceed")
        XCTAssertEqual(partialProceed.data?.tour.currentPage, 2)
        XCTAssertEqual(try Data(contentsOf: AndroidSettingsStore.damagedCopyURL(for: partialURL)), partialBytes)

        let resDamaged = AndroidSettingsBuilder.applyUpdate(
            storageDir: damagedDir.path,
            patchJSON: #"{"action":"reset_settings","keepSetupCompleted":false}"#
        )
        XCTAssertTrue(resDamaged.ok)
        XCTAssertNil(resDamaged.data?.settingsProblemCode)
        XCTAssertEqual(resDamaged.data?.privacyMode, false)
        XCTAssertEqual(try Data(contentsOf: AndroidSettingsStore.damagedCopyURL(for: damagedURL)), Data("{broken".utf8))

        // 2. Newer-version file
        let newerDir = tempDir.appendingPathComponent("reset-newer", isDirectory: true)
        try FileManager.default.createDirectory(at: newerDir, withIntermediateDirectories: true)
        let newerURL = try AndroidSettingsStore.fileURL(in: newerDir.path)
        let newerBytes = Data(#"{"kind":"raavu-android-settings","schema":99,"privacyMode":true}"#.utf8)
        try newerBytes.write(to: newerURL)

        let resNewer = AndroidSettingsBuilder.applyUpdate(
            storageDir: newerDir.path,
            patchJSON: #"{"action":"reset_settings","keepSetupCompleted":true}"#
        )
        XCTAssertTrue(resNewer.ok)
        XCTAssertNil(resNewer.data?.settingsProblemCode)
        XCTAssertEqual(resNewer.data?.privacyMode, false)
        XCTAssertEqual(resNewer.data?.setup.isShown, false)
        XCTAssertEqual(try Data(contentsOf: AndroidSettingsStore.previousCopyURL(for: newerURL)), newerBytes)

        // 3. Unreadable entry (directory in place of file)
        let unreadableDir = tempDir.appendingPathComponent("reset-unreadable", isDirectory: true)
        try FileManager.default.createDirectory(at: unreadableDir, withIntermediateDirectories: true)
        let unreadableURL = try AndroidSettingsStore.fileURL(in: unreadableDir.path)
        try FileManager.default.createDirectory(at: unreadableURL, withIntermediateDirectories: true)

        let resUnreadable = AndroidSettingsBuilder.applyUpdate(
            storageDir: unreadableDir.path,
            patchJSON: #"{"action":"reset_settings","keepSetupCompleted":false}"#
        )
        XCTAssertTrue(resUnreadable.ok)
        XCTAssertNil(resUnreadable.data?.settingsProblemCode)
        XCTAssertEqual(resUnreadable.data?.privacyMode, false)
        var isDir: ObjCBool = false
        XCTAssertTrue(FileManager.default.fileExists(atPath: AndroidSettingsStore.previousCopyURL(for: unreadableURL).path, isDirectory: &isDir))
        XCTAssertTrue(isDir.boolValue)

        // 3b. Unreadable chmod 000 regular file: fails closed on read, moves aside cleanly via rename!
        let chmodDir = tempDir.appendingPathComponent("reset-chmod000", isDirectory: true)
        try FileManager.default.createDirectory(at: chmodDir, withIntermediateDirectories: true)
        let chmodURL = try AndroidSettingsStore.fileURL(in: chmodDir.path)
        try Data(#"{"kind":"raavu-android-settings","schema":1,"privacyMode":false}"#.utf8).write(to: chmodURL)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: chmodURL.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: chmodURL.path)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: AndroidSettingsStore.previousCopyURL(for: chmodURL).path)
        }
        let chmodRead = AndroidSettingsStore.read(storageDir: chmodDir.path)
        XCTAssertEqual(chmodRead.problemCode, "unreadable")
        XCTAssertTrue(chmodRead.effectiveSettings.privacyMode, "chmod 000 file must fail closed to privacyMode=true")
        let resChmod = AndroidSettingsBuilder.applyUpdate(
            storageDir: chmodDir.path,
            patchJSON: #"{"action":"reset_settings","keepSetupCompleted":false}"#
        )
        XCTAssertTrue(resChmod.ok)
        XCTAssertNil(resChmod.data?.settingsProblemCode)
        XCTAssertTrue(FileManager.default.fileExists(atPath: AndroidSettingsStore.previousCopyURL(for: chmodURL).path))

        // 4. Unmovable old file (all 99 backup slots occupied) fails cleanly with plain error message!
        let fullDir = tempDir.appendingPathComponent("reset-full", isDirectory: true)
        try FileManager.default.createDirectory(at: fullDir, withIntermediateDirectories: true)
        let fullURL = try AndroidSettingsStore.fileURL(in: fullDir.path)
        try newerBytes.write(to: fullURL)
        for n in 1...AndroidSettingsStore.maxBackupCopies {
            try Data("x".utf8).write(to: AndroidSettingsStore.previousCopyURL(for: fullURL, number: n))
        }
        let resFull = AndroidSettingsBuilder.applyUpdate(
            storageDir: fullDir.path,
            patchJSON: #"{"action":"reset_settings","keepSetupCompleted":false}"#
        )
        XCTAssertFalse(resFull.ok)
        XCTAssertEqual(resFull.error?.code, "settings_cannot_move_old")
        XCTAssertEqual(try Data(contentsOf: fullURL), newerBytes, "Original file must remain untouched when move fails")
    }

    // MARK: - 11. Round 1 Point 4: Populated DB or unreadable state/DB never routes user to first setup

    func testPopulatedDatabaseOrDamagedSyncStateNeverShowsFirstSetup() throws {
        // Seed ring.db inside tempDir, leave raavu-settings.json absent, and damage raavu-sync-state.json.
        let sampleDB = tempDir.appendingPathComponent("sample-p4.db")
        XCTAssertTrue(SampleDatabase.seed(atPath: sampleDB.path, throughDay: "2026-11-16").ok)
        let ringDB = tempDir.appendingPathComponent("ring.db")
        try FileManager.default.copyItem(at: sampleDB, to: ringDB)
        try FileManager.default.removeItem(at: sampleDB)

        // Even with NO liveController and a damaged sync-state file, buildSnapshot inspects ring.db
        // and refuses to show first setup!
        let syncStateURL = tempDir.appendingPathComponent("raavu-sync-state.json")
        try Data("{damaged sync state".utf8).write(to: syncStateURL)

        let snapWithReadings = try XCTUnwrap(AndroidSettingsBuilder.buildSnapshot(
            storageDir: tempDir.path, appVersion: "0.7.5", buildNumber: "1",
            use24HourClock: false, phoneUseImperial: false, liveController: nil
        ).data)
        XCTAssertFalse(snapWithReadings.setup.isShown, "User with existing ring.db readings must NEVER be sent to first setup")

        // Even without a damaged sync-state file, populated ring.db alone suppresses first setup!
        try FileManager.default.removeItem(at: syncStateURL)
        let snapDBOnly = try XCTUnwrap(AndroidSettingsBuilder.buildSnapshot(
            storageDir: tempDir.path, appVersion: "0.7.5", buildNumber: "1",
            use24HourClock: false, phoneUseImperial: false, liveController: nil
        ).data)
        XCTAssertFalse(snapDBOnly.setup.isShown, "Existing readings in ring.db must suppress first setup even with no liveController")

        // Corrupt ring.db (cannot tell whether readings exist) must also suppress first setup!
        let corruptDBDir = tempDir.appendingPathComponent("corrupt-db-p4", isDirectory: true)
        try FileManager.default.createDirectory(at: corruptDBDir, withIntermediateDirectories: true)
        try Data("not a sqlite file".utf8).write(to: corruptDBDir.appendingPathComponent("ring.db"))
        let snapCorruptDB = try XCTUnwrap(AndroidSettingsBuilder.buildSnapshot(
            storageDir: corruptDBDir.path, appVersion: "0.7.5", buildNumber: "1",
            use24HourClock: false, phoneUseImperial: false, liveController: nil
        ).data)
        XCTAssertFalse(snapCorruptDB.setup.isShown, "Unreadable ring.db must not send user to first setup")
    }

    // MARK: - 12. Round 1 Point 6: New ring never inherits old ring's clockSent credit

    func testNewRingDoesNotInheritOldRingsClockSentCreditInSetup() throws {
        let store = try AndroidStateStore(storageDir: tempDir.path)
        let ringA = RingPin(address: RingAddress(text: "00:FF:00:FF:00:FF")!, peripheralID: UUID())
        let ringB = RingPin(address: RingAddress(text: "FF:00:FF:00:FF:00")!, peripheralID: UUID())
        let now = WallSecond(minute: WallMinute(day: RingDay(iso: "2026-11-16")!, hour: 8, minute: 30)!, second: 0)!

        // Ring A sets its clock cleanly.
        try store.savePinnedRing(ringA, phoneBindingTag: "test-4a-binding-tag", ringName: "Ring A")
        let beforeMem = store.clockMemory(for: ringA, currentPhoneBindingTag: "test-4a-binding-tag")
        let sentWrite = ClockWrite(wall: now, offsetSeconds: -21_600, outcome: .sent)
        try store.recordClockWrite(sentWrite, before: beforeMem, pin: ringA, currentPhoneBindingTag: "test-4a-binding-tag")
        XCTAssertNotNil(store.clockPolicy().lastSetDay)

        // Switch to Ring B with a full sync and logging on, BEFORE Ring B ever receives its own clock write.
        try store.commitReachedRing(
            ringB,
            phoneBindingTag: "test-4a-binding-tag",
            ringName: "Ring B",
            switchedRing: true,
            wallNow: now
        )
        try store.update { s in
            s.syncLog.lastFullSync = Date()
            s.loggingIsOn = true
        }
        // Policy marks clockOtherRing = true so clockPolicy().lastSetDay MUST be nil!
        XCTAssertNil(store.clockPolicy().lastSetDay)

        // Disk context (liveController == nil) must NOT credit Ring B with Ring A's clock!
        let diskSnap = try XCTUnwrap(AndroidSettingsBuilder.buildSnapshot(
            storageDir: tempDir.path, appVersion: "0.7.5", buildNumber: "1",
            use24HourClock: false, phoneUseImperial: false, liveController: nil
        ).data)
        XCTAssertFalse(diskSnap.setup.firstSyncDone, "Ring B must NOT be reported ready before its own clock write")
        XCTAssertFalse(
            diskSnap.setup.firstSyncResultLines.contains { $0.contains("sent the time") },
            "Ring B must NOT claim 'Raavu sent the time' from Ring A's clock log"
        )

        // Live controller todaySyncContext() must also report clockSent == false!
        let controller = try AndroidSyncController(
            storageDir: tempDir.path,
            dbPath: tempDir.appendingPathComponent("ring-p6.db").path,
            timeZone: TimeZone(identifier: "America/Chicago")!,
            radio: DummyIdleRadio()
        )
        XCTAssertFalse(controller.todaySyncContext().clockSent, "Live controller must use clockPolicy().lastSetDay != nil")
    }

    // MARK: - 13. Round 1 Point 7: Granting Bluetooth permission clears "Allow Bluetooth first" without adapter broadcast

    private final class TogglePermissionMockRadio: AndroidRadioTransport, @unchecked Sendable {
        private let lock = NSLock()
        private var _granted: Bool = false
        var granted: Bool {
            get { lock.withLock { _granted } }
            set { lock.withLock { _granted = newValue } }
        }
        func queryState() -> RadioStateSnapshot {
            let g = granted
            return RadioStateSnapshot(
                bluetoothSupported: true, bluetoothOn: true,
                scanPermissionGranted: g, connectPermissionGranted: g,
                phoneBindingTag: "test-4a-binding-tag", heldDevices: []
            )
        }
        func startScan(scanID: Int64) -> String? { granted ? nil : "bluetooth_not_allowed" }
        func stopScan(scanID: Int64) {}
        func connect(connGen: Int64, peripheralID: UUID, timeoutMs: Int64) -> String? { nil }
        func discover(connGen: Int64, timeoutMs: Int64) -> String? { nil }
        func write(connGen: Int64, opID: Int64, characteristicUUID: String, writeKind: RingProtocol.WriteKind, bytes: [UInt8], timeoutMs: Int64) -> String? { nil }
        func disconnect(connGen: Int64) {}
    }

    func testGrantingBluetoothPermissionClearsRefusedWarningOnStatusRefreshWithoutAdapterEvent() async throws {
        let radio = TogglePermissionMockRadio()
        radio.granted = false
        let tz = TimeZone(identifier: "America/Chicago")!
        let controller = try AndroidSyncController(
            storageDir: tempDir.path,
            dbPath: tempDir.appendingPathComponent("ring-p7.db").path,
            timeZone: tz,
            radio: radio
        )
        // Enter Ring setup step & attempt search while Nearby devices permission is denied.
        _ = AndroidSettingsBuilder.applyUpdate(
            storageDir: tempDir.path,
            patchJSON: #"{"action":"start_with_ring"}"#,
            liveController: controller
        )
        _ = controller.startSearch(timeZone: tz)
        await controller.waitForIdle()
        let refusedSnap = try XCTUnwrap(AndroidSettingsBuilder.buildSnapshot(
            storageDir: tempDir.path, appVersion: "0.7.5", buildNumber: "1",
            use24HourClock: false, phoneUseImperial: false, localeID: "en-US",
            liveController: controller
        ).data)
        XCTAssertTrue(refusedSnap.setup.bluetoothRefused)
        XCTAssertEqual(refusedSnap.setup.title, AndroidWording.setupAllowNearbyDevicesTitle)
        XCTAssertEqual(refusedSnap.setup.title, "Allow Nearby devices first")
        XCTAssertEqual(refusedSnap.setup.allowBluetoothTitle, "Allow Nearby devices first")
        XCTAssertFalse(refusedSnap.setup.title.localizedCaseInsensitiveContains("Bluetooth"))

        // User grants Nearby devices in Android Settings (Bluetooth stayed on — NO adapter event fires!).
        radio.granted = true
        let refreshedStatus = controller.statusSnapshot(timeZone: tz, use24HourClock: false, locale: Locale(identifier: "en-US"))
        XCTAssertNil(refusedSnap.setup.firstSyncProblemText)
        XCTAssertNil(refreshedStatus.choiceMessage, "Granting permission must clear choiceMessage on statusSnapshot")

        let recoveredSnap = try XCTUnwrap(AndroidSettingsBuilder.buildSnapshot(
            storageDir: tempDir.path, appVersion: "0.7.5", buildNumber: "1",
            use24HourClock: false, phoneUseImperial: false, localeID: "en-US",
            liveController: controller
        ).data)
        XCTAssertFalse(recoveredSnap.setup.bluetoothRefused, "Returning from Android Settings must clear bluetoothRefused")
        XCTAssertEqual(recoveredSnap.setup.title, FirstSetup.RingPhase.ready.title)
    }

    // MARK: - 14. Round 1 Point 8, Point 14 & Point 16: Wake note accuracy, wakeMinute sync-state error, and localeID forwarding

    func testWakeNoteAccuracyWakeMinuteSyncStateErrorPropagationAndLocaleIDUse() throws {
        // Point 8 & Point 26: Wake note clearly separates the early window (between 4:00 AM and
        // wake-up) from the post-wake 3-read cap (from wake-up to 10:00 PM).
        let note12 = TodayPageBuilder.formatLock.withLock { () -> String in
            let prev = ClockText.style
            ClockText.style = .hours12
            defer { ClockText.style = prev }
            return AndroidWording.wakeNote(wakeMinute: 7 * 60 + 30)
        }
        XCTAssertEqual(
            note12,
            "Used for Today's morning and night views and Tonight's bedtime. If you slept in, a sync can read last night again: between 4:00\u{00A0}AM and 7:30\u{00A0}AM, and at most 3 times from 7:30\u{00A0}AM to 10:00\u{00A0}PM."
        )
        let note24 = TodayPageBuilder.formatLock.withLock { () -> String in
            let prev = ClockText.style
            ClockText.style = .hours24
            defer { ClockText.style = prev }
            return AndroidWording.wakeNote(wakeMinute: 7 * 60 + 30)
        }
        XCTAssertEqual(
            note24,
            "Used for Today's morning and night views and Tonight's bedtime. If you slept in, a sync can read last night again: between 04:00 and 07:30, and at most 3 times from 07:30 to 22:00."
        )

        // Point 14: Updating wakeMinute when raavu-sync-state.json is corrupt MUST fail loudly instead of hiding try?.
        let badSyncDir = tempDir.appendingPathComponent("bad-sync-wake", isDirectory: true)
        try FileManager.default.createDirectory(at: badSyncDir, withIntermediateDirectories: true)
        try Data("{corrupt sync state".utf8).write(to: badSyncDir.appendingPathComponent("raavu-sync-state.json"))
        let wakeFail = AndroidSettingsBuilder.applyUpdate(
            storageDir: badSyncDir.path,
            patchJSON: #"{"wakeMinute":480}"#
        )
        XCTAssertFalse(wakeFail.ok, "wakeMinute update must NOT hide a failed AndroidStateStore write")
        XCTAssertEqual(wakeFail.error?.code, "wake_sync_save_failed")

        // Point 16: buildSnapshot forwards localeID & use24HourClock to liveController.
        let tz = TimeZone(identifier: "America/Chicago")!
        let stateStore = try AndroidStateStore(storageDir: tempDir.path)
        let lastSyncTime = Double(try unixSeconds(year: 2026, month: 11, day: 10, hour: 10, minute: 15, timeZoneID: "America/Chicago"))
        let nowSec = Double(try unixSeconds(year: 2026, month: 11, day: 16, hour: 8, minute: 30, timeZoneID: "America/Chicago"))
        try stateStore.update { s in
            s.lastSync = StoredLastSync(atUnixSeconds: lastSyncTime, battery: 80, batteryAtUnixSeconds: lastSyncTime, rows: 100)
        }
        let controller = try AndroidSyncController(
            storageDir: tempDir.path,
            dbPath: tempDir.appendingPathComponent("ring-p16.db").path,
            timeZone: tz,
            radio: DummyIdleRadio(),
            use24HourClock: true,
            locale: Locale(identifier: "en-US"),
            now: { Date(timeIntervalSince1970: nowSec) }
        )
        _ = AndroidSettingsBuilder.buildSnapshot(
            storageDir: tempDir.path, appVersion: "0.7.5", buildNumber: "1",
            use24HourClock: false, phoneUseImperial: false, localeID: "en-GB",
            liveController: controller
        )
        let afterUK = controller.statusSnapshot()
        XCTAssertTrue(
            afterUK.lastSyncedText.contains("10 Nov") || afterUK.lastSyncedText.contains("10:15"),
            "Expected en-GB locale formatting propagated via buildSnapshot: \(afterUK.lastSyncedText)"
        )
    }

    // MARK: - 15. Round 2 Point 1: Privacy marker `raavu-privacy-on` + identical Swift/Kotlin truth table

    func testPrivacyMarkerOrderAndExactTruthTableWithMissingSettingsMisspelledFlagAndFloatSchema() throws {
        let dir = tempDir.appendingPathComponent("r2-p1", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let settingsURL = try AndroidSettingsStore.fileURL(in: dir.path)
        let markerURL = try AndroidSettingsStore.privacyMarkerURL(in: dir.path)
        let dbURL = dir.appendingPathComponent("sample-r2p1.db")
        XCTAssertTrue(SampleDatabase.seed(atPath: dbURL.path, throughDay: "2026-11-16").ok)
        let tz = "America/Chicago"
        let morningUnix = try unixSeconds(year: 2026, month: 11, day: 16, hour: 8, minute: 30, timeZoneID: tz)

        // First start: no settings file and no marker -> not covered.
        XCTAssertFalse(AndroidSettingsStore.read(storageDir: dir.path).effectiveSettings.privacyMode)
        XCTAssertFalse(FileManager.default.fileExists(atPath: markerURL.path))

        // Turn Privacy mode ON -> creates raavu-privacy-on AND writes raavu-settings.json.
        let savedOn = try AndroidSettingsStore.update(storageDir: dir.path) { $0.privacyMode = true }
        XCTAssertTrue(savedOn.privacyMode)
        XCTAssertTrue(FileManager.default.fileExists(atPath: markerURL.path), "Turning Privacy ON must create raavu-privacy-on")

        // Move ONLY raavu-settings.json aside -> marker keeps readings covered on both Today and Trends!
        let movedAside = dir.appendingPathComponent("moved-aside.json")
        try FileManager.default.moveItem(at: settingsURL, to: movedAside)
        let missingProtected = AndroidSettingsStore.read(storageDir: dir.path)
        XCTAssertEqual(missingProtected, .missingWhileProtected)
        XCTAssertTrue(missingProtected.effectiveSettings.privacyMode)
        let todayMissing = try XCTUnwrap(TodayPageBuilder.build(
            storageDir: dir.path, dbPath: dbURL.path, dayISO: "2026-11-16",
            timeZoneID: tz, nowUnixSeconds: morningUnix, momentNowUnixSeconds: morningUnix,
            heldNeedMinutes: nil, use24HourClock: false, useImperialUnits: false,
            alwaysOpen: false, localeID: "en-US", isSampleData: true
        ).data)
        XCTAssertEqual(todayMissing.emptyState, "privacy_mode")
        XCTAssertNil(todayMissing.hero)
        let trendsMissing = try XCTUnwrap(TrendsPageBuilder.build(
            storageDir: dir.path, dbPath: dbURL.path, rangeDays: 7,
            timeZoneID: tz, nowUnixSeconds: morningUnix,
            use24HourClock: false, useImperialUnits: false, localeID: "en-US", isSampleData: true
        ).data)
        XCTAssertEqual(trendsMissing.emptyState, "privacy_mode")
        XCTAssertNil(trendsMissing.scores)

        // Turning Privacy mode OFF writes settings first, then removes raavu-privacy-on.
        let savedOff = try AndroidSettingsStore.update(storageDir: dir.path) { $0.privacyMode = false }
        XCTAssertFalse(savedOff.privacyMode)
        XCTAssertFalse(FileManager.default.fileExists(atPath: markerURL.path), "Turning Privacy OFF must remove raavu-privacy-on")

        // Shared truth table identical to Kotlin EarlyPrivacyModeReader:
        let corpus: [(label: String, json: String?, marker: Bool, expectedCovered: Bool)] = [
            ("first-start-none", nil, false, false),
            ("missing-with-marker", nil, true, true),
            ("explicit-false-wins-over-marker", #"{"kind":"raavu-android-settings","schema":1,"privacyMode":false}"#, true, false),
            ("explicit-true-wins-without-marker", #"{"kind":"raavu-android-settings","schema":1,"privacyMode":true}"#, false, true),
            ("misspelled-privacyModf-covered", #"{"kind":"raavu-android-settings","schema":1,"privacyModf":true}"#, false, true),
            ("missing-privacyMode-in-schema1-covered", #"{"kind":"raavu-android-settings","schema":1,"compactDashboard":true}"#, false, true),
            ("float-schema-missing-flag-covered", #"{"kind":"raavu-android-settings","schema":1.0,"look":"oops"}"#, false, true),
            ("float-schema-explicit-false-wins", #"{"kind":"raavu-android-settings","schema":1.0,"privacyMode":false,"look":"oops"}"#, true, false),
            ("wrong-type-string-covered", #"{"kind":"raavu-android-settings","schema":1,"privacyMode":"false"}"#, false, true),
            ("newer-schema-missing-flag-covered", #"{"kind":"raavu-android-settings","schema":99,"compactDashboard":true}"#, false, true),
            ("newer-schema-explicit-false-wins", #"{"kind":"raavu-android-settings","schema":99,"privacyMode":false}"#, true, false),
            ("trailing-comma-root-covered", #"{"kind":"raavu-android-settings","schema":1,"privacyMode":false,}"#, false, true),
            ("trailing-comma-array-covered", #"{"kind":"raavu-android-settings","schema":1,"privacyMode":false,"seenFeatures":["a",]}"#, false, true),
            ("single-quotes-covered", "{'kind':'raavu-android-settings','schema':1,'privacyMode':false}", false, true),
            ("unquoted-key-covered", #"{kind:"raavu-android-settings",schema:1,privacyMode:false}"#, false, true),
            ("comment-covered", #"{"kind":"raavu-android-settings","schema":1,"privacyMode":false /* c */}"#, false, true),
            ("duplicate-privacyMode-true-then-false-covered", #"{"kind":"raavu-android-settings","schema":1,"privacyMode":true,"privacyMode":false}"#, false, true),
            ("duplicate-privacyMode-false-then-true-covered", #"{"kind":"raavu-android-settings","schema":1,"privacyMode":false,"privacyMode":true}"#, false, true),
            ("duplicate-privacyMode-escaped-key-covered", #"{"kind":"raavu-android-settings","schema":1,"privacyMode":true,"privacy\u004dode":false}"#, false, true),
            ("malformed-json-covered", "{not json", false, true),
        ]
        for row in corpus {
            try? FileManager.default.removeItem(at: settingsURL)
            try? FileManager.default.removeItem(at: markerURL)
            if let j = row.json {
                try Data(j.utf8).write(to: settingsURL)
            }
            if row.marker {
                try Data().write(to: markerURL)
            }
            let covered = AndroidSettingsStore.read(storageDir: dir.path).effectiveSettings.privacyMode
            XCTAssertEqual(covered, row.expectedCovered, "Truth table mismatch for '\(row.label)'")
        }
    }

    // MARK: - 16. Round 2 Point 2: Safe resetPreservingOld rollback on failed write + mid-reset crash protection

    func testResetPreservingOldRestoresOriginalFileOnFailedWriteAndProtectsMidResetStop() throws {
        let dir = tempDir.appendingPathComponent("r2-p2", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let settingsURL = try AndroidSettingsStore.fileURL(in: dir.path)
        let markerURL = try AndroidSettingsStore.privacyMarkerURL(in: dir.path)
        let damagedBackupURL = AndroidSettingsStore.damagedCopyURL(for: settingsURL)

        let originalJSON = #"{"kind":"raavu-android-settings","schema":1,"privacyMode":true,"look":"oops"}"#
        let originalBytes = Data(originalJSON.utf8)
        try originalBytes.write(to: settingsURL)
        // Ensure marker is absent beforehand to prove resetPreservingOld creates it BEFORE moving the file!
        try? FileManager.default.removeItem(at: markerURL)

        var sawMissingSettingsButActiveMarkerBetweenRenameAndWrite = false
        AndroidSettingsStore.debugBeforeResetWrite = {
            // Simulate a stop/crash right between moving the old file aside and writing the fresh file:
            // At this exact point, raavu-settings.json is moved to .damaged, NO new file exists yet,
            // and raavu-privacy-on MUST already exist on disk so a restart stays covered!
            let settingsGone = !FileManager.default.fileExists(atPath: settingsURL.path)
            let backupPresent = FileManager.default.fileExists(atPath: damagedBackupURL.path)
            let markerPresent = FileManager.default.fileExists(atPath: markerURL.path)
            sawMissingSettingsButActiveMarkerBetweenRenameAndWrite = settingsGone && backupPresent && markerPresent
            throw AndroidSettingsStoreError.ioFailed(
                "Raavu couldn't save your settings on this phone. Check that storage isn't full and try again."
            )
        }
        defer { AndroidSettingsStore.debugBeforeResetWrite = nil }

        let failRes = AndroidSettingsBuilder.applyUpdate(
            storageDir: dir.path,
            patchJSON: #"{"action":"reset_settings","keepSetupCompleted":true}"#
        )
        XCTAssertFalse(failRes.ok, "Simulated reset write failure must fail loudly")
        XCTAssertEqual(failRes.error?.code, "settings_reset_failed")
        XCTAssertFalse(
            failRes.error?.message.localizedCaseInsensitiveContains("errno") == true,
            "Error message must be plain words with no errno: \(failRes.error?.message ?? "")"
        )
        XCTAssertTrue(
            sawMissingSettingsButActiveMarkerBetweenRenameAndWrite,
            "Between rename and write, raavu-privacy-on MUST already protect against a mid-reset stop"
        )
        // After failed write: original file MUST be moved back intact, .damaged cleared, and readings stay covered!
        XCTAssertEqual(try Data(contentsOf: settingsURL), originalBytes, "Failed reset must restore original settings file")
        XCTAssertFalse(FileManager.default.fileExists(atPath: damagedBackupURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: markerURL.path))
        XCTAssertTrue(AndroidSettingsStore.read(storageDir: dir.path).effectiveSettings.privacyMode)

        // Now let reset succeed -> fresh file written with privacyMode:false, .damaged preserved, marker removed!
        AndroidSettingsStore.debugBeforeResetWrite = nil
        let okRes = AndroidSettingsBuilder.applyUpdate(
            storageDir: dir.path,
            patchJSON: #"{"action":"reset_settings","keepSetupCompleted":true}"#
        )
        XCTAssertTrue(okRes.ok)
        XCTAssertEqual(okRes.data?.privacyMode, false)
        XCTAssertEqual(try Data(contentsOf: damagedBackupURL), originalBytes)
        XCTAssertFalse(FileManager.default.fileExists(atPath: markerURL.path), "Successful reset must remove raavu-privacy-on")
    }

    // MARK: - 17. Round 2 Point 4: Wake-up time single source of truth (settings first, sync second, startup reconcile)

    func testWakeUpTimeSettingsFirstNeverDivergesSyncOnFailedSaveAndReconcilesOnRestart() async throws {
        let tz = TimeZone(identifier: "America/Chicago")!

        // Case A: Starting at 06:30 with damaged Look and all 99 .damaged backup slots full,
        // picking 09:00 fails on settings FIRST -> sync state & live controller MUST stay at 06:30!
        let dirA = tempDir.appendingPathComponent("r2-p4-99slots", isDirectory: true)
        try FileManager.default.createDirectory(at: dirA, withIntermediateDirectories: true)
        let settingsURLA = try AndroidSettingsStore.fileURL(in: dirA.path)
        try Data(#"{"kind":"raavu-android-settings","schema":1,"privacyMode":false,"wakeMinute":390,"look":"oops"}"#.utf8)
            .write(to: settingsURLA)
        for n in 1...AndroidSettingsStore.maxBackupCopies {
            try Data("occupied".utf8).write(to: AndroidSettingsStore.damagedCopyURL(for: settingsURLA, number: n))
        }
        let stateStoreA = try AndroidStateStore(storageDir: dirA.path)
        try stateStoreA.update { $0.wakeMinute = 390 }
        let ctrlA = try AndroidSyncController(
            storageDir: dirA.path,
            dbPath: dirA.appendingPathComponent("ring.db").path,
            timeZone: tz,
            radio: DummyIdleRadio()
        )
        XCTAssertEqual(ctrlA.stateStore.state.wakeMinute, 390)

        let failWake = AndroidSettingsBuilder.applyUpdate(
            storageDir: dirA.path,
            patchJSON: #"{"wakeMinute":540}"#,
            liveController: ctrlA
        )
        XCTAssertFalse(failWake.ok)
        XCTAssertEqual(failWake.error?.code, "settings_no_room")
        XCTAssertEqual(AndroidSettingsStore.read(storageDir: dirA.path).effectiveSettings.wakeMinute, 390)
        XCTAssertEqual(ctrlA.stateStore.state.wakeMinute, 390, "Failed settings write must NOT change live controller wakeMinute")
        XCTAssertEqual(try AndroidStateStore(storageDir: dirA.path).state.wakeMinute, 390, "Failed settings write must NOT change disk sync wakeMinute")

        // Case B: Reset ("Start fresh") with an unwritable/corrupt sync file must report failure
        // (no `try?`), save fresh 07:30 in settings, and reconcile sync back to 07:30 on next start!
        let dirB = tempDir.appendingPathComponent("r2-p4-reset", isDirectory: true)
        try FileManager.default.createDirectory(at: dirB, withIntermediateDirectories: true)
        let settingsURLB = try AndroidSettingsStore.fileURL(in: dirB.path)
        let syncURLB = dirB.appendingPathComponent("raavu-sync-state.json")
        try Data(#"{"kind":"raavu-android-settings","schema":1,"privacyMode":false,"wakeMinute":390,"look":"oops"}"#.utf8)
            .write(to: settingsURLB)
        // Put a corrupt sync state file so sync update fails during reset!
        try Data("{corrupt sync state".utf8).write(to: syncURLB)

        let resetFailSync = AndroidSettingsBuilder.applyUpdate(
            storageDir: dirB.path,
            patchJSON: #"{"action":"reset_settings","keepSetupCompleted":true}"#
        )
        XCTAssertFalse(resetFailSync.ok, "Reset must NOT silently hide a failed sync wake-up update via try?")
        XCTAssertEqual(resetFailSync.error?.code, "wake_sync_save_failed")
        XCTAssertTrue(
            resetFailSync.error?.message.contains("will try again at the next sync.") == true,
            "Unexpected wake-sync failure wording: \(resetFailSync.error?.message ?? "nil")"
        )
        XCTAssertTrue(
            resetFailSync.error?.message.contains("is in use.") == true,
            "Expected message to state default wake-up time is in use: \(resetFailSync.error?.message ?? "nil")"
        )
        XCTAssertFalse(
            resetFailSync.error?.message.contains("next time it opens") == true,
            "Wording must state the actual trigger (at the next sync)"
        )
        XCTAssertEqual(
            AndroidSettingsStore.read(storageDir: dirB.path).effectiveSettings.wakeMinute,
            450,
            "Settings file is the truth and now holds default 07:30"
        )

        // Case C: Next start with writable sync state (still holding stale 06:30) reconciles to 07:30!
        try FileManager.default.removeItem(at: syncURLB)
        let staleSync = try AndroidStateStore(storageDir: dirB.path)
        try staleSync.update { $0.wakeMinute = 390 }
        XCTAssertEqual(staleSync.state.wakeMinute, 390)

        let ctrlB = try AndroidSyncController(
            storageDir: dirB.path,
            dbPath: dirB.appendingPathComponent("ring.db").path,
            timeZone: tz,
            radio: DummyIdleRadio()
        )
        XCTAssertEqual(ctrlB.stateStore.state.wakeMinute, 450, "Next start must reconcile sync wakeMinute from raavu-settings.json")
        XCTAssertEqual(ctrlB.effectiveWakeMinute, 450)
        XCTAssertEqual(try AndroidStateStore(storageDir: dirB.path).state.wakeMinute, 450)

        // Case D (Round 3 Point 4): When raavu-sync-state.json CANNOT be rewritten on restart
        // (unwritable directory), AndroidSyncController.init must STILL adopt raavu-settings.json's
        // wakeMinute (09:00 = 540) in memory for sync/todaySyncContext AND surface the continuing
        // write failure via syncProblemText instead of silently swallowing it with try?!
        let dirD = tempDir.appendingPathComponent("r3-p4-unwritable", isDirectory: true)
        try FileManager.default.createDirectory(at: dirD, withIntermediateDirectories: true)
        let dbD = dirD.appendingPathComponent("ring.db").path
        _ = try AndroidRingStore(dbPath: dbD)
        let stateStoreD = try AndroidStateStore(storageDir: dirD.path)
        try stateStoreD.update { $0.wakeMinute = 390 }
        let settingsURLD = try AndroidSettingsStore.fileURL(in: dirD.path)
        try Data(#"{"kind":"raavu-android-settings","schema":1,"privacyMode":false,"wakeMinute":540}"#.utf8)
            .write(to: settingsURLD)
        // Lock directory read-only so atomic temp-file write for raavu-sync-state.json fails!
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: dirD.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dirD.path)
        }
        let ctrlD = try AndroidSyncController(
            storageDir: dirD.path,
            dbPath: dbD,
            timeZone: tz,
            radio: DummyIdleRadio()
        )
        XCTAssertEqual(ctrlD.stateStore.state.wakeMinute, 390, "Disk sync state could not be rewritten while dir is read-only")
        XCTAssertEqual(ctrlD.effectiveWakeMinute, 540, "Sync controller must still adopt raavu-settings.json's 09:00 wake-up time")
        XCTAssertEqual(ctrlD.todaySyncContext().wakeMinute, 540, "todaySyncContext must report authoritative 09:00 wake-up time")
        let statusD = ctrlD.statusSnapshot(timeZone: tz, use24HourClock: false, locale: Locale(identifier: "en-US"))
        XCTAssertFalse(statusD.wakeCopyMatchesSettings, "Mismatched sync copy must report wakeCopyMatchesSettings = false")
        XCTAssertTrue(
            statusD.syncProblemText?.contains("will try again at the next sync.") == true,
            "Continuing sync-state write failure must surface instead of being hidden by try?: \(statusD.syncProblemText ?? "nil")"
        )
        XCTAssertTrue(statusD.syncProblemText?.contains("is in use") == true)
        // Unlocking directory and retrying setWakeMinuteFromSettings(540) persists 540 and clears startup problem!
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dirD.path)
        try ctrlD.setWakeMinuteFromSettings(540)
        XCTAssertEqual(ctrlD.stateStore.state.wakeMinute, 540)
        let statusDRepaired = ctrlD.statusSnapshot(timeZone: tz, use24HourClock: false, locale: Locale(identifier: "en-US"))
        XCTAssertNil(statusDRepaired.syncProblemText)
        XCTAssertTrue(statusDRepaired.wakeCopyMatchesSettings)

        // Case E (Round 3 Point 4 live edit failure): When setWakeMinuteFromSettings fails to write
        // raavu-sync-state.json during a live wakeMinute change, the live controller STILL adopts
        // the new wakeMinute (600 = 10:00) in memory while returning wake_sync_save_failed!
        let dirE = tempDir.appendingPathComponent("r3-p4-live", isDirectory: true)
        try FileManager.default.createDirectory(at: dirE, withIntermediateDirectories: true)
        let dbE = dirE.appendingPathComponent("ring.db").path
        _ = try AndroidRingStore(dbPath: dbE)
        let stateStoreE = try AndroidStateStore(storageDir: dirE.path)
        try stateStoreE.update { $0.wakeMinute = 390 }
        let ctrlE = try AndroidSyncController(
            storageDir: dirE.path,
            dbPath: dbE,
            timeZone: tz,
            radio: DummyIdleRadio()
        )
        // Replace raavu-sync-state.json with a directory AFTER ctrlE opened so its atomic rename fails
        // while raavu-settings.json can still save cleanly!
        let syncURLE = dirE.appendingPathComponent("raavu-sync-state.json")
        try FileManager.default.removeItem(at: syncURLE)
        try FileManager.default.createDirectory(at: syncURLE, withIntermediateDirectories: true)
        let liveFail = AndroidSettingsBuilder.applyUpdate(
            storageDir: dirE.path,
            patchJSON: #"{"wakeMinute":600}"#,
            liveController: ctrlE
        )
        XCTAssertFalse(liveFail.ok)
        XCTAssertEqual(liveFail.error?.code, "wake_sync_save_failed")
        XCTAssertTrue(liveFail.error?.message.contains("will try again at the next sync.") == true)
        XCTAssertTrue(liveFail.error?.message.contains("saved and is in use.") == true)
        XCTAssertEqual(ctrlE.effectiveWakeMinute, 600, "Live sync controller must use newly saved 10:00 wake-up time immediately")
        XCTAssertEqual(ctrlE.todaySyncContext().wakeMinute, 600)

        // Case F (Note B): Sync MUST read wake-up time live from `raavu-settings.json` each time
        // sync runs — NOT only inside `AndroidSyncController.init`. Even when writing sync's own
        // copy (`raavu-sync-state.json`) failed (leaving `stateStore.state.wakeMinute == 540` [09:00])
        // and the SAME controller stays alive (like reopening the app in the same process with
        // RaavuSyncHost's cached status), a pretend-ring sync at 08:00 with `raavu-settings.json`
        // at 06:30 (390) and `lastFullSync` yesterday 20:00 MUST treat 08:00 as past the 06:30 wake
        // time and run a `.full` pull (advancing `lastFullSync` to today 08:00)!
        #if DEBUG
        let dirF = tempDir.appendingPathComponent("r3-p4-live-sync-scope", isDirectory: true)
        try FileManager.default.createDirectory(at: dirF, withIntermediateDirectories: true)
        let dbF = dirF.appendingPathComponent("ring.db").path
        _ = try AndroidRingStore(dbPath: dbF)
        let yesterdayEvening = Date(timeIntervalSince1970: Double(try unixSeconds(
            year: 2026, month: 11, day: 15, hour: 20, minute: 0, timeZoneID: "America/Chicago"
        )))
        let morning8am = Date(timeIntervalSince1970: Double(try unixSeconds(
            year: 2026, month: 11, day: 16, hour: 8, minute: 0, timeZoneID: "America/Chicago"
        )))
        let settingsURLF = try AndroidSettingsStore.fileURL(in: dirF.path)
        try Data(#"{"kind":"raavu-android-settings","schema":1,"privacyMode":false,"wakeMinute":540}"#.utf8)
            .write(to: settingsURLF)
        let ctrlF = try AndroidSyncController(
            storageDir: dirF.path,
            dbPath: dbF,
            timeZone: tz,
            radio: DummyIdleRadio(),
            now: { morning8am }
        )
        _ = ctrlF.setPretendRingMode(enabled: true, fastPace: true)
        _ = ctrlF.resetPretendRing()
        _ = ctrlF.startSearch(timeZone: tz)
        await ctrlF.waitForIdle()
        _ = ctrlF.chooseRing(peripheralID: PretendRingLink.Ring.works.id, confirmed: true, timeZone: tz)
        await ctrlF.waitForIdle()
        // Seed yesterday 20:00 as lastFullSync and stale 09:00 (540) in sync's own state store.
        try ctrlF.stateStore.update { s in
            s.wakeMinute = 540
            s.syncLog.lastFullSync = yesterdayEvening
            s.syncLog.lastGoodSync = yesterdayEvening
        }
        XCTAssertEqual(ctrlF.effectiveWakeMinute, 540)
        // Block raavu-sync-state.json so saving 06:30 (390) fails to update sync's own copy!
        let syncURLF = dirF.appendingPathComponent("raavu-sync-state.json")
        try FileManager.default.removeItem(at: syncURLF)
        try FileManager.default.createDirectory(at: syncURLF, withIntermediateDirectories: true)
        let failF = AndroidSettingsBuilder.applyUpdate(
            storageDir: dirF.path,
            patchJSON: #"{"wakeMinute":390}"#,
            liveController: ctrlF
        )
        XCTAssertFalse(failF.ok)
        XCTAssertEqual(failF.error?.code, "wake_sync_save_failed")
        XCTAssertEqual(ctrlF.stateStore.state.wakeMinute, 540, "Sync's own copy still holds stale 09:00")
        XCTAssertEqual(ctrlF.effectiveWakeMinute, 390, "Live read from raavu-settings.json returns new 06:30")

        // Round 4 Point 4 (Codex 4): First run a sync while raavu-sync-state.json is STILL blocked!
        // `finishSync` must NOT swallow the failed write with `try?`: the problem message stays in
        // view until a later sync writes cleanly!
        _ = ctrlF.startSync(timeZone: tz)
        await ctrlF.waitForIdle()
        let statusWhileStillBlocked = ctrlF.statusSnapshot(timeZone: tz, use24HourClock: false, locale: Locale(identifier: "en-US"))
        XCTAssertFalse(statusWhileStillBlocked.wakeCopyMatchesSettings, "Still-blocked copy must keep wakeCopyMatchesSettings = false")
        XCTAssertTrue(
            statusWhileStillBlocked.syncProblemText?.contains("will try again at the next sync.") == true,
            "Sync finishing with a still-blocked sync-state file must keep the write error visible: \(statusWhileStillBlocked.syncProblemText ?? "nil")"
        )
        XCTAssertEqual(ctrlF.stateStore.state.wakeMinute, 540, "Blocked sync-state copy still holds old 09:00")

        // Now remove the blocking directory (WITHOUT re-initializing ctrlF — same controller in
        // memory!) and run a second sync at 08:00: write works again, message clears, lastFullSync
        // advances to 08:00 (proving `.full` scope from live 06:30), and the copy updates to 390!
        try FileManager.default.removeItem(at: syncURLF)
        _ = ctrlF.startSync(timeZone: tz)
        await ctrlF.waitForIdle()
        let statusAfterRepair = ctrlF.statusSnapshot(timeZone: tz, use24HourClock: false, locale: Locale(identifier: "en-US"))
        XCTAssertTrue(statusAfterRepair.wakeCopyMatchesSettings, "Repaired sync copy must report wakeCopyMatchesSettings = true")
        XCTAssertNil(
            statusAfterRepair.syncProblemText,
            "Write succeeded on second sync so the wake-sync error message must clear"
        )
        XCTAssertEqual(
            ctrlF.stateStore.state.syncLog.lastFullSync,
            morning8am,
            "Sync must use live 06:30 wakeMinute from raavu-settings.json and run a full morning pull at 08:00"
        )
        XCTAssertEqual(ctrlF.stateStore.state.wakeMinute, 390)
        XCTAssertEqual(try AndroidStateStore(storageDir: dirF.path).state.wakeMinute, 390)
        #endif
    }
}
