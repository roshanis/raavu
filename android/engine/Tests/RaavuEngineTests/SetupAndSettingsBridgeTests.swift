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

        // Damaged file: untouched on read, visible problem notice, and copied to .damaged ONLY on explicit save.
        let settingsURL = try AndroidSettingsStore.fileURL(in: tempDir.path)
        let corruptBytes = Data("{not valid json".utf8)
        try corruptBytes.write(to: settingsURL)

        let damagedState = AndroidSettingsStore.read(storageDir: tempDir.path)
        XCTAssertEqual(damagedState.problemCode, "damaged")
        XCTAssertNotNil(damagedState.problemMessage)
        XCTAssertTrue(damagedState.canSave)
        XCTAssertEqual(try Data(contentsOf: settingsURL), corruptBytes, "Read must never overwrite a damaged file")
        XCTAssertFalse(FileManager.default.fileExists(atPath: AndroidSettingsStore.damagedCopyURL(for: settingsURL, number: 1).path))

        _ = try AndroidSettingsStore.update(storageDir: tempDir.path) { $0.compactDashboard = true }
        let damagedCopy = AndroidSettingsStore.damagedCopyURL(for: settingsURL, number: 1)
        XCTAssertEqual(try Data(contentsOf: damagedCopy), corruptBytes, "Explicit save must preserve damaged copy first")
        XCTAssertEqual(AndroidSettingsStore.read(storageDir: tempDir.path).effectiveSettings.compactDashboard, true)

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

    func testAndroidFeatureTourMatchesOnlyShippedAndroid075Features() {
        XCTAssertEqual(AndroidFeatureTour.pages.count, 4)
        XCTAssertGreaterThanOrEqual(AndroidFeatureTour.all.count, 9)

        let forbiddenTerms = [
            "check-in", "Morning check-in", "Daily tags", "Experiments", "Ask Raavu",
            "Widgets", "Home Screen", "Lock Screen", "Reminders", "Dream diary",
            "Apple Health", "App lock", "Face ID", "Touch ID", "doctor",
            "All your days", "Ring nearby", "Setup check", "Your backups", "backup",
            "iPhone", "iOS", "iCloud", "Files app", "Control Center"
        ]
        for page in AndroidFeatureTour.pages {
            for item in page.features {
                let combined = [page.title, item.title, item.line, item.place].joined(separator: " ")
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

    func testAllBridgePayloadsContainZeroForbiddenIPhoneOrIOSWording() throws {
        #if DEBUG
        let dbPath = tempDir.appendingPathComponent("sample-wording-audit.db").path
        XCTAssertTrue(SampleDatabase.seed(atPath: dbPath, throughDay: "2026-11-16").ok)
        let morningSec = try unixSeconds(year: 2026, month: 11, day: 16, hour: 9, minute: 0, timeZoneID: "America/Chicago")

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

        // Also check every SyncProblem text through both AndroidWording.syncProblemText and setupProblemText.
        let allProblems: [SyncProblem] = [
            .bluetoothOff, .bluetoothNotAllowed, .anotherRingPaired, .ringNotRecognised,
            .noRingChosen, .notFound, .partial, .interrupted, .cannotOpenData, .dataFromNewerVersion
        ]
        for p in allProblems {
            if let t = AndroidWording.syncProblemText(for: p) { payloads.append(("syncProblem.\(p)", t)) }
            if let t = AndroidWording.setupProblemText(p) { payloads.append(("setupProblem.\(p)", t)) }
        }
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
            use24HourClock: true, phoneUseImperial: false, localeId: nil,
            dispatch: { _, _, _, _, _, _ in dispatchCalled = true; return "{}" }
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
}
