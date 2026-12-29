import Foundation
import RingDiaryCore
import RingStore

/// JSON event decoder and process-level runtime holding the active `AndroidSyncController` for
/// the JNI bridge (`EngineJNI.swift`), kept in `RaavuEngine` so every JSON entry point is
/// unit-tested directly on macOS, Linux, and Android.
public enum AndroidSyncRuntime {
    private static let lock = NSLock()
    private static var activeController: AndroidSyncController?
    private static var runtimeGeneration: Int64 = 0
    private static var lastConfiguredDBPaths: [String: String] = [:]

    private static func normalizedStorageKey(_ storageDir: String) -> String {
        URL(fileURLWithPath: storageDir.trimmingCharacters(in: .whitespacesAndNewlines), isDirectory: true)
            .standardizedFileURL.path
    }

    /// Configures (or re-configures) the process-level `AndroidSyncController`.
    public static func configure(
        storageDir: String,
        dbPath: String,
        timeZoneID: String,
        use24HourClock: Bool = false,
        localeID: String = "",
        radio: any AndroidRadioTransport,
        onStateChanged: (@Sendable (String) -> Void)?
    ) -> String {
        configureInternal(
            storageDir: storageDir,
            dbPath: dbPath,
            timeZoneID: timeZoneID,
            use24HourClock: use24HourClock,
            localeID: localeID,
            radio: radio,
            onStateChanged: onStateChanged,
            beforeInstall: nil
        )
    }

    static func configureInternal(
        storageDir: String,
        dbPath: String,
        timeZoneID: String,
        use24HourClock: Bool = false,
        localeID: String = "",
        radio: any AndroidRadioTransport,
        onStateChanged: (@Sendable (String) -> Void)?,
        beforeInstall: (() -> Void)?
    ) -> String {
        guard !storageDir.utf8.contains(0), !dbPath.utf8.contains(0) else {
            return EngineBridge.encodeEnvelope(
                EngineEnvelope<SyncStatusSnapshot>.failure(code: "invalid_path", message: "Path contains an embedded NUL byte.")
            )
        }
        let trimmedStorage = storageDir.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedDB = dbPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedStorage.isEmpty, !trimmedDB.isEmpty else {
            return EngineBridge.encodeEnvelope(
                EngineEnvelope<SyncStatusSnapshot>.failure(code: "invalid_path", message: "Storage or database path is empty.")
            )
        }
        guard let zone = EngineBridge.resolveTimeZone(timeZoneID) else {
            return EngineBridge.encodeEnvelope(
                EngineEnvelope<SyncStatusSnapshot>.failure(code: "invalid_timezone", message: "A valid IANA or GMT offset time zone identifier is required.")
            )
        }
        guard (try? DataGate.shared.check()) != nil, !AndroidDeleteAllRuntime.blocksWork else {
            return EngineBridge.encodeEnvelope(
                EngineEnvelope<SyncStatusSnapshot>.failure(code: "deleting", message: AndroidWording.deleteAllWorking)
            )
        }
        AndroidBackupTempCopies.removeAtLaunchOnce()

        let (previous, myGen) = lock.withLock { () -> (AndroidSyncController?, Int64) in
            runtimeGeneration += 1
            lastConfiguredDBPaths[normalizedStorageKey(trimmedStorage)] = trimmedDB
            let current = activeController
            activeController = nil
            return (current, runtimeGeneration)
        }
        _ = previous?.cancelSync()

        // Guard late callbacks emitted by retired controllers during/after forced reconfiguration.
        let stateCallback: (@Sendable (SyncStatusSnapshot) -> Void)? = onStateChanged.map { emit in
            { @Sendable snapshot in
                let isActive = lock.withLock { runtimeGeneration == myGen }
                guard isActive else { return }
                emit(EngineBridge.encodeEnvelope(EngineEnvelope.success(snapshot)))
            }
        }
        do {
            let controller = try AndroidSyncController(
                storageDir: trimmedStorage,
                dbPath: trimmedDB,
                timeZone: zone,
                radio: radio,
                use24HourClock: use24HourClock,
                locale: AndroidWording.resolveLocale(localeID),
                onStateChanged: stateCallback
            )
            beforeInstall?()
            let installed = lock.withLock { () -> Bool in
                guard runtimeGeneration == myGen,
                      (try? DataGate.shared.check()) != nil,
                      !AndroidDeleteAllRuntime.blocksWork else { return false }
                activeController = controller
                return true
            }
            if !installed {
                _ = controller.cancelSync()
                return EngineBridge.encodeEnvelope(
                    EngineEnvelope<SyncStatusSnapshot>.failure(
                        code: "superseded",
                        message: "Configuration was superseded by a newer request."
                    )
                )
            }
            return EngineBridge.encodeEnvelope(EngineEnvelope.success(controller.statusSnapshot()))
        } catch let storeErr as AndroidStateStoreError {
            let code: String
            switch storeErr {
            case .newerVersion: code = "newer_format"
            case .invalidPath: code = "invalid_path"
            case .corrupt, .ioFailed, .missingPhoneBindingTag, .bindingTagMismatch: code = "state_store_error"
            }
            return EngineBridge.encodeEnvelope(
                EngineEnvelope<SyncStatusSnapshot>.failure(code: code, message: storeErr.description)
            )
        } catch {
            return EngineBridge.encodeEnvelope(
                EngineEnvelope<SyncStatusSnapshot>.failure(code: "configure_failed", message: String(describing: error))
            )
        }
    }

