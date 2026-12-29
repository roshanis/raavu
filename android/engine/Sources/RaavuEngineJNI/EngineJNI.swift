import Foundation
import RaavuEngine
import RingProtocol

/// Pure-Swift JSON dispatch backing the JNI exports so every bridge entry point is directly
/// unit-tested on macOS, Linux, and Android.
public enum EngineJNIDispatch {
    public static func engineInfo() -> String {
        EngineBridge.engineInfoJSON()
    }

    public static func dayScores(dbPath: String, dayISO: String, timeZoneID: String) -> String {
        EngineBridge.dayScoresJSON(dbPath: dbPath, dayISO: dayISO, timeZoneID: timeZoneID)
    }

    public static func todayPage(
        storageDir: String,
        dbPath: String,
        dayISO: String,
        timeZoneID: String,
        nowUnixSeconds: Int64,
        momentNowUnixSeconds: Int64,
        heldNeedMinutes: Int? = nil,
        holdEmptyNeed: Bool = false,
        use24HourClock: Bool,
        useImperialUnits: Bool,
        alwaysOpen: Bool,
        localeID: String = "",
        isSampleData: Bool = false,
        installedBuild: String = ""
    ) -> String {
        AndroidSyncRuntime.todayPageJSON(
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
            installedBuild: installedBuild
        )
    }

    public static func toggleCardFold(storageDir: String, cardKey: String) -> String {
        AndroidSyncRuntime.toggleCardFoldJSON(storageDir: storageDir, cardKey: cardKey)
    }

    public static func trendsPage(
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
        AndroidSyncRuntime.trendsPageJSON(
            storageDir: storageDir,
            dbPath: dbPath,
            rangeDays: rangeDays,
            timeZoneID: timeZoneID,
            nowUnixSeconds: nowUnixSeconds,
            use24HourClock: use24HourClock,
            useImperialUnits: useImperialUnits,
            localeID: localeID,
            isSampleData: isSampleData
        )
    }

    public static func markWeekSeen(storageDir: String, weekEnd: String) -> String {
        AndroidSyncRuntime.markWeekSeenJSON(storageDir: storageDir, weekEnd: weekEnd)
    }

    public static func setLoggingPreferences(
        hrIntervalMinutes: Int?,
        spo2Enabled: Bool?,
        stressEnabled: Bool?
    ) -> String {
        AndroidSyncRuntime.setLoggingPreferencesJSON(
            hrIntervalMinutes: hrIntervalMinutes,
            spo2Enabled: spo2Enabled,
            stressEnabled: stressEnabled
        )
    }

    public static func turnOnLogging(timeZoneID: String) -> String {
        AndroidSyncRuntime.turnOnLoggingJSON(timeZoneID: timeZoneID)
    }

    public static func ringBattery(
        storageDir: String,
        dbPath: String,
        timeZoneID: String,
        nowUnixSeconds: Int64,
        use24HourClock: Bool,
        localeID: String = ""
    ) -> String {
        AndroidSyncRuntime.ringBatteryJSON(
            storageDir: storageDir,
            dbPath: dbPath,
            timeZoneID: timeZoneID,
            nowUnixSeconds: nowUnixSeconds,
            use24HourClock: use24HourClock,
            localeID: localeID
        )
    }

    public static func settingsSnapshot(
        storageDir: String,
        appVersion: String,
        buildNumber: String,
        use24HourClock: Bool,
        phoneUseImperial: Bool,
        localeID: String = ""
    ) -> String {
        AndroidSyncRuntime.settingsSnapshotJSON(
            storageDir: storageDir,
            appVersion: appVersion,
            buildNumber: buildNumber,
            use24HourClock: use24HourClock,
            phoneUseImperial: phoneUseImperial,
            localeID: localeID
        )
    }

    public static func updateSettings(storageDir: String, patchJSON: String) -> String {
        AndroidSyncRuntime.updateSettingsJSON(storageDir: storageDir, patchJSON: patchJSON)
    }

    public static func sleepTimeChoices(
        storageDir: String,
        dbPath: String,
        dayISO: String,
        use24HourClock: Bool
    ) -> String {
        AndroidSyncRuntime.sleepTimeChoicesJSON(
            storageDir: storageDir,
            dbPath: dbPath,
            dayISO: dayISO,
            use24HourClock: use24HourClock
        )
    }

    public static func correctSleepTimes(
        storageDir: String,
        dbPath: String,
        dayISO: String,
        startISO: String?,
        endISO: String?,
        resetToRing: Bool,
        use24HourClock: Bool
    ) -> String {
        AndroidSyncRuntime.correctSleepTimesJSON(
            storageDir: storageDir,
            dbPath: dbPath,
            dayISO: dayISO,
            startISO: startISO,
            endISO: endISO,
            resetToRing: resetToRing,
            use24HourClock: use24HourClock
        )
    }

    public static func syncStatus(
        timeZoneID: String? = nil,
        use24HourClock: Bool? = nil,
        localeID: String? = nil
    ) -> String {
        AndroidSyncRuntime.syncStatusJSON(
            timeZoneID: timeZoneID,
            use24HourClock: use24HourClock,
            localeID: localeID
        )
    }

    public static func startSearch(timeZoneID: String) -> String {
        AndroidSyncRuntime.startSearchJSON(timeZoneID: timeZoneID)
    }

    public static func chooseRing(peripheralID: String, confirmed: Bool, timeZoneID: String) -> String {
        AndroidSyncRuntime.chooseRingJSON(peripheralID: peripheralID, confirmed: confirmed, timeZoneID: timeZoneID)
    }

    public static func cancelChoosing() -> String {
        AndroidSyncRuntime.cancelChoosingJSON()
    }

    public static func startSync(timeZoneID: String) -> String {
        AndroidSyncRuntime.startSyncJSON(timeZoneID: timeZoneID)
    }

    public static func cancelSync() -> String {
        AndroidSyncRuntime.cancelSyncJSON()
    }

    public static func forgetRing(timeZoneID: String) -> String {
        AndroidSyncRuntime.forgetRingJSON(timeZoneID: timeZoneID)
    }

    public static func onRadioEvent(eventJSON: String) -> Bool {
        AndroidSyncRuntime.handleRadioEventJSON(eventJSON)
    }

    public static func onRadioPacket(
        connGen: Int64,
        channel: Int32,
        bytes: [UInt8],
        receivedAtUnixMs: Int64 = -1,
        utcOffsetSeconds: Int = 0
    ) -> Bool {
        AndroidSyncRuntime.handleRadioPacket(
            connGen: connGen,
            channel: channel,
            bytes: bytes,
            receivedAtUnixMs: receivedAtUnixMs,
            utcOffsetSeconds: utcOffsetSeconds
        )
    }

    #if DEBUG
    public static func probeRuntime(storageDir: String) -> String {
        EngineBridge.probeRuntimeJSON(storageDir: storageDir)
    }

    public static func seedSampleDatabase(dbPath: String, dayISO: String) -> String {
        EngineBridge.seedSampleDatabaseJSON(dbPath: dbPath, dayISO: dayISO)
    }

