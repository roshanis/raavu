import Foundation
import RaavuEngine

/// Pure-Swift JSON dispatch backing the JNI exports so every bridge entry point is directly
/// unit-tested on macOS, Linux, and Android.
public enum EngineJNIDispatch {
    public static func engineInfo() -> String {
        EngineBridge.engineInfoJSON()
    }

    public static func dayScores(dbPath: String, dayISO: String, timeZoneID: String) -> String {
        EngineBridge.dayScoresJSON(dbPath: dbPath, dayISO: dayISO, timeZoneID: timeZoneID)
    }

    #if DEBUG
    public static func probeRuntime(storageDir: String) -> String {
        EngineBridge.probeRuntimeJSON(storageDir: storageDir)
    }

    public static func seedSampleDatabase(dbPath: String, dayISO: String) -> String {
        EngineBridge.seedSampleDatabaseJSON(dbPath: dbPath, dayISO: dayISO)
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
    /// Extracts a UTF-16 JNI string.
    /// - Returns `""` when `jstr` is null or has length 0 (and no exception is pending).
    /// - Returns `nil` if an exception is pending, `getStringLength` is negative, or
    ///   `getStringChars` returns `nil`.
    public static func readString(from env: JNIBridgeEnv, jstr: OpaquePointer?) -> String? {
        if env.exceptionCheck() { return nil }
        guard let jstr else { return "" }
        let length = Int(env.getStringLength(jstr))
        if env.exceptionCheck() || length < 0 { return nil }
        guard length > 0 else { return "" }
        guard let chars = env.getStringChars(jstr) else {
            // Leave any pending JNI exception untouched; caller must return nil immediately.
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
#endif
#endif