    public static func resetForTests() {
        let prev = lock.withLock { () -> AndroidSyncController? in
            runtimeGeneration += 1
            let current = activeController
            activeController = nil
            return current
        }
        _ = prev?.cancelSync()
    }

    /// Cancels and closes the active controller matching `storageDir` for Delete all my data (D8).
    public static func closeForDeletion(storageDir: String) async {
        let key = normalizedStorageKey(storageDir)
        let prev: AndroidSyncController? = lock.withLock {
            runtimeGeneration += 1
            lastConfiguredDBPaths.removeValue(forKey: key)
            let current = activeController
            activeController = nil
            return current
        }
        await prev?.closeForDeletion()
    }

    static func activeControllerFor(storageDir: String) -> AndroidSyncController? {
        lock.withLock {
            guard let ctrl = activeController,
                  ctrl.stateStore.fileURL.deletingLastPathComponent().path == URL(fileURLWithPath: storageDir).path else {
                return nil
            }
            return ctrl
        }
    }

    public static func todayPageJSON(
        storageDir: String,
        dbPath: String,
        dayISO: String,
        timeZoneID: String,
        nowUnixSeconds: Int64,
        momentNowUnixSeconds: Int64,
        heldNeedMinutes: Int?,
        holdEmptyNeed: Bool = false,
        use24HourClock: Bool,
        useImperialUnits: Bool,
        alwaysOpen: Bool,
        localeID: String = "",
        isSampleData: Bool = false,
        installedBuild: String = ""
    ) -> String {
        let live = lock.withLock { activeController }
        let env = TodayPageBuilder.build(
            storageDir: storageDir,
            dbPath: dbPath,
            dayISO: dayISO,
            timeZoneID: timeZoneID,
            nowUnixSeconds: nowUnixSeconds,
            momentNowUnixSeconds: momentNowUnixSeconds,
            heldNeedMinutes: heldNeedMinutes,
            holdEmptyNeed: holdEmptyNeed,
            use24HourClock: use24HourClock,
            useImperialUnits: useImperialUnits,
            alwaysOpen: alwaysOpen,
            localeID: localeID,
            isSampleData: isSampleData,
            installedBuild: installedBuild,
            liveController: live
        )
        return EngineBridge.encodeEnvelope(env)
    }

    public static func toggleCardFoldJSON(storageDir: String, cardKey: String) -> String {
        let env = TodayPageBuilder.toggleCardFold(storageDir: storageDir, cardKey: cardKey)
        return EngineBridge.encodeEnvelope(env)
    }