    public static func setPretendRingMode(enabled: Bool, fastPace: Bool) -> String {
        AndroidSyncRuntime.setPretendRingModeJSON(enabled: enabled, fastPace: fastPace)
    }

    public static func resetPretendRing() -> String {
        AndroidSyncRuntime.resetPretendRingJSON()
    }
    #endif
}

/// Platform-neutral JNI string/exception vtable used by both the Android `@_cdecl` exports
/// and host unit tests (`RaavuEngineTests`), so string read failures and pending-exception
/// short-circuiting are tested on the exact same code path that runs on Android.
public struct JNIBridgeEnv {
    public let exceptionCheck: () -> Bool
    public let getStringLength: (OpaquePointer) -> Int32
    public let getStringChars: (OpaquePointer) -> UnsafePointer<UInt16>?
    public let releaseStringChars: (OpaquePointer, UnsafePointer<UInt16>) -> Void
    public let newString: (UnsafePointer<UInt16>?, Int32) -> OpaquePointer?

    public init(
        exceptionCheck: @escaping () -> Bool,
        getStringLength: @escaping (OpaquePointer) -> Int32,
        getStringChars: @escaping (OpaquePointer) -> UnsafePointer<UInt16>?,
        releaseStringChars: @escaping (OpaquePointer, UnsafePointer<UInt16>) -> Void,
        newString: @escaping (UnsafePointer<UInt16>?, Int32) -> OpaquePointer?
    ) {
        self.exceptionCheck = exceptionCheck
        self.getStringLength = getStringLength
        self.getStringChars = getStringChars
        self.releaseStringChars = releaseStringChars
        self.newString = newString
    }
}

/// Shared JNI entry-point logic. Distinguishes failed JNI string reads (`nil`) from empty strings
/// (`""`): on any read failure or pending JNI exception, returns `nil` immediately with the
/// exception untouched and performs no further JNI or engine calls.
public enum JNIBridgeCore {
    public static func readString(from env: JNIBridgeEnv, jstr: OpaquePointer?) -> String? {
        if env.exceptionCheck() { return nil }
        guard let jstr else { return "" }
        let length = Int(env.getStringLength(jstr))
        if env.exceptionCheck() || length < 0 { return nil }
        guard length > 0 else { return "" }
        guard let chars = env.getStringChars(jstr) else {
            return nil
        }
        defer { env.releaseStringChars(jstr, chars) }
        let buffer = UnsafeBufferPointer(start: chars, count: length)
        return String(decoding: buffer, as: UTF16.self)
    }

    public static func makeString(in env: JNIBridgeEnv, string: String) -> OpaquePointer? {
        if env.exceptionCheck() { return nil }
        let units = Array(string.utf16)
        return units.withUnsafeBufferPointer { buffer in
            env.newString(buffer.baseAddress, Int32(buffer.count))
        }
    }

    public static func handleEngineInfo(
        env: JNIBridgeEnv,
        dispatch: () -> String = EngineJNIDispatch.engineInfo
    ) -> OpaquePointer? {
        if env.exceptionCheck() { return nil }
        return makeString(in: env, string: dispatch())
    }

    public static func handleDayScores(
        env: JNIBridgeEnv,
        dbPath: OpaquePointer?,
        dayIso: OpaquePointer?,
        timeZoneId: OpaquePointer?,
        dispatch: (String, String, String) -> String = EngineJNIDispatch.dayScores
    ) -> OpaquePointer? {
        guard let path = readString(from: env, jstr: dbPath),
              let day = readString(from: env, jstr: dayIso),
              let zone = readString(from: env, jstr: timeZoneId) else {
            return nil
        }
        return makeString(in: env, string: dispatch(path, day, zone))
    }

    public static func handleNoArg(
        env: JNIBridgeEnv,
        dispatch: () -> String
    ) -> OpaquePointer? {
        if env.exceptionCheck() { return nil }
        return makeString(in: env, string: dispatch())
    }

    public static func handleSetLoggingPreferences(
        env: JNIBridgeEnv,
        hrIntervalMinutes: Int32,
        spo2State: Int32,
        stressState: Int32,
        dispatch: (Int?, Bool?, Bool?) -> String = EngineJNIDispatch.setLoggingPreferences
    ) -> OpaquePointer? {
        if env.exceptionCheck() { return nil }
        let hr: Int? = hrIntervalMinutes >= 0 ? Int(hrIntervalMinutes) : nil
        let spo2: Bool? = spo2State < 0 ? nil : (spo2State != 0)
        let stress: Bool? = stressState < 0 ? nil : (stressState != 0)
        return makeString(in: env, string: dispatch(hr, spo2, stress))
    }

    public static func handleTrendsPage(
        env: JNIBridgeEnv,
        storageDir: OpaquePointer?,
        dbPath: OpaquePointer?,
        rangeDays: Int,
        timeZoneId: OpaquePointer?,
        nowUnixSeconds: Int64,
        use24HourClock: Bool,
        useImperialUnits: Bool,
        localeId: OpaquePointer? = nil,
        isSampleData: Bool = false,
        dispatch: (String, String, Int, String, Int64, Bool, Bool, String, Bool) -> String = EngineJNIDispatch.trendsPage
    ) -> OpaquePointer? {
        if env.exceptionCheck() { return nil }
        guard let storage = readString(from: env, jstr: storageDir),
              let db = readString(from: env, jstr: dbPath),
              let tz = readString(from: env, jstr: timeZoneId),
              let loc = readString(from: env, jstr: localeId) else {
            return nil
        }
        return makeString(in: env, string: dispatch(storage, db, rangeDays, tz, nowUnixSeconds, use24HourClock, useImperialUnits, loc, isSampleData))
    }

    public static func handleTwoStrings(
        env: JNIBridgeEnv,
        first: OpaquePointer?,
        second: OpaquePointer?,
        dispatch: (String, String) -> String
    ) -> OpaquePointer? {
        if env.exceptionCheck() { return nil }
        guard let a = readString(from: env, jstr: first),
              let b = readString(from: env, jstr: second) else {
            return nil
        }
        return makeString(in: env, string: dispatch(a, b))
    }

    public static func handleSingleString(
        env: JNIBridgeEnv,
        arg: OpaquePointer?,
        dispatch: (String) -> String
    ) -> OpaquePointer? {
        guard let value = readString(from: env, jstr: arg) else {
            return nil
        }
        return makeString(in: env, string: dispatch(value))
    }

    public static func handleChooseRing(
        env: JNIBridgeEnv,
        peripheralId: OpaquePointer?,
        confirmed: Bool,
        timeZoneId: OpaquePointer?,
        dispatch: (String, Bool, String) -> String = EngineJNIDispatch.chooseRing
    ) -> OpaquePointer? {
        guard let id = readString(from: env, jstr: peripheralId),
              let zone = readString(from: env, jstr: timeZoneId) else {
            return nil
        }
        return makeString(in: env, string: dispatch(id, confirmed, zone))
    }

