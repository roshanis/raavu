// RingSync: pretend rings for the Simulator, which has no Bluetooth. They let a person go through the whole
// first setup there: look for rings, tap one, the first sync, and what happens next. All readings are made up
// (`FakeRing`). The app's Debug build for the Simulator uses this link in place of `CoreBluetoothLink`, and is an app
// of its own there (Config/Shared.xcconfig). It is not compiled for an iPhone at all, nor into any Release build. A
// Debug build of this package on a Mac or on Linux has it too, for the tests.
#if DEBUG && (targetEnvironment(simulator) || !os(iOS))
import Foundation
import RingGuard
import RingProtocol
import RingTime

/// The phone's link, played by three pretend rings. It offers what the app uses of `CoreBluetoothLink`, and
/// takes real time, so progress is seen. Each ring's name says what it does.
public final class PretendRingLink: RingSignalReading, @unchecked Sendable {
    public enum Ring: UInt8, CaseIterable, Sendable {
        /// Answers everything.
        case works = 1
        /// Is listed, but can't be connected to.
        case noAnswer = 2
        /// Drops the connection halfway through its first sync, once.
        case stopsOnce = 3

        public var name: String {
            switch self {
            case .works: return "R09 pretend (works)"
            case .noAnswer: return "R09 pretend (can't connect)"
            case .stopsOnce: return "R09 pretend (stops once)"
            }
        }

        public var id: UUID { UUID(uuid: (0, 0, 0, 0, 0, 0, 0x40, 0, 0x80, 0, 0, 0, 0, 0, 1, rawValue)) }
        var address: RingAddress { RingAddress(bytes: [0x02, 0, 0, 0, 1, rawValue])! }
    }

    /// How long things take.
    public struct Pace: Sendable {
        public var search, connect, request: Duration
        public init(search: Duration, connect: Duration, request: Duration) {
            self.search = search
            self.connect = connect
            self.request = request
        }
        public static let usual = Pace(search: .seconds(2), connect: .seconds(2), request: .milliseconds(200))
    }

    /// The request of the first sync at which `.stopsOnce` drops the connection.
    static let stopsAtRequest = 20
    static let stoppedKey = "pretend-ring.stopped"
    static let settingsKey = "pretend-ring.settings-changed"

    private let pins: RingPinStore
    private let defaults: UserDefaults
    private let pace: Pace
    private let today: @Sendable () -> RingDay
    private let lock = NSLock()
    /// The connected ring, and how many requests it got over this connection.
    private var open: (ring: Ring, fake: FakeRing, requests: Int)?

    /// `defaults` keeps what a real ring would remember: that its logging was changed, and that `.stopsOnce`
    /// has stopped. Both go with the app's settings.
    public init(pinStore: RingPinStore, defaults: UserDefaults = .standard, pace: Pace = .usual,
                today: @escaping @Sendable () -> RingDay = PretendRingLink.phoneToday) {
        pins = pinStore
        self.defaults = defaults
        self.pace = pace
        self.today = today
    }