    public static func trendsPageJSON(
        storageDir: String,
        dbPath: String,
        rangeDays: Int,
        timeZoneID: String,
        nowUnixSeconds: Int64,
        use24HourClock: Bool,
        useImperialUnits: Bool,
        localeID: String = "",
        isSampleData: Bool = false
    ) -> String {
        let live = lock.withLock { activeController }
        let env = TrendsPageBuilder.build(
            storageDir: storageDir,
            dbPath: dbPath,
            rangeDays: rangeDays,
            timeZoneID: timeZoneID,
            nowUnixSeconds: nowUnixSeconds,
            use24HourClock: use24HourClock,
            useImperialUnits: useImperialUnits,
            localeID: localeID,
            isSampleData: isSampleData,
            liveController: live
        )
        return EngineBridge.encodeEnvelope(env)
    }

    public static func markWeekSeenJSON(storageDir: String, weekEnd: String) -> String {
        guard !storageDir.utf8.contains(0), !weekEnd.utf8.contains(0) else {
            return EngineBridge.encodeEnvelope(
                EngineEnvelope<MarkWeekSeenPayload>.failure(code: "invalid_path", message: "Path or week end contains an embedded NUL byte.")
            )
        }
        guard (try? DataGate.shared.check()) != nil, !AndroidDeleteAllRuntime.blocksWork else {
            return EngineBridge.encodeEnvelope(
                EngineEnvelope<MarkWeekSeenPayload>.failure(code: "deleting", message: AndroidWording.deleteAllWorking)
            )
        }
        let trimmedWeek = weekEnd.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedWeek.isEmpty else {
            return EngineBridge.encodeEnvelope(
                EngineEnvelope<MarkWeekSeenPayload>.failure(code: "invalid_day", message: "Week end must use YYYY-MM-DD format.")
            )
        }
        if let ctrl = activeControllerFor(storageDir: storageDir) {
            let saved = ctrl.markWeekSeen(trimmedWeek)
            return EngineBridge.encodeEnvelope(EngineEnvelope.success(MarkWeekSeenPayload(weekEnd: trimmedWeek, saved: saved)))
        }
        do {
            let store = try AndroidStateStore(storageDir: storageDir)
            try store.update { s in s.seenWeekEnd = trimmedWeek }
            return EngineBridge.encodeEnvelope(EngineEnvelope.success(MarkWeekSeenPayload(weekEnd: trimmedWeek, saved: true)))
        } catch {
            return EngineBridge.encodeEnvelope(
                EngineEnvelope<MarkWeekSeenPayload>.failure(code: "state_store_error", message: String(describing: error))
            )
        }
    }

    public static func setLoggingPreferencesJSON(
        hrIntervalMinutes: Int?,
        spo2Enabled: Bool?,
        stressEnabled: Bool?
    ) -> String {
        guard let controller = lock.withLock({ activeController }) else {
            return notConfiguredJSON()
        }
        return EngineBridge.encodeEnvelope(
            EngineEnvelope.success(
                controller.setLoggingPreferences(
                    hrIntervalMinutes: hrIntervalMinutes,
                    spo2Enabled: spo2Enabled,
                    stressEnabled: stressEnabled
                )
            )
        )
    }

    public static func turnOnLoggingJSON(timeZoneID: String) -> String {
        guard let controller = lock.withLock({ activeController }) else {
            return notConfiguredJSON()
        }
        guard let zone = EngineBridge.resolveTimeZone(timeZoneID) else {
            return invalidTimeZoneJSON()
        }
        return EngineBridge.encodeEnvelope(
            EngineEnvelope.success(controller.turnOnLogging(timeZone: zone))
        )
    }

    public static func ringBatteryJSON(
        storageDir: String,
        dbPath: String,
        timeZoneID: String,
        nowUnixSeconds: Int64,
        use24HourClock: Bool,
        localeID: String = ""
    ) -> String {
        let live = lock.withLock { activeController }
        let env = RingBatteryBuilder.fetch(
            storageDir: storageDir,
            dbPath: dbPath,
            timeZoneID: timeZoneID,
            nowUnixSeconds: nowUnixSeconds,
            use24HourClock: use24HourClock,
            localeID: localeID,
            liveController: live
        )
        return EngineBridge.encodeEnvelope(env)
    }