    public static func handleTodayPage(
        env: JNIBridgeEnv,
        storageDir: OpaquePointer?,
        dbPath: OpaquePointer?,
        dayIso: OpaquePointer?,
        timeZoneId: OpaquePointer?,
        nowUnixSeconds: Int64,
        momentNowUnixSeconds: Int64,
        heldNeedMinutes: Int? = nil,
        holdEmptyNeed: Bool = false,
        use24HourClock: Bool,
        useImperialUnits: Bool,
        alwaysOpen: Bool,
        localeId: OpaquePointer? = nil,
        isSampleData: Bool = false,
        installedBuild: OpaquePointer? = nil,
        dispatch: (String, String, String, String, Int64, Int64, Int?, Bool, Bool, Bool, Bool, String, Bool, String) -> String = EngineJNIDispatch.todayPage
    ) -> OpaquePointer? {
        guard let storage = readString(from: env, jstr: storageDir),
              let db = readString(from: env, jstr: dbPath),
              let day = readString(from: env, jstr: dayIso),
              let zone = readString(from: env, jstr: timeZoneId),
              let loc = readString(from: env, jstr: localeId),
              let build = readString(from: env, jstr: installedBuild) else {
            return nil
        }
        return makeString(in: env, string: dispatch(
            storage, db, day, zone,
            nowUnixSeconds, momentNowUnixSeconds, heldNeedMinutes, holdEmptyNeed,
            use24HourClock, useImperialUnits, alwaysOpen, loc, isSampleData, build
        ))
    }

    public static func handleSettingsSnapshot(
        env: JNIBridgeEnv,
        storageDir: OpaquePointer?,
        appVersion: OpaquePointer?,
        buildNumber: OpaquePointer?,
        use24HourClock: Bool,
        phoneUseImperial: Bool,
        localeId: OpaquePointer? = nil,
        dispatch: (String, String, String, Bool, Bool, String) -> String = EngineJNIDispatch.settingsSnapshot
    ) -> OpaquePointer? {
        guard let storage = readString(from: env, jstr: storageDir),
              let ver = readString(from: env, jstr: appVersion),
              let build = readString(from: env, jstr: buildNumber),
              let loc = readString(from: env, jstr: localeId) else {
            return nil
        }
        return makeString(in: env, string: dispatch(storage, ver, build, use24HourClock, phoneUseImperial, loc))
    }

    public static func handleUpdateSettings(
        env: JNIBridgeEnv,
        storageDir: OpaquePointer?,
        patchJson: OpaquePointer?,
        dispatch: (String, String) -> String = EngineJNIDispatch.updateSettings
    ) -> OpaquePointer? {
        guard let storage = readString(from: env, jstr: storageDir),
              let patch = readString(from: env, jstr: patchJson) else {
            return nil
        }
        return makeString(in: env, string: dispatch(storage, patch))
    }

    public static func handleSleepTimeChoices(
        env: JNIBridgeEnv,
        storageDir: OpaquePointer?,
        dbPath: OpaquePointer?,
        dayIso: OpaquePointer?,
        use24HourClock: Bool,
        dispatch: (String, String, String, Bool) -> String = EngineJNIDispatch.sleepTimeChoices
    ) -> OpaquePointer? {
        guard let storage = readString(from: env, jstr: storageDir),
              let db = readString(from: env, jstr: dbPath),
              let day = readString(from: env, jstr: dayIso) else {
            return nil
        }
        return makeString(in: env, string: dispatch(storage, db, day, use24HourClock))
    }

    public static func handleCorrectSleepTimes(
        env: JNIBridgeEnv,
        storageDir: OpaquePointer?,
        dbPath: OpaquePointer?,
        dayIso: OpaquePointer?,
        startIso: OpaquePointer?,
        endIso: OpaquePointer?,
        resetToRing: Bool,
        use24HourClock: Bool,
        dispatch: (String, String, String, String?, String?, Bool, Bool) -> String = EngineJNIDispatch.correctSleepTimes
    ) -> OpaquePointer? {
        guard let storage = readString(from: env, jstr: storageDir),
              let db = readString(from: env, jstr: dbPath),
              let day = readString(from: env, jstr: dayIso),
              let start = readString(from: env, jstr: startIso),
              let end = readString(from: env, jstr: endIso) else {
            return nil
        }
        return makeString(in: env, string: dispatch(
            storage, db, day,
            start.isEmpty ? nil : start,
            end.isEmpty ? nil : end,
            resetToRing, use24HourClock
        ))
    }

    public static func handleRingBattery(
        env: JNIBridgeEnv,
        storageDir: OpaquePointer?,
        dbPath: OpaquePointer?,
        timeZoneId: OpaquePointer?,
        nowUnixSeconds: Int64,
        use24HourClock: Bool,
        localeId: OpaquePointer? = nil,
        dispatch: (String, String, String, Int64, Bool, String) -> String = EngineJNIDispatch.ringBattery
    ) -> OpaquePointer? {
        guard let storage = readString(from: env, jstr: storageDir),
              let db = readString(from: env, jstr: dbPath),
              let zone = readString(from: env, jstr: timeZoneId),
              let loc = readString(from: env, jstr: localeId) else {
            return nil
        }
        return makeString(in: env, string: dispatch(storage, db, zone, nowUnixSeconds, use24HourClock, loc))
    }

    public static func handleSyncStatus(
        env: JNIBridgeEnv,
        timeZoneId: OpaquePointer?,
        use24HourClock: Bool,
        localeId: OpaquePointer?,
        dispatch: (String?, Bool?, String?) -> String = EngineJNIDispatch.syncStatus
    ) -> OpaquePointer? {
        guard let zone = readString(from: env, jstr: timeZoneId),
              let loc = readString(from: env, jstr: localeId) else {
            return nil
        }
        return makeString(
            in: env,
            string: dispatch(zone.isEmpty ? nil : zone, use24HourClock, loc.isEmpty ? nil : loc)
        )
    }

    public static func handleToggleCardFold(
        env: JNIBridgeEnv,
        storageDir: OpaquePointer?,
        cardKey: OpaquePointer?,
        dispatch: (String, String) -> String = EngineJNIDispatch.toggleCardFold
    ) -> OpaquePointer? {
        guard let storage = readString(from: env, jstr: storageDir),
              let key = readString(from: env, jstr: cardKey) else {
            return nil
        }
        return makeString(in: env, string: dispatch(storage, key))
    }

    #if DEBUG
    public static func handleProbeRuntime(
        env: JNIBridgeEnv,
        storageDir: OpaquePointer?,
        dispatch: (String) -> String = EngineJNIDispatch.probeRuntime
    ) -> OpaquePointer? {
        guard let dir = readString(from: env, jstr: storageDir) else {
            return nil
        }
        return makeString(in: env, string: dispatch(dir))
    }

    public static func handleSeedSampleDatabase(
        env: JNIBridgeEnv,
        dbPath: OpaquePointer?,
        dayIso: OpaquePointer?,
        dispatch: (String, String) -> String = EngineJNIDispatch.seedSampleDatabase
    ) -> OpaquePointer? {
        guard let path = readString(from: env, jstr: dbPath),
              let day = readString(from: env, jstr: dayIso) else {
            return nil
        }
        return makeString(in: env, string: dispatch(path, day))
    }
    #endif
}