    @Sendable public static func phoneToday() -> RingDay {
        let day = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: Date())
        return RingDay(year: day.year ?? 2026, month: day.month ?? 1, day: day.day ?? 1)!
    }

    // MARK: - What the app asks of its link

    public static let bluetoothNotAllowed = false
    public let bluetoothIsPoweredOn: Bool? = true
    public let pinnedRingIsPairedToThisPhone: Bool? = false
    public let systemHoldDelay: Duration = .zero
    public var pinnedRing: RingPin? { pins.load() }
    /// A pretend ring never comes into range by itself.
    public var onRingConnected: (@Sendable () -> Void)?
    public var onBluetoothReady: (@Sendable () -> Void)?
    public var onBluetoothUnavailable: (@Sendable () -> Void)?
    public func waitForBackgroundReady(timeout: Duration = .seconds(5)) async {}
    public func flushQueue() async {}
    public func armPendingConnect() {}
    public func cancelPendingConnect() {}

    public func scanForCandidates(duration: Duration = .seconds(8)) async throws -> [RingCandidate] {
        try await Task.sleep(for: min(duration, pace.search))
        return Ring.allCases.map {
            RingCandidate(peripheralID: $0.id, address: $0.address, name: $0.name, rssi: -40 - 10 * Int($0.rawValue))
        }
    }

    public func cancelConnectionNow() {
        lock.withLock { open = nil }
    }

    // MARK: - RingLink

    public func connect(timeout: Duration) async throws {
        guard let pin = pins.load(), let ring = Ring.allCases.first(where: { $0.id == pin.peripheralID || $0.address == pin.address }) else {
            throw RingLinkError.ringNotFound
        }
        // The same rule as for a real ring: both must be the chosen one's.
        guard pin.sighting(address: ring.address, peripheralID: ring.id) == .pinned else {
            throw RingLinkError.ringNotRecognised
        }
        if lock.withLock({ open?.ring }) == ring { return }   // the first sync takes the open connection over
        try await Task.sleep(for: min(timeout, pace.connect))
        guard ring != .noAnswer, pace.connect <= timeout else { throw RingLinkError.connectTimedOut }
        let fake = FakeRing(today: today())
        // A new ring doesn't log by itself.
        fake.settings = [.heartRate(enabled: false, intervalMinutes: 30), .spo2(enabled: false), .stress(enabled: false),
                         .hrv(enabled: false), .temperature(enabled: false)]
        if let kept = defaults.data(forKey: Self.settingsKey + "\(ring.rawValue)") {
            fake.settings = fake.settings.enumerated().map { Self.setting($0.element, from: kept, at: $0.offset) }
        }
        try await fake.connect(timeout: timeout)
        lock.withLock { open = (ring, fake, 0) }
    }

    public func discover(timeout: Duration) async throws { try await connected().discover(timeout: timeout) }

    public func write(_ request: GuardedWrite, onlyIf check: @escaping @Sendable () -> Bool) async throws -> Bool {
        try await Task.sleep(for: pace.request)
        let fake = try connected()
        guard check() else { return false }
        let (ring, count) = lock.withLock { () -> (Ring?, Int) in
            open?.requests += 1
            return (open?.ring, open?.requests ?? 0)
        }
        if ring == .stopsOnce, count == Self.stopsAtRequest, !defaults.bool(forKey: Self.stoppedKey) {
            defaults.set(true, forKey: Self.stoppedKey)
            fake.script(request.command, [.disconnect("pretend drop")])
        }
        try await fake.write(request)
        if let ring, case .settingsWrite = request.command {
            defaults.set(Data(fake.settings.flatMap(Self.bytes)), forKey: Self.settingsKey + "\(ring.rawValue)")
        }
        return true
    }

    public func nextEvent(timeout: Duration) async throws -> RingLinkEvent? {
        let event = try await connected().nextEvent(timeout: timeout)
        // The fake's own clock is virtual; the engine's is real, so silence has to take its time.
        if event == nil { try await Task.sleep(for: timeout) }
        return event
    }

    public func disconnect() async { cancelConnectionNow() }
    public func checkSystemHold() async -> Bool { false }

    private func connected() throws -> FakeRing {
        guard let fake = lock.withLock({ open?.fake }) else { throw RingLinkError.notConnected }
        return fake
    }

    // MARK: - RingSignalReading: iOS holds no pretend ring, so Ring nearby says it can't reach it

    public func connectHeldOnly(timeout: Duration) async throws { throw RingLinkError.notHeldBySystem }
    public func readSignal(timeout: Duration) async throws -> Int? { throw RingLinkError.notConnected }

    // MARK: - The kept settings: two bytes each, on and the interval

    private static func bytes(_ setting: RingSetting) -> [UInt8] {
        switch setting {
        case .heartRate(let on, let minutes): return [on ? 1 : 0, UInt8(clamping: minutes)]
        case .spo2(let on), .stress(let on), .hrv(let on), .temperature(let on): return [on ? 1 : 0, 0]
        }
    }

    private static func setting(_ setting: RingSetting, from kept: Data, at index: Int) -> RingSetting {
        let bytes = Array(kept)
        guard bytes.count >= 2 * index + 2 else { return setting }
        let on = bytes[2 * index] == 1
        switch setting {
        case .heartRate: return .heartRate(enabled: on, intervalMinutes: Int(bytes[2 * index + 1]))
        case .spo2: return .spo2(enabled: on)
        case .stress: return .stress(enabled: on)
        case .hrv: return .hrv(enabled: on)
        case .temperature: return .temperature(enabled: on)
        }
    }
}
#endif