    public static func settingsSnapshotJSON(
        storageDir: String,
        appVersion: String,
        buildNumber: String,
        use24HourClock: Bool,
        phoneUseImperial: Bool,
        localeID: String = "",
        timeZoneID: String = ""
    ) -> String {
        let (live, fallbackDB) = lock.withLock {
            (activeController, lastConfiguredDBPaths[normalizedStorageKey(storageDir)])
        }
        let env = AndroidSettingsBuilder.buildSnapshot(
            storageDir: storageDir,
            appVersion: appVersion,
            buildNumber: buildNumber,
            use24HourClock: use24HourClock,
            phoneUseImperial: phoneUseImperial,
            localeID: localeID,
            timeZoneID: timeZoneID,
            liveController: live,
            fallbackDBPath: fallbackDB
        )
        return EngineBridge.encodeEnvelope(env)
    }

    // MARK: - Part 4b Backup, Restore & Delete All entry points

    public static func checkBackupFolderJSON(
        storageDir: String,
        dbPath: String,
        folderUri: String,
        folderName: String,
        timeZoneID: String,
        folderAccess: any PhoneBackupFolderAccess
    ) -> String {
        let live = lock.withLock { activeController }
        let env = AndroidBackupRuntime.checkAndSelectFolder(
            storageDir: storageDir,
            dbPath: dbPath,
            folderUri: folderUri,
            folderName: folderName,
            timeZoneID: timeZoneID,
            folderAccess: folderAccess,
            liveController: live
        )
        return EngineBridge.encodeEnvelope(env)
    }

    public static func stopBackupsJSON(storageDir: String) -> String {
        EngineBridge.encodeEnvelope(AndroidBackupRuntime.stopBackups(storageDir: storageDir))
    }

    public static func runBackupJSON(
        storageDir: String,
        dbPath: String,
        expectedFolderUri: String? = nil,
        timeZoneID: String,
        use24HourClock: Bool,
        localeID: String,
        keyBytes: Data,
        saltBytes: Data,
        rounds: UInt32,
        folderAccess: any PhoneBackupFolderAccess,
        sealer: any BackupSealer
    ) -> String {
        let live = lock.withLock { activeController }
        let env = AndroidBackupRuntime.runBackup(
            storageDir: storageDir,
            dbPath: dbPath,
            expectedFolderUri: expectedFolderUri,
            timeZoneID: timeZoneID,
            use24HourClock: use24HourClock,
            localeID: localeID,
            keyBytes: keyBytes,
            saltBytes: saltBytes,
            rounds: rounds,
            folderAccess: folderAccess,
            sealer: sealer,
            liveController: live
        )
        return EngineBridge.encodeEnvelope(env)
    }

    public static func inspectBackupFileJSON(path: String) -> String {
        EngineBridge.encodeEnvelope(AndroidBackupRuntime.inspectBackupFile(atPath: path))
    }

    public static func restoreBackupJSON(
        storageDir: String,
        dbPath: String,
        sourcePath: String,
        timeZoneID: String,
        keyBytes: Data?,
        sealer: (any BackupSealer)?
    ) -> String {
        let live = lock.withLock { activeController }
        let env = AndroidBackupRuntime.restoreBackup(
            storageDir: storageDir,
            dbPath: dbPath,
            sourcePath: sourcePath,
            timeZoneID: timeZoneID,
            keyBytes: keyBytes,
            sealer: sealer,
            liveController: live
        )
        return EngineBridge.encodeEnvelope(env)
    }

    public static func deleteAllStatusJSON(
        storageDir: String,
        dbPath: String = "",
        extraTempDirs: [URL] = []
    ) -> String {
        AndroidDeleteAllRuntime.statusJSON(storageDir: storageDir, dbPath: dbPath, extraTempDirs: extraTempDirs)
    }