#if os(Android)
import Android

private func makeBridgeEnv(_ env: UnsafeMutablePointer<JNIEnv?>?) -> JNIBridgeEnv? {
    guard let env, let table = env.pointee?.pointee else { return nil }
    return JNIBridgeEnv(
        exceptionCheck: { table.ExceptionCheck(env) != 0 },
        getStringLength: { jstr in
            Int32(table.GetStringLength(env, UnsafeMutableRawPointer(jstr)))
        },
        getStringChars: { jstr in
            table.GetStringChars(env, UnsafeMutableRawPointer(jstr), nil)
        },
        releaseStringChars: { jstr, chars in
            table.ReleaseStringChars(env, UnsafeMutableRawPointer(jstr), chars)
        },
        newString: { ptr, len in
            table.NewString(env, ptr, jsize(len)).map { OpaquePointer($0) }
        }
    )
}

/// Automatically detaches any Swift/libdispatch thread that attached to the JVM when the thread exits.
private final class JVMThreadAttachment {
    private static let detachKey: pthread_key_t = {
        var key = pthread_key_t()
        pthread_key_create(&key) { rawVM in
            guard let rawVM else { return }
            let vm = rawVM.assumingMemoryBound(to: JavaVM?.self)
            _ = vm.pointee?.pointee.DetachCurrentThread(vm)
        }
        return key
    }()

    static func withEnv<T>(vm: UnsafeMutablePointer<JavaVM?>, _ body: (UnsafeMutablePointer<JNIEnv?>) -> T) -> T? {
        guard let invoke = vm.pointee?.pointee else { return nil }
        var rawEnv: UnsafeMutableRawPointer?
        let status = invoke.GetEnv(vm, &rawEnv, jint(JNI_VERSION_1_6))
        let env: UnsafeMutablePointer<JNIEnv?>
        if status == JNI_OK, let rawEnv {
            env = rawEnv.assumingMemoryBound(to: JNIEnv?.self)
        } else if status == JNI_EDETACHED {
            var attached: UnsafeMutablePointer<JNIEnv?>?
            guard invoke.AttachCurrentThread(vm, &attached, nil) == JNI_OK, let attached else {
                return nil
            }
            _ = pthread_setspecific(detachKey, UnsafeRawPointer(vm))
            env = attached
        } else {
            return nil
        }
        return body(env)
    }
}

/// Bridges `AndroidRadioTransport` calls from Swift's `AndroidRingLink` directly into Kotlin's
/// `RadioBridgeHost` global reference via plain JNI (`CallObjectMethodA` / `CallVoidMethodA`).
private final class JNIRadioTransport: AndroidRadioTransport, @unchecked Sendable {
    private let vm: UnsafeMutablePointer<JavaVM?>
    private let hostGlobalRef: jobject
    private let mQueryStateJson: jmethodID
    private let mStartScan: jmethodID
    private let mStopScan: jmethodID
    private let mConnect: jmethodID
    private let mDiscover: jmethodID
    private let mWrite: jmethodID
    private let mDisconnect: jmethodID
    private let mOnStateChanged: jmethodID

    init?(env: UnsafeMutablePointer<JNIEnv?>, host: jobject) {
        guard let table = env.pointee?.pointee else { return nil }
        var vmPtr: UnsafeMutablePointer<JavaVM?>?
        guard table.GetJavaVM(env, &vmPtr) == JNI_OK, let vmPtr else { return nil }
        guard let globalRef = table.NewGlobalRef(env, host) else { return nil }
        guard let clazz = table.GetObjectClass(env, host) else {
            table.DeleteGlobalRef(env, globalRef)
            return nil
        }
        defer { table.DeleteLocalRef(env, clazz) }

        func find(_ name: String, _ sig: String) -> jmethodID? {
            let mid = name.withCString { n in
                sig.withCString { s in
                    table.GetMethodID(env, clazz, n, s)
                }
            }
            if table.ExceptionCheck(env) != 0 {
                table.ExceptionClear(env)
                return nil
            }
            return mid
        }

        guard let mQueryStateJson = find("queryStateJson", "()Ljava/lang/String;"),
              let mStartScan = find("startScan", "(J)Ljava/lang/String;"),
              let mStopScan = find("stopScan", "(J)V"),
              let mConnect = find("connect", "(JLjava/lang/String;J)Ljava/lang/String;"),
              let mDiscover = find("discover", "(JJ)Ljava/lang/String;"),
              let mWrite = find("write", "(JJLjava/lang/String;Ljava/lang/String;[BJ)Ljava/lang/String;"),
              let mDisconnect = find("disconnect", "(J)V"),
              let mOnStateChanged = find("onStateChanged", "(Ljava/lang/String;)V") else {
            table.DeleteGlobalRef(env, globalRef)
            return nil
        }

        self.vm = vmPtr
        self.hostGlobalRef = globalRef
        self.mQueryStateJson = mQueryStateJson
        self.mStartScan = mStartScan
        self.mStopScan = mStopScan
        self.mConnect = mConnect
        self.mDiscover = mDiscover
        self.mWrite = mWrite
        self.mDisconnect = mDisconnect
        self.mOnStateChanged = mOnStateChanged
    }

    deinit {
        _ = JVMThreadAttachment.withEnv(vm: vm) { env in
            env.pointee?.pointee.DeleteGlobalRef(env, hostGlobalRef)
        }
    }

    private func withLocalFrame<T>(_ capacity: jint = 16, _ body: (UnsafeMutablePointer<JNIEnv?>, JNINativeInterface) -> T) -> T? {
        JVMThreadAttachment.withEnv(vm: vm) { env -> T? in
            guard let table = env.pointee?.pointee else { return nil }
            guard table.PushLocalFrame(env, capacity) == JNI_OK else { return nil }
            defer { _ = table.PopLocalFrame(env, nil) }
            return body(env, table)
        } ?? nil
    }

    private func makeJString(_ text: String, env: UnsafeMutablePointer<JNIEnv?>, table: JNINativeInterface) -> jstring? {
        let units = Array(text.utf16)
        return units.withUnsafeBufferPointer { buf in
            table.NewString(env, buf.baseAddress, jsize(buf.count))
        }
    }

    private func readOptionalJString(_ obj: jobject?, env: UnsafeMutablePointer<JNIEnv?>, table: JNINativeInterface) -> String? {
        guard let obj else { return nil }
        guard let bridgeEnv = makeBridgeEnv(env) else { return nil }
        return JNIBridgeCore.readString(from: bridgeEnv, jstr: OpaquePointer(obj))
    }

    private func clearExceptionIfAny(_ env: UnsafeMutablePointer<JNIEnv?>, table: JNINativeInterface) -> Bool {
        if table.ExceptionCheck(env) != 0 {
            table.ExceptionClear(env)
            return true
        }
        return false
    }

