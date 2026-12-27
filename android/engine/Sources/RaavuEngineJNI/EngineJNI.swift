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

#if os(Android)
import Android

/// Safe UTF-16 JNI string extraction (avoids JNI Modified-UTF-8 bugs on non-BMP Unicode / NBSP).
/// Returns an empty string if `env` or `jstr` is null; avoids force-unwraps or unchecked pointer dereferences.
private func swiftString(from env: UnsafeMutablePointer<JNIEnv?>?, jstr: jstring?) -> String {
    guard let env, let table = env.pointee?.pointee, let jstr else { return "" }
    let length = Int(table.GetStringLength(env, jstr))
    guard length > 0 else { return "" }
    guard let chars = table.GetStringChars(env, jstr, nil) else { return "" }
    defer { table.ReleaseStringChars(env, jstr, chars) }
    let buffer = UnsafeBufferPointer(start: chars, count: length)
    return String(decoding: buffer, as: UTF16.self)
}

/// Safe UTF-16 JNI string creation. Returns nil only if `env` is null or JVM allocation fails.
private func javaString(from env: UnsafeMutablePointer<JNIEnv?>?, string: String) -> jstring? {
    guard let env, let table = env.pointee?.pointee else { return nil }
    let units = Array(string.utf16)
    return units.withUnsafeBufferPointer { buffer in
        table.NewString(env, buffer.baseAddress, jsize(buffer.count))
    }
}

@_cdecl("Java_local_example_raavu_engine_NativeEngine_nativeEngineInfo")
public func raavu_nativeEngineInfo(
    env: UnsafeMutablePointer<JNIEnv?>?,
    clazz: jclass?
) -> jstring? {
    let json = EngineJNIDispatch.engineInfo()
    return javaString(from: env, string: json)
}

@_cdecl("Java_local_example_raavu_engine_NativeEngine_nativeDayScores")
public func raavu_nativeDayScores(
    env: UnsafeMutablePointer<JNIEnv?>?,
    clazz: jclass?,
    dbPath: jstring?,
    dayIso: jstring?,
    timeZoneId: jstring?
) -> jstring? {
    let path = swiftString(from: env, jstr: dbPath)
    let day = swiftString(from: env, jstr: dayIso)
    let zone = swiftString(from: env, jstr: timeZoneId)
    let json = EngineJNIDispatch.dayScores(dbPath: path, dayISO: day, timeZoneID: zone)
    return javaString(from: env, string: json)
}

#if DEBUG
@_cdecl("Java_local_example_raavu_engine_DebugNativeEngine_nativeProbeRuntime")
public func raavu_nativeProbeRuntime(
    env: UnsafeMutablePointer<JNIEnv?>?,
    clazz: jclass?,
    storageDir: jstring?
) -> jstring? {
    let dir = swiftString(from: env, jstr: storageDir)
    let json = EngineJNIDispatch.probeRuntime(storageDir: dir)
    return javaString(from: env, string: json)
}

@_cdecl("Java_local_example_raavu_engine_DebugNativeEngine_nativeSeedSampleDatabase")
public func raavu_nativeSeedSampleDatabase(
    env: UnsafeMutablePointer<JNIEnv?>?,
    clazz: jclass?,
    dbPath: jstring?,
    dayIso: jstring?
) -> jstring? {
    let path = swiftString(from: env, jstr: dbPath)
    let day = swiftString(from: env, jstr: dayIso)
    let json = EngineJNIDispatch.seedSampleDatabase(dbPath: path, dayISO: day)
    return javaString(from: env, string: json)
}
#endif
#endif