    public static func deleteAllActionJSON(
        storageDir: String,
        dbPath: String,
        action: String,
        extraTempDirs: [URL] = [],
        callbacks: DeleteAllPlatformCallbacks
    ) -> String {
        AndroidDeleteAllRuntime.performActionJSON(
            storageDir: storageDir,
            dbPath: dbPath,
            action: action,
            extraTempDirs: extraTempDirs,
            callbacks: callbacks
        )
    }

    public static func updateSettingsJSON(
        storageDir: String,
        patchJSON: String
    ) -> String {
        let (live, fallbackDB) = lock.withLock {
            (activeController, lastConfiguredDBPaths[normalizedStorageKey(storageDir)])
        }
        let env = AndroidSettingsBuilder.applyUpdate(
            storageDir: storageDir,
            patchJSON: patchJSON,
            liveController: live,
            fallbackDBPath: fallbackDB
        )
        return EngineBridge.encodeEnvelope(env)
    }

    public static func sleepTimeChoicesJSON(
        storageDir: String,
        dbPath: String,
        dayISO: String,
        use24HourClock: Bool
    ) -> String {
        let live = lock.withLock { activeController }
        let env = AndroidSettingsBuilder.sleepTimeChoices(
            storageDir: storageDir,
            dbPath: dbPath,
            dayISO: dayISO,
            use24HourClock: use24HourClock,
            liveController: live
        )
        return EngineBridge.encodeEnvelope(env)
    }

    public static func correctSleepTimesJSON(
        storageDir: String,
        dbPath: String,
        dayISO: String,
        startISO: String?,
        endISO: String?,
        resetToRing: Bool,
        use24HourClock: Bool
    ) -> String {
        let live = lock.withLock { activeController }
        let env = AndroidSettingsBuilder.correctSleepTimes(
            storageDir: storageDir,
            dbPath: dbPath,
            dayISO: dayISO,
            startISO: startISO,
            endISO: endISO,
            resetToRing: resetToRing,
            use24HourClock: use24HourClock,
            liveController: live
        )
        return EngineBridge.encodeEnvelope(env)
    }

    public static func syncStatusJSON(
        timeZoneID: String? = nil,
        use24HourClock: Bool? = nil,
        localeID: String? = nil
    ) -> String {
        guard let controller = lock.withLock({ activeController }) else {
            return notConfiguredJSON()
        }
        let zone = timeZoneID.flatMap { $0.isEmpty ? nil : EngineBridge.resolveTimeZone($0) }
        let loc = localeID.flatMap { $0.isEmpty ? nil : AndroidWording.resolveLocale($0) }
        return EngineBridge.encodeEnvelope(
            EngineEnvelope.success(
                controller.statusSnapshot(timeZone: zone, use24HourClock: use24HourClock, locale: loc)
            )
        )
    }

    public static func startSearchJSON(timeZoneID: String) -> String {
        guard let controller = lock.withLock({ activeController }) else {
            return notConfiguredJSON()
        }
        guard let zone = EngineBridge.resolveTimeZone(timeZoneID) else {
            return invalidTimeZoneJSON()
        }
        return EngineBridge.encodeEnvelope(EngineEnvelope.success(controller.startSearch(timeZone: zone)))
    }

    public static func chooseRingJSON(peripheralID: String, confirmed: Bool, timeZoneID: String) -> String {
        guard let controller = lock.withLock({ activeController }) else {
            return notConfiguredJSON()
        }
        guard let zone = EngineBridge.resolveTimeZone(timeZoneID) else {
            return invalidTimeZoneJSON()
        }
        guard let uuid = UUID(uuidString: peripheralID.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            return EngineBridge.encodeEnvelope(
                EngineEnvelope<SyncStatusSnapshot>.failure(code: "invalid_peripheral_id", message: "Peripheral ID must be a valid UUID.")
            )
        }
        return EngineBridge.encodeEnvelope(
            EngineEnvelope.success(controller.chooseRing(peripheralID: uuid, confirmed: confirmed, timeZone: zone))
        )
    }