    func queryState() -> RadioStateSnapshot {
        let json: String? = withLocalFrame { env, table in
            let obj = table.CallObjectMethodA(env, hostGlobalRef, mQueryStateJson, nil)
            if clearExceptionIfAny(env, table: table) { return nil }
            return readOptionalJString(obj, env: env, table: table)
        } ?? nil
        guard let json else {
            return RadioStateSnapshot(
                bluetoothSupported: false,
                bluetoothOn: false,
                scanPermissionGranted: false,
                connectPermissionGranted: false,
                phoneBindingTag: nil,
                phoneIdentityError: "Could not query Android radio state over JNI.",
                heldDevices: []
            )
        }
        return AndroidSyncRuntime.decodeRadioStateSnapshot(json)
    }

    func startScan(scanID: Int64) -> String? {
        withLocalFrame { env, table -> String? in
            let args = [jvalue(j: scanID)]
            let obj = args.withUnsafeBufferPointer {
                table.CallObjectMethodA(env, hostGlobalRef, mStartScan, $0.baseAddress)
            }
            if clearExceptionIfAny(env, table: table) { return "jni_host_exception" }
            return readOptionalJString(obj, env: env, table: table)
        } ?? "jni_attach_failed"
    }

    func stopScan(scanID: Int64) {
        _ = withLocalFrame { env, table in
            let args = [jvalue(j: scanID)]
            args.withUnsafeBufferPointer {
                table.CallVoidMethodA(env, hostGlobalRef, mStopScan, $0.baseAddress)
            }
            _ = clearExceptionIfAny(env, table: table)
        }
    }

    func connect(connGen: Int64, peripheralID: UUID, timeoutMs: Int64) -> String? {
        withLocalFrame { env, table -> String? in
            guard let idStr = makeJString(peripheralID.uuidString, env: env, table: table) else {
                return "jni_oom"
            }
            let args = [jvalue(j: connGen), jvalue(l: idStr), jvalue(j: timeoutMs)]
            let obj = args.withUnsafeBufferPointer {
                table.CallObjectMethodA(env, hostGlobalRef, mConnect, $0.baseAddress)
            }
            if clearExceptionIfAny(env, table: table) { return "jni_host_exception" }
            return readOptionalJString(obj, env: env, table: table)
        } ?? "jni_attach_failed"
    }

    func discover(connGen: Int64, timeoutMs: Int64) -> String? {
        withLocalFrame { env, table -> String? in
            let args = [jvalue(j: connGen), jvalue(j: timeoutMs)]
            let obj = args.withUnsafeBufferPointer {
                table.CallObjectMethodA(env, hostGlobalRef, mDiscover, $0.baseAddress)
            }
            if clearExceptionIfAny(env, table: table) { return "jni_host_exception" }
            return readOptionalJString(obj, env: env, table: table)
        } ?? "jni_attach_failed"
    }

    func write(
        connGen: Int64,
        opID: Int64,
        characteristicUUID: String,
        writeKind: WriteKind,
        bytes: [UInt8],
        timeoutMs: Int64
    ) -> String? {
        withLocalFrame { env, table -> String? in
            guard let uuidStr = makeJString(characteristicUUID, env: env, table: table),
                  let kindStr = makeJString(writeKind == .withoutResponse ? "withoutResponse" : "withResponse", env: env, table: table),
                  let jBytes = table.NewByteArray(env, jsize(bytes.count)) else {
                return "jni_oom"
            }
            if !bytes.isEmpty {
                bytes.withUnsafeBytes { raw in
                    if let base = raw.baseAddress?.assumingMemoryBound(to: jbyte.self) {
                        table.SetByteArrayRegion(env, jBytes, 0, jsize(bytes.count), base)
                    }
                }
            }
            if clearExceptionIfAny(env, table: table) { return "jni_byte_copy_failed" }
            let args = [
                jvalue(j: connGen),
                jvalue(j: opID),
                jvalue(l: uuidStr),
                jvalue(l: kindStr),
                jvalue(l: jBytes),
                jvalue(j: timeoutMs),
            ]
            let obj = args.withUnsafeBufferPointer {
                table.CallObjectMethodA(env, hostGlobalRef, mWrite, $0.baseAddress)
            }
            if clearExceptionIfAny(env, table: table) { return "jni_host_exception" }
            return readOptionalJString(obj, env: env, table: table)
        } ?? "jni_attach_failed"
    }

    func disconnect(connGen: Int64) {
        _ = withLocalFrame { env, table in
            let args = [jvalue(j: connGen)]
            args.withUnsafeBufferPointer {
                table.CallVoidMethodA(env, hostGlobalRef, mDisconnect, $0.baseAddress)
            }
            _ = clearExceptionIfAny(env, table: table)
        }
    }

    func notifyStateChanged(_ statusJSON: String) {
        _ = withLocalFrame { env, table in
            guard let jsonStr = makeJString(statusJSON, env: env, table: table) else { return }
            let args = [jvalue(l: jsonStr)]
            args.withUnsafeBufferPointer {
                table.CallVoidMethodA(env, hostGlobalRef, mOnStateChanged, $0.baseAddress)
            }
            _ = clearExceptionIfAny(env, table: table)
        }
    }
}

// MARK: - Release + Debug JNI exports on NativeEngine (exact 14 exports)

@_cdecl("Java_local_example_raavu_engine_NativeEngine_nativeEngineInfo")
public func raavu_nativeEngineInfo(
    env: UnsafeMutablePointer<JNIEnv?>?,
    clazz: jclass?
) -> jstring? {
    guard let bridgeEnv = makeBridgeEnv(env) else { return nil }
    return JNIBridgeCore.handleEngineInfo(env: bridgeEnv).map { UnsafeMutableRawPointer($0) }
}

@_cdecl("Java_local_example_raavu_engine_NativeEngine_nativeDayScores")
public func raavu_nativeDayScores(
    env: UnsafeMutablePointer<JNIEnv?>?,
    clazz: jclass?,
    dbPath: jstring?,
    dayIso: jstring?,
    timeZoneId: jstring?
) -> jstring? {
    guard let bridgeEnv = makeBridgeEnv(env) else { return nil }
    return JNIBridgeCore.handleDayScores(
        env: bridgeEnv,
        dbPath: dbPath.map { OpaquePointer($0) },
        dayIso: dayIso.map { OpaquePointer($0) },
        timeZoneId: timeZoneId.map { OpaquePointer($0) }
    ).map { UnsafeMutableRawPointer($0) }
}

