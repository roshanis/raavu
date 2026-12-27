import Foundation

/// Structured error returned across the JNI boundary as a JSON value so no Swift error escapes unhandled.
public struct EngineErrorPayload: Codable, Equatable, Sendable {
    public let code: String
    public let message: String

    public init(code: String, message: String) {
        self.code = code
        self.message = message
    }
}

/// Uniform JSON response envelope returned by every JNI bridge call.
public struct EngineEnvelope<Payload: Codable & Equatable & Sendable>: Codable, Equatable, Sendable {
    public let ok: Bool
    public let data: Payload?
    public let error: EngineErrorPayload?

    public static func success(_ data: Payload) -> EngineEnvelope<Payload> {
        EngineEnvelope(ok: true, data: data, error: nil)
    }

    public static func failure(code: String, message: String) -> EngineEnvelope<Payload> {
        EngineEnvelope(ok: false, data: nil, error: EngineErrorPayload(code: code, message: message))
    }
}

/// Static engine metadata reported to the Android host.
public struct EngineInfoPayload: Codable, Equatable, Sendable {
    public let engineVersion: String
    public let sqliteVersion: String
    public let sampleDataEnabled: Bool

    public init(engineVersion: String, sqliteVersion: String, sampleDataEnabled: Bool) {
        self.engineVersion = engineVersion
        self.sqliteVersion = sqliteVersion
        self.sampleDataEnabled = sampleDataEnabled
    }
}

/// One day's three headline scores and spaced insight lines for the Android screen.
/// Mirrors the score fields built by `DayPage` / `ScoreBlock` in `ios/RingDiary/RingDiary/DashboardData.swift`.
public struct DayScoresPayload: Codable, Equatable, Sendable {
    public let day: String
    public let hasData: Bool
    public let sleep: Int?
    public let readiness: Int?
    public let activity: Int?
    public let sleepInsight: String
    public let readinessInsight: String
    public let activityInsight: String
    public let calibrating: Bool
    public let nights: Int
    public let sqliteVersion: String

    public init(
        day: String,
        hasData: Bool,
        sleep: Int?,
        readiness: Int?,
        activity: Int?,
        sleepInsight: String,
        readinessInsight: String,
        activityInsight: String,
        calibrating: Bool,
        nights: Int,
        sqliteVersion: String
    ) {
        self.day = day
        self.hasData = hasData
        self.sleep = sleep
        self.readiness = readiness
        self.activity = activity
        self.sleepInsight = sleepInsight
        self.readinessInsight = readinessInsight
        self.activityInsight = activityInsight
        self.calibrating = calibrating
        self.nights = nights
        self.sqliteVersion = sqliteVersion
    }
}

/// Diagnostic probe of platform runtime behaviour (time zone, UserDefaults, file paths, background work).
/// Reports only runtime capabilities — never readings, ring names, or personal paths.
public struct RuntimeProbePayload: Codable, Equatable, Sendable {
    public let sqliteVersion: String
    public let timeZoneIdentifier: String
    public let timeZoneOffsetSeconds: Int
    public let temporaryDirectoryWritable: Bool
    public let storageDirectoryWritable: Bool
    public let userDefaultsRoundTrip: Bool
    public let userDefaultsSawPriorSentinel: Bool
    public let backgroundTaskCompleted: Bool
    public let backgroundRanOffCallerThread: Bool
    public let swiftConcurrencyActorCompleted: Bool
    public let swiftConcurrencyRanOffCallerThread: Bool

    public init(
        sqliteVersion: String,
        timeZoneIdentifier: String,
        timeZoneOffsetSeconds: Int,
        temporaryDirectoryWritable: Bool,
        storageDirectoryWritable: Bool,
        userDefaultsRoundTrip: Bool,
        userDefaultsSawPriorSentinel: Bool,
        backgroundTaskCompleted: Bool,
        backgroundRanOffCallerThread: Bool,
        swiftConcurrencyActorCompleted: Bool,
        swiftConcurrencyRanOffCallerThread: Bool
    ) {
        self.sqliteVersion = sqliteVersion
        self.timeZoneIdentifier = timeZoneIdentifier
        self.timeZoneOffsetSeconds = timeZoneOffsetSeconds
        self.temporaryDirectoryWritable = temporaryDirectoryWritable
        self.storageDirectoryWritable = storageDirectoryWritable
        self.userDefaultsRoundTrip = userDefaultsRoundTrip
        self.userDefaultsSawPriorSentinel = userDefaultsSawPriorSentinel
        self.backgroundTaskCompleted = backgroundTaskCompleted
        self.backgroundRanOffCallerThread = backgroundRanOffCallerThread
        self.swiftConcurrencyActorCompleted = swiftConcurrencyActorCompleted
        self.swiftConcurrencyRanOffCallerThread = swiftConcurrencyRanOffCallerThread
    }
}

/// Confirmation returned when a debug build seeds a synthetic sample database.
public struct SampleSeedPayload: Codable, Equatable, Sendable {
    public let day: String
    public let daysPopulated: Int

    public init(day: String, daysPopulated: Int) {
        self.day = day
        self.daysPopulated = daysPopulated
    }
}