    public static func cancelChoosingJSON() -> String {
        guard let controller = lock.withLock({ activeController }) else {
            return notConfiguredJSON()
        }
        return EngineBridge.encodeEnvelope(EngineEnvelope.success(controller.cancelChoosing()))
    }

    public static func startSyncJSON(timeZoneID: String) -> String {
        guard let controller = lock.withLock({ activeController }) else {
            return notConfiguredJSON()
        }
        guard let zone = EngineBridge.resolveTimeZone(timeZoneID) else {
            return invalidTimeZoneJSON()
        }
        return EngineBridge.encodeEnvelope(EngineEnvelope.success(controller.startSync(timeZone: zone)))
    }

    public static func cancelSyncJSON() -> String {
        guard let controller = lock.withLock({ activeController }) else {
            return notConfiguredJSON()
        }
        return EngineBridge.encodeEnvelope(EngineEnvelope.success(controller.cancelSync()))
    }

    public static func forgetRingJSON(timeZoneID: String) -> String {
        guard let controller = lock.withLock({ activeController }) else {
            return notConfiguredJSON()
        }
        guard let zone = EngineBridge.resolveTimeZone(timeZoneID) else {
            return invalidTimeZoneJSON()
        }
        return EngineBridge.encodeEnvelope(EngineEnvelope.success(controller.forgetRing(timeZone: zone)))
    }

    public static func handleRadioEventJSON(_ json: String) -> Bool {
        guard let controller = lock.withLock({ activeController }),
              let event = decodeRadioEvent(json) else {
            return false
        }
        controller.handleRadioEvent(event)
        return true
    }

    public static func handleRadioPacket(
        connGen: Int64,
        channel: Int32,
        bytes: [UInt8],
        receivedAtUnixMs: Int64 = -1,
        utcOffsetSeconds: Int = 0
    ) -> Bool {
        guard let controller = lock.withLock({ activeController }),
              let parsedChannel = RadioPacketChannel(rawValue: channel) else {
            return false
        }
        controller.handleRadioPacket(
            connGen: connGen,
            channel: parsedChannel,
            bytes: bytes,
            receivedAtUnixMs: receivedAtUnixMs,
            utcOffsetSeconds: utcOffsetSeconds
        )
        return true
    }

    #if DEBUG
    public static func setPretendRingModeJSON(enabled: Bool, fastPace: Bool) -> String {
        guard let controller = lock.withLock({ activeController }) else {
            return notConfiguredJSON()
        }
        return EngineBridge.encodeEnvelope(
            EngineEnvelope.success(controller.setPretendRingMode(enabled: enabled, fastPace: fastPace))
        )
    }

    public static func resetPretendRingJSON() -> String {
        guard let controller = lock.withLock({ activeController }) else {
            return notConfiguredJSON()
        }
        return EngineBridge.encodeEnvelope(EngineEnvelope.success(controller.resetPretendRing()))
    }
    #endif

    // MARK: - Wire JSON codecs for Kotlin <-> Swift radio events & snapshots

    private struct WireRadioEvent: Decodable {
        let type: String
        let scanId: Int64?
        let connGen: Int64?
        let opId: Int64?
        let peripheralId: String?
        let name: String?
        let rssi: Int?
        let manufacturerDataBase64: String?
        let error: String?
        let reason: String?
        let retryAfterSeconds: Int?
        let isOn: Bool?
    }