@_cdecl("Java_local_example_raavu_engine_NativeEngine_nativeTodayPage")
public func raavu_nativeTodayPage(
    env: UnsafeMutablePointer<JNIEnv?>?,
    clazz: jclass?,
    storageDir: jstring?,
    dbPath: jstring?,
    dayIso: jstring?,
    timeZoneId: jstring?,
    nowUnixSeconds: jlong,
    momentNowUnixSeconds: jlong,
    heldNeedMinutes: jint,
    use24HourClock: jboolean,
    useImperialUnits: jboolean,
    alwaysOpen: jboolean,
    localeId: jstring?,
    isSampleData: jboolean,
    installedBuild: jstring?
) -> jstring? {
    guard let bridgeEnv = makeBridgeEnv(env) else { return nil }
    let resolvedHeldNeed: Int? = heldNeedMinutes >= 0 ? Int(heldNeedMinutes) : nil
    let holdEmptyNeed: Bool = (heldNeedMinutes == -2)
    return JNIBridgeCore.handleTodayPage(
        env: bridgeEnv,
        storageDir: storageDir.map { OpaquePointer($0) },
        dbPath: dbPath.map { OpaquePointer($0) },
        dayIso: dayIso.map { OpaquePointer($0) },
        timeZoneId: timeZoneId.map { OpaquePointer($0) },
        nowUnixSeconds: Int64(nowUnixSeconds),
        momentNowUnixSeconds: Int64(momentNowUnixSeconds),
        heldNeedMinutes: resolvedHeldNeed,
        holdEmptyNeed: holdEmptyNeed,
        use24HourClock: use24HourClock != 0,
        useImperialUnits: useImperialUnits != 0,
        alwaysOpen: alwaysOpen != 0,
        localeId: localeId.map { OpaquePointer($0) },
        isSampleData: isSampleData != 0,
        installedBuild: installedBuild.map { OpaquePointer($0) }
    ).map { UnsafeMutableRawPointer($0) }
}

@_cdecl("Java_local_example_raavu_engine_NativeEngine_nativeSettingsSnapshot")
public func raavu_nativeSettingsSnapshot(
    env: UnsafeMutablePointer<JNIEnv?>?,
    clazz: jclass?,
    storageDir: jstring?,
    appVersion: jstring?,
    buildNumber: jstring?,
    use24HourClock: jboolean,
    phoneUseImperial: jboolean,
    localeId: jstring?
) -> jstring? {
    guard let bridgeEnv = makeBridgeEnv(env) else { return nil }
    return JNIBridgeCore.handleSettingsSnapshot(
        env: bridgeEnv,
        storageDir: storageDir.map { OpaquePointer($0) },
        appVersion: appVersion.map { OpaquePointer($0) },
        buildNumber: buildNumber.map { OpaquePointer($0) },
        use24HourClock: use24HourClock != 0,
        phoneUseImperial: phoneUseImperial != 0,
        localeId: localeId.map { OpaquePointer($0) }
    ).map { UnsafeMutableRawPointer($0) }
}

@_cdecl("Java_local_example_raavu_engine_NativeEngine_nativeUpdateSettings")
public func raavu_nativeUpdateSettings(
    env: UnsafeMutablePointer<JNIEnv?>?,
    clazz: jclass?,
    storageDir: jstring?,
    patchJson: jstring?
) -> jstring? {
    guard let bridgeEnv = makeBridgeEnv(env) else { return nil }
    return JNIBridgeCore.handleUpdateSettings(
        env: bridgeEnv,
        storageDir: storageDir.map { OpaquePointer($0) },
        patchJson: patchJson.map { OpaquePointer($0) }
    ).map { UnsafeMutableRawPointer($0) }
}

@_cdecl("Java_local_example_raavu_engine_NativeEngine_nativeSleepTimeChoices")
public func raavu_nativeSleepTimeChoices(
    env: UnsafeMutablePointer<JNIEnv?>?,
    clazz: jclass?,
    storageDir: jstring?,
    dbPath: jstring?,
    dayIso: jstring?,
    use24HourClock: jboolean
) -> jstring? {
    guard let bridgeEnv = makeBridgeEnv(env) else { return nil }
    return JNIBridgeCore.handleSleepTimeChoices(
        env: bridgeEnv,
        storageDir: storageDir.map { OpaquePointer($0) },
        dbPath: dbPath.map { OpaquePointer($0) },
        dayIso: dayIso.map { OpaquePointer($0) },
        use24HourClock: use24HourClock != 0
    ).map { UnsafeMutableRawPointer($0) }
}

@_cdecl("Java_local_example_raavu_engine_NativeEngine_nativeCorrectSleepTimes")
public func raavu_nativeCorrectSleepTimes(
    env: UnsafeMutablePointer<JNIEnv?>?,
    clazz: jclass?,
    storageDir: jstring?,
    dbPath: jstring?,
    dayIso: jstring?,
    startIso: jstring?,
    endIso: jstring?,
    resetToRing: jboolean,
    use24HourClock: jboolean
) -> jstring? {
    guard let bridgeEnv = makeBridgeEnv(env) else { return nil }
    return JNIBridgeCore.handleCorrectSleepTimes(
        env: bridgeEnv,
        storageDir: storageDir.map { OpaquePointer($0) },
        dbPath: dbPath.map { OpaquePointer($0) },
        dayIso: dayIso.map { OpaquePointer($0) },
        startIso: startIso.map { OpaquePointer($0) },
        endIso: endIso.map { OpaquePointer($0) },
        resetToRing: resetToRing != 0,
        use24HourClock: use24HourClock != 0
    ).map { UnsafeMutableRawPointer($0) }
}

@_cdecl("Java_local_example_raavu_engine_NativeEngine_nativeToggleCardFold")
public func raavu_nativeToggleCardFold(
    env: UnsafeMutablePointer<JNIEnv?>?,
    clazz: jclass?,
    storageDir: jstring?,
    cardKey: jstring?
) -> jstring? {
    guard let bridgeEnv = makeBridgeEnv(env) else { return nil }
    return JNIBridgeCore.handleToggleCardFold(
        env: bridgeEnv,
        storageDir: storageDir.map { OpaquePointer($0) },
        cardKey: cardKey.map { OpaquePointer($0) }
    ).map { UnsafeMutableRawPointer($0) }
}

@_cdecl("Java_local_example_raavu_engine_NativeEngine_nativeRingBattery")
public func raavu_nativeRingBattery(
    env: UnsafeMutablePointer<JNIEnv?>?,
    clazz: jclass?,
    storageDir: jstring?,
    dbPath: jstring?,
    timeZoneId: jstring?,
    nowUnixSeconds: jlong,
    use24HourClock: jboolean,
    localeId: jstring?
) -> jstring? {
    guard let bridgeEnv = makeBridgeEnv(env) else { return nil }
    return JNIBridgeCore.handleRingBattery(
        env: bridgeEnv,
        storageDir: storageDir.map { OpaquePointer($0) },
        dbPath: dbPath.map { OpaquePointer($0) },
        timeZoneId: timeZoneId.map { OpaquePointer($0) },
        nowUnixSeconds: Int64(nowUnixSeconds),
        use24HourClock: use24HourClock != 0,
        localeId: localeId.map { OpaquePointer($0) }
    ).map { UnsafeMutableRawPointer($0) }
}

@_cdecl("Java_local_example_raavu_engine_NativeEngine_nativeConfigureSync")
public func raavu_nativeConfigureSync(
    env: UnsafeMutablePointer<JNIEnv?>?,
    clazz: jclass?,
    storageDir: jstring?,
    dbPath: jstring?,
    timeZoneId: jstring?,
    use24HourClock: jboolean,
    localeId: jstring?,
    radioHost: jobject?
) -> jstring? {
    guard let env, let bridgeEnv = makeBridgeEnv(env) else { return nil }
    guard let storage = JNIBridgeCore.readString(from: bridgeEnv, jstr: storageDir.map { OpaquePointer($0) }),
          let db = JNIBridgeCore.readString(from: bridgeEnv, jstr: dbPath.map { OpaquePointer($0) }),
          let zone = JNIBridgeCore.readString(from: bridgeEnv, jstr: timeZoneId.map { OpaquePointer($0) }),
          let loc = JNIBridgeCore.readString(from: bridgeEnv, jstr: localeId.map { OpaquePointer($0) }) else {
        return nil
    }
    guard let radioHost, let transport = JNIRadioTransport(env: env, host: radioHost) else {
        let errJSON = #"{"ok":false,"error":{"code":"invalid_radio_host","message":"RadioBridgeHost callback object could not be bound."}}"#
        return JNIBridgeCore.makeString(in: bridgeEnv, string: errJSON).map { UnsafeMutableRawPointer($0) }
    }
    let response = AndroidSyncRuntime.configure(
        storageDir: storage,
        dbPath: db,
        timeZoneID: zone,
        use24HourClock: use24HourClock != 0,
        localeID: loc,
        radio: transport,
        onStateChanged: { [weak transport] statusJSON in
            transport?.notifyStateChanged(statusJSON)
        }
    )
    return JNIBridgeCore.makeString(in: bridgeEnv, string: response).map { UnsafeMutableRawPointer($0) }
}

@_cdecl("Java_local_example_raavu_engine_NativeEngine_nativeSyncStatus")
public func raavu_nativeSyncStatus(
    env: UnsafeMutablePointer<JNIEnv?>?,
    clazz: jclass?,
    timeZoneId: jstring?,
    use24HourClock: jboolean,
    localeId: jstring?
) -> jstring? {
    guard let bridgeEnv = makeBridgeEnv(env) else { return nil }
    return JNIBridgeCore.handleSyncStatus(
        env: bridgeEnv,
        timeZoneId: timeZoneId.map { OpaquePointer($0) },
        use24HourClock: use24HourClock != 0,
        localeId: localeId.map { OpaquePointer($0) }
    ).map { UnsafeMutableRawPointer($0) }
}

@_cdecl("Java_local_example_raavu_engine_NativeEngine_nativeStartSearch")
public func raavu_nativeStartSearch(
    env: UnsafeMutablePointer<JNIEnv?>?,
    clazz: jclass?,
    timeZoneId: jstring?
) -> jstring? {
    guard let bridgeEnv = makeBridgeEnv(env) else { return nil }
    return JNIBridgeCore.handleSingleString(
        env: bridgeEnv,
        arg: timeZoneId.map { OpaquePointer($0) },
        dispatch: EngineJNIDispatch.startSearch
    ).map { UnsafeMutableRawPointer($0) }
}

@_cdecl("Java_local_example_raavu_engine_NativeEngine_nativeChooseRing")
public func raavu_nativeChooseRing(
    env: UnsafeMutablePointer<JNIEnv?>?,
    clazz: jclass?,
    peripheralId: jstring?,
    confirmed: jboolean,
    timeZoneId: jstring?
) -> jstring? {
    guard let bridgeEnv = makeBridgeEnv(env) else { return nil }
    return JNIBridgeCore.handleChooseRing(
        env: bridgeEnv,
        peripheralId: peripheralId.map { OpaquePointer($0) },
        confirmed: confirmed != 0,
        timeZoneId: timeZoneId.map { OpaquePointer($0) }
    ).map { UnsafeMutableRawPointer($0) }
}

@_cdecl("Java_local_example_raavu_engine_NativeEngine_nativeCancelChoosing")
public func raavu_nativeCancelChoosing(
    env: UnsafeMutablePointer<JNIEnv?>?,
    clazz: jclass?
) -> jstring? {
    guard let bridgeEnv = makeBridgeEnv(env) else { return nil }
    return JNIBridgeCore.handleNoArg(env: bridgeEnv, dispatch: EngineJNIDispatch.cancelChoosing)
        .map { UnsafeMutableRawPointer($0) }
}

@_cdecl("Java_local_example_raavu_engine_NativeEngine_nativeStartSync")
public func raavu_nativeStartSync(
    env: UnsafeMutablePointer<JNIEnv?>?,
    clazz: jclass?,
    timeZoneId: jstring?
) -> jstring? {
    guard let bridgeEnv = makeBridgeEnv(env) else { return nil }
    return JNIBridgeCore.handleSingleString(
        env: bridgeEnv,
        arg: timeZoneId.map { OpaquePointer($0) },
        dispatch: EngineJNIDispatch.startSync
    ).map { UnsafeMutableRawPointer($0) }
}

@_cdecl("Java_local_example_raavu_engine_NativeEngine_nativeCancelSync")
public func raavu_nativeCancelSync(
    env: UnsafeMutablePointer<JNIEnv?>?,
    clazz: jclass?
) -> jstring? {
    guard let bridgeEnv = makeBridgeEnv(env) else { return nil }
    return JNIBridgeCore.handleNoArg(env: bridgeEnv, dispatch: EngineJNIDispatch.cancelSync)
        .map { UnsafeMutableRawPointer($0) }
}

@_cdecl("Java_local_example_raavu_engine_NativeEngine_nativeForgetRing")
public func raavu_nativeForgetRing(
    env: UnsafeMutablePointer<JNIEnv?>?,
    clazz: jclass?,
    timeZoneId: jstring?
) -> jstring? {
    guard let bridgeEnv = makeBridgeEnv(env) else { return nil }
    return JNIBridgeCore.handleSingleString(
        env: bridgeEnv,
        arg: timeZoneId.map { OpaquePointer($0) },
        dispatch: EngineJNIDispatch.forgetRing
    ).map { UnsafeMutableRawPointer($0) }
}

@_cdecl("Java_local_example_raavu_engine_NativeEngine_nativeTrendsPage")
public func raavu_nativeTrendsPage(
    env: UnsafeMutablePointer<JNIEnv?>?,
    clazz: jclass?,
    storageDir: jstring?,
    dbPath: jstring?,
    rangeDays: jint,
    timeZoneId: jstring?,
    nowUnixSeconds: jlong,
    use24HourClock: jboolean,
    useImperialUnits: jboolean,
    localeId: jstring?,
    isSampleData: jboolean
) -> jstring? {
    guard let bridgeEnv = makeBridgeEnv(env) else { return nil }
    return JNIBridgeCore.handleTrendsPage(
        env: bridgeEnv,
        storageDir: storageDir.map { OpaquePointer($0) },
        dbPath: dbPath.map { OpaquePointer($0) },
        rangeDays: Int(rangeDays),
        timeZoneId: timeZoneId.map { OpaquePointer($0) },
        nowUnixSeconds: Int64(nowUnixSeconds),
        use24HourClock: use24HourClock != 0,
        useImperialUnits: useImperialUnits != 0,
        localeId: localeId.map { OpaquePointer($0) },
        isSampleData: isSampleData != 0
    ).map { UnsafeMutableRawPointer($0) }
}