    public static func decodeRadioEvent(_ json: String) -> RadioEvent? {
        guard let data = json.data(using: .utf8),
              let wire = try? JSONDecoder().decode(WireRadioEvent.self, from: data) else {
            return nil
        }
        switch wire.type {
        case "scanResult":
            guard let scanId = wire.scanId,
                  let idStr = wire.peripheralId,
                  let uuid = UUID(uuidString: idStr),
                  let rssi = wire.rssi else {
                return nil
            }
            let mfgBytes: [UInt8]? = wire.manufacturerDataBase64.flatMap { Data(base64Encoded: $0).map { [UInt8]($0) } }
            return .scanResult(scanID: scanId, peripheralID: uuid, name: wire.name, rssi: rssi, manufacturerData: mfgBytes)
        case "scanFailed":
            guard let scanId = wire.scanId else { return nil }
            return .scanFailed(scanID: scanId, error: wire.error ?? "unknown")
        case "scanThrottled":
            guard let scanId = wire.scanId else { return nil }
            return .scanThrottled(scanID: scanId, retryAfterSeconds: wire.retryAfterSeconds ?? 30)
        case "connected":
            guard let connGen = wire.connGen else { return nil }
            return .connected(connGen: connGen)
        case "connectFailed":
            guard let connGen = wire.connGen else { return nil }
            return .connectFailed(connGen: connGen, error: wire.error ?? "unknown")
        case "discovered":
            guard let connGen = wire.connGen else { return nil }
            return .discovered(connGen: connGen)
        case "discoveryFailed":
            guard let connGen = wire.connGen else { return nil }
            return .discoveryFailed(connGen: connGen, error: wire.error ?? "unknown")
        case "unexpectedBonding":
            guard let connGen = wire.connGen else { return nil }
            return .unexpectedBonding(connGen: connGen)
        case "writeCompleted":
            guard let connGen = wire.connGen, let opId = wire.opId else { return nil }
            return .writeCompleted(connGen: connGen, opID: opId, error: wire.error)
        case "disconnected":
            guard let connGen = wire.connGen else { return nil }
            return .disconnected(connGen: connGen, reason: wire.reason)
        case "bluetoothStateChanged":
            guard let isOn = wire.isOn else { return nil }
            return .bluetoothStateChanged(isOn: isOn)
        case "permissionRevoked":
            return .permissionRevoked
        default:
            return nil
        }
    }

    private struct WireHeldDevice: Decodable {
        let peripheralId: String
        let name: String?
        let isConnected: Bool
        let isBonded: Bool
    }

    private struct WireRadioState: Decodable {
        let bluetoothSupported: Bool
        let bluetoothOn: Bool
        let scanPermissionGranted: Bool
        let connectPermissionGranted: Bool
        let phoneBindingTag: String?
        let phoneIdentityError: String?
        let heldDevices: [WireHeldDevice]
    }

    public static func decodeRadioStateSnapshot(_ json: String) -> RadioStateSnapshot {
        guard let data = json.data(using: .utf8),
              let wire = try? JSONDecoder().decode(WireRadioState.self, from: data) else {
            return RadioStateSnapshot(
                bluetoothSupported: false,
                bluetoothOn: false,
                scanPermissionGranted: false,
                connectPermissionGranted: false,
                phoneBindingTag: nil,
                phoneIdentityError: "Could not decode Android radio state.",
                heldDevices: []
            )
        }
        let held: [RadioHeldDevice] = wire.heldDevices.compactMap { item in
            guard let uuid = UUID(uuidString: item.peripheralId) else { return nil }
            return RadioHeldDevice(
                peripheralID: uuid,
                name: item.name,
                isConnected: item.isConnected,
                isBonded: item.isBonded
            )
        }
        return RadioStateSnapshot(
            bluetoothSupported: wire.bluetoothSupported,
            bluetoothOn: wire.bluetoothOn,
            scanPermissionGranted: wire.scanPermissionGranted,
            connectPermissionGranted: wire.connectPermissionGranted,
            phoneBindingTag: wire.phoneBindingTag,
            phoneIdentityError: wire.phoneIdentityError,
            heldDevices: held
        )
    }

    private static func notConfiguredJSON() -> String {
        EngineBridge.encodeEnvelope(
            EngineEnvelope<SyncStatusSnapshot>.failure(code: "not_configured", message: "Sync bridge has not been configured yet.")
        )
    }

    private static func invalidTimeZoneJSON() -> String {
        EngineBridge.encodeEnvelope(
            EngineEnvelope<SyncStatusSnapshot>.failure(code: "invalid_timezone", message: "A valid IANA or GMT offset time zone identifier is required.")
        )
    }
}