@_cdecl("Java_local_example_raavu_engine_NativeEngine_nativeMarkWeekSeen")
public func raavu_nativeMarkWeekSeen(
    env: UnsafeMutablePointer<JNIEnv?>?,
    clazz: jclass?,
    storageDir: jstring?,
    weekEnd: jstring?
) -> jstring? {
    guard let bridgeEnv = makeBridgeEnv(env) else { return nil }
    return JNIBridgeCore.handleTwoStrings(
        env: bridgeEnv,
        first: storageDir.map { OpaquePointer($0) },
        second: weekEnd.map { OpaquePointer($0) },
        dispatch: EngineJNIDispatch.markWeekSeen
    ).map { UnsafeMutableRawPointer($0) }
}

@_cdecl("Java_local_example_raavu_engine_NativeEngine_nativeSetLoggingPreferences")
public func raavu_nativeSetLoggingPreferences(
    env: UnsafeMutablePointer<JNIEnv?>?,
    clazz: jclass?,
    hrIntervalMinutes: jint,
    spo2State: jint,
    stressState: jint
) -> jstring? {
    guard let bridgeEnv = makeBridgeEnv(env) else { return nil }
    return JNIBridgeCore.handleSetLoggingPreferences(
        env: bridgeEnv,
        hrIntervalMinutes: hrIntervalMinutes,
        spo2State: spo2State,
        stressState: stressState
    ).map { UnsafeMutableRawPointer($0) }
}

@_cdecl("Java_local_example_raavu_engine_NativeEngine_nativeTurnOnLogging")
public func raavu_nativeTurnOnLogging(
    env: UnsafeMutablePointer<JNIEnv?>?,
    clazz: jclass?,
    timeZoneId: jstring?
) -> jstring? {
    guard let bridgeEnv = makeBridgeEnv(env) else { return nil }
    return JNIBridgeCore.handleSingleString(
        env: bridgeEnv,
        arg: timeZoneId.map { OpaquePointer($0) },
        dispatch: EngineJNIDispatch.turnOnLogging
    ).map { UnsafeMutableRawPointer($0) }
}

@_cdecl("Java_local_example_raavu_engine_NativeEngine_nativeOnRadioEvent")
public func raavu_nativeOnRadioEvent(
    env: UnsafeMutablePointer<JNIEnv?>?,
    clazz: jclass?,
    eventJson: jstring?
) -> jboolean {
    guard let bridgeEnv = makeBridgeEnv(env),
          let text = JNIBridgeCore.readString(from: bridgeEnv, jstr: eventJson.map { OpaquePointer($0) }) else {
        return 0
    }
    return EngineJNIDispatch.onRadioEvent(eventJSON: text) ? 1 : 0
}

@_cdecl("Java_local_example_raavu_engine_NativeEngine_nativeOnRadioPacket")
public func raavu_nativeOnRadioPacket(
    env: UnsafeMutablePointer<JNIEnv?>?,
    clazz: jclass?,
    connGen: jlong,
    channel: jint,
    bytesArray: jbyteArray?,
    receivedAtUnixMs: jlong,
    utcOffsetSeconds: jint
) -> jboolean {
    guard let env, let table = env.pointee?.pointee, table.ExceptionCheck(env) == 0 else { return 0 }
    guard let bytesArray else { return 0 }
    let len = Int(table.GetArrayLength(env, bytesArray))
    if table.ExceptionCheck(env) != 0 || len < 0 { return 0 }
    var bytes = [UInt8](repeating: 0, count: len)
    if len > 0 {
        bytes.withUnsafeMutableBytes { raw in
            if let base = raw.baseAddress?.assumingMemoryBound(to: jbyte.self) {
                table.GetByteArrayRegion(env, bytesArray, 0, jsize(len), base)
            }
        }
        if table.ExceptionCheck(env) != 0 { return 0 }
    }
    return EngineJNIDispatch.onRadioPacket(
        connGen: connGen,
        channel: channel,
        bytes: bytes,
        receivedAtUnixMs: Int64(receivedAtUnixMs),
        utcOffsetSeconds: Int(utcOffsetSeconds)
    ) ? 1 : 0
}

// MARK: - Debug-only JNI exports on DebugNativeEngine (excluded from Release builds)

#if DEBUG
@_cdecl("Java_local_example_raavu_engine_DebugNativeEngine_nativeProbeRuntime")
public func raavu_nativeProbeRuntime(
    env: UnsafeMutablePointer<JNIEnv?>?,
    clazz: jclass?,
    storageDir: jstring?
) -> jstring? {
    guard let bridgeEnv = makeBridgeEnv(env) else { return nil }
    return JNIBridgeCore.handleProbeRuntime(
        env: bridgeEnv,
        storageDir: storageDir.map { OpaquePointer($0) }
    ).map { UnsafeMutableRawPointer($0) }
}

@_cdecl("Java_local_example_raavu_engine_DebugNativeEngine_nativeSeedSampleDatabase")
public func raavu_nativeSeedSampleDatabase(
    env: UnsafeMutablePointer<JNIEnv?>?,
    clazz: jclass?,
    dbPath: jstring?,
    dayIso: jstring?
) -> jstring? {
    guard let bridgeEnv = makeBridgeEnv(env) else { return nil }
    return JNIBridgeCore.handleSeedSampleDatabase(
        env: bridgeEnv,
        dbPath: dbPath.map { OpaquePointer($0) },
        dayIso: dayIso.map { OpaquePointer($0) }
    ).map { UnsafeMutableRawPointer($0) }
}

@_cdecl("Java_local_example_raavu_engine_DebugNativeEngine_nativeSetPretendRingMode")
public func raavu_nativeSetPretendRingMode(
    env: UnsafeMutablePointer<JNIEnv?>?,
    clazz: jclass?,
    enabled: jboolean,
    fastPace: jboolean
) -> jstring? {
    guard let bridgeEnv = makeBridgeEnv(env) else { return nil }
    return JNIBridgeCore.handleNoArg(env: bridgeEnv) {
        EngineJNIDispatch.setPretendRingMode(enabled: enabled != 0, fastPace: fastPace != 0)
    }.map { UnsafeMutableRawPointer($0) }
}

@_cdecl("Java_local_example_raavu_engine_DebugNativeEngine_nativeResetPretendRing")
public func raavu_nativeResetPretendRing(
    env: UnsafeMutablePointer<JNIEnv?>?,
    clazz: jclass?
) -> jstring? {
    guard let bridgeEnv = makeBridgeEnv(env) else { return nil }
    return JNIBridgeCore.handleNoArg(env: bridgeEnv, dispatch: EngineJNIDispatch.resetPretendRing)
        .map { UnsafeMutableRawPointer($0) }
}
#endif
#endif
