// RingSync: a scripted ring for tests and the Simulator. It never touches Bluetooth.
// Source of truth: docs/PROTOCOL.md (§2 packet framing and checksum, §3 V2 framing and CRC, §5 battery
// and settings replies, §6 history replies, §7 V2 payloads, §8 unsolicited packets). Every reply is
// made of synthetic values and checked with RingProtocol's own `RingPacket(validating:)` and
// `BigDataFrame(validating:)` before it is handed out.
// Debug builds only: tests and the pretend rings use it, and the app on TestFlight has none of it. So the
// package's tests need a Debug build too, which is what `swift test` makes; with `-c release` they do not compile.
#if DEBUG
import Foundation
import RingGuard
import RingProtocol
import RingTime

/// Synthetic replies, built from PROTOCOL.md's layouts. All values are made up.
public enum SyntheticRing {
    /// A 16-byte UART packet (§2): the id, the payload padded with 00 to byte 14, and the checksum.
    /// Payload bytes after the 14th are dropped.
    public static func packet(_ id: UInt8, _ payload: [UInt8]) -> [UInt8] {
        var bytes: [UInt8] = [id]
        bytes += Array(payload.prefix(RingPacket.maxPayloadLength))
        bytes += [UInt8](repeating: 0, count: RingPacket.length - 1 - bytes.count)
        bytes.append(RingChecksum.uart(bytes))
        return (try? RingPacket(validating: bytes))?.bytes ?? bytes
    }

    /// A whole V2 frame (§3): BC, type, payload length (u16 LE), CRC-16/MODBUS (u16 LE), payload.
    public static func frame(type: UInt8, payload: [UInt8]) -> [UInt8] {
        let crc = RingChecksum.crc16Modbus(payload)
        var bytes: [UInt8] = [BigDataFrame.marker, type, UInt8(payload.count & 0xFF), UInt8((payload.count >> 8) & 0xFF)]
        bytes += [UInt8(crc & 0xFF), UInt8(crc >> 8)]
        bytes += payload
        return (try? BigDataFrame(validating: bytes))?.bytes ?? bytes
    }

    /// The same frame with its CRC broken, so it fails the check (§3).
    public static func corrupted(_ frame: [UInt8]) -> [UInt8] {
        var bytes = frame
        if bytes.count > 4 { bytes[4] ^= 0xFF }
        return bytes
    }

    /// A frame cut into notification-sized chunks, in order.
    public static func chunks(_ bytes: [UInt8], size: Int = 20) -> [[UInt8]] {
        let size = max(1, size)
        return stride(from: 0, to: bytes.count, by: size).map { Array(bytes[$0..<min($0 + size, bytes.count)]) }
    }

    static func le16(_ value: Int) -> [UInt8] { [UInt8(value & 0xFF), UInt8((value >> 8) & 0xFF)] }

    static func le32(_ value: Int64) -> [UInt8] {
        (0..<4).map { UInt8(truncatingIfNeeded: value >> (8 * Int64($0))) }
    }

    /// Battery (§5): byte 1 percent, byte 2 charging.
    public static func battery(_ status: BatteryStatus) -> [UInt8] {
        packet(RingCommandID.battery, [UInt8(clamping: status.percent), status.charging ? 1 : 0])
    }

    /// Activity (§6.1) for one day: the "no data" reply, or a header with the calorie-scale flag and one
    /// data packet per slot. Slots start at 07:00 (slot 28).
    public static func activity(day: RingDay?, slots: Int = 3) -> [[UInt8]] {
        guard let day, let date = day.bcdBytes, slots > 0 else {
            return [packet(RingCommandID.activity, [0xFF])]
        }
        var replies = [packet(RingCommandID.activity, [0xF0, UInt8(clamping: slots), 0x01])]
        for k in 0..<min(slots, 60) {
            let steps = 400 + 37 * k + day.day
            let calories = 1_500 + 11 * k
            let metres = 300 + 25 * k
            var payload: [UInt8] = date
            payload += [UInt8(28 + k), UInt8(k), UInt8(slots)]
            payload += le16(calories)
            payload += le16(steps)
            payload += le16(metres)
            replies.append(packet(RingCommandID.activity, payload))
        }
        return replies
    }

    /// Heart-rate log (§6.2) for one day: a header (3 packets, 5-minute slots), packet 1 with the day's
    /// midnight and 9 values, packet 2 with 13 values. 22 readings from 00:00.
    /// Each day's values are its own (they rise by one per day of the week, 0 to 6), so a reading saved on
    /// another day's date shows.
    public static func heartRateLog(day: RingDay) -> [[UInt8]] {
        let k = Int(((day.timegm / 86_400) % 7 + 7) % 7)
        let first = (0..<9).map { UInt8(58 + k + $0) }
        let second = (0..<13).map { UInt8(64 + k + $0) }
        return [
            packet(RingCommandID.heartRateLog, [0x00, 3, 5]),
            packet(RingCommandID.heartRateLog, [0x01] + le32(day.timegm) + first),
            packet(RingCommandID.heartRateLog, [0x02] + second),
        ]
    }

    /// The "no data" heart-rate reply (§6.2).
    public static func heartRateLogNoData() -> [[UInt8]] {
        [packet(RingCommandID.heartRateLog, [0xFF])]
    }

    /// Stress or HRV (§6.3): a header, packet 1 (parameter 30, 12 values), packets 2–4 (13 values each),
    /// then the 0xFF end marker. All 48 half-hour slots of the day carry a value.
    public static func halfHourSeries(_ id: UInt8, base: Int, endMarker: Bool = true) -> [[UInt8]] {
        func value(_ i: Int) -> UInt8 { UInt8(base + i % 40) }
        var replies = [packet(id, [0x00, 4])]
        replies.append(packet(id, [0x01, 0x1E] + (0..<12).map(value)))
        for k in 2...4 {
            let start = 12 + 13 * (k - 2)
            replies.append(packet(id, [UInt8(k)] + (start..<(start + 13)).map(value)))
        }
        if endMarker { replies.append(packet(id, [0xFF])) }
        return replies
    }

    /// A settings read reply (§5).
    public static func settingsRead(_ setting: RingSetting) -> [UInt8] {
        switch setting {
        case .heartRate(let enabled, let minutes):
            return packet(SettingKind.heartRate.rawValue, [0x01, enabled ? 1 : 2, UInt8(clamping: minutes)])
        case .spo2(let enabled), .stress(let enabled), .hrv(let enabled):
            return packet(setting.kind.rawValue, [0x01, enabled ? 1 : 0])
        case .temperature(let enabled):
            return packet(SettingKind.temperature.rawValue, [0x03, 0x01, enabled ? 1 : 0])
        }
    }

    /// The short acknowledgement a settings write may get (§5): no settings in it.
    public static func settingsWriteAck(_ kind: SettingKind) -> [UInt8] {
        packet(kind.rawValue, kind == .temperature ? [0x03, 0x02] : [0x02])
    }

    /// Sleep (§7.3): one night ending today, 23:00 to 07:00, in five stages that add up to 480 minutes.
    /// `midnights`: how many the ring's clock passed since it was recorded, here and in the next two.
    public static func sleepFrame(midnights: Int = 0) -> [UInt8] {
        let stages: [UInt8] = [0x02, 120, 0x03, 90, 0x04, 60, 0x02, 150, 0x05, 60]
        let record: [UInt8] = [UInt8(clamping: midnights), UInt8(4 + stages.count)] + le16(23 * 60) + le16(7 * 60) + stages
        return frame(type: BigDataType.sleep.rawValue, payload: [1] + record)
    }

    /// SpO2 (§7.1): yesterday's and today's blocks, 24 hourly (min, max) pairs each; yesterday's one lower,
    /// so a block saved on the other day's date shows.
    public static func spo2Frame(midnights: Int = 0) -> [UInt8] {
        var payload: [UInt8] = []
        for daysAgo in [1, 0] where daysAgo + midnights >= 0 {
            payload.append(UInt8(clamping: daysAgo + midnights))
            for hour in 0..<24 { payload += [UInt8(94 + hour % 3 - daysAgo), UInt8(97 + hour % 3 - daysAgo)] }
        }
        return frame(type: BigDataType.spo2.rawValue, payload: payload)
    }

    /// Skin temperature (§7.2): one day's block in one frame: days_ago, parameter 30, 48 half-hour
    /// values (value / 10 + 20 °C). Every value is non-zero, so each frame decodes to 48 readings.
    public static func temperatureFrame(daysAgo: Int = 0, midnights: Int = 0) -> [UInt8] {
        let shift = 3 * (((daysAgo - midnights) % 7 + 7) % 7)
        let values = (0..<48).map { UInt8(130 + ($0 + shift) % 20) }
        return frame(type: BigDataType.temperature.rawValue, payload: [UInt8(clamping: daysAgo), 0x1E] + values)
    }

    /// Skin temperature as the R09 answers the request (§7.2): one frame per day, days_ago 02, 01 and
    /// 00, in that order. Unlike the stored nights this window rolls forward every midnight.
    public static func temperatureFrames(midnights: Int = 0) -> [[UInt8]] {
        [2, 1, 0].map { temperatureFrame(daysAgo: $0, midnights: midnights) }
    }

    /// The empty V2 replies (§7): payload length 0 for SpO2, `00` for sleep, `00 1E` for temperature.
    public static func emptyFrame(_ type: BigDataType) -> [UInt8] {
        switch type {
        case .spo2: return frame(type: type.rawValue, payload: [])
        case .sleep: return frame(type: type.rawValue, payload: [0])
        case .temperature: return frame(type: type.rawValue, payload: [0, 0x1E])
        }
    }

    /// The packet-size indicator the ring sends around connection time (§8).
    public static func packetSize() -> [UInt8] { packet(RingCommandID.packetSize, [0xF4]) }

    /// An error reply (§2): the request id with the high bit set.
    public static func errorReply(_ id: UInt8) -> [UInt8] { packet(id | 0x80, []) }
}

/// One scripted answer to a signal read (`FakeRing.readSignal`). All values are made up.
public enum FakeSignal: Sendable, Equatable {
    /// A reading of `dBm`, `after` this long from the read's start. When `after` is longer than the read's
    /// timeout, the read returns nil at its timeout and the answer still comes at its own time, as on a
    /// phone: a read waiting then takes it; with no read waiting, it is dropped.
    case dBm(Int, after: Duration)
    /// No answer: the read waits its whole timeout and returns nil.
    case none
    /// The read fails at once with a synthetic error (`RingLinkError.connectFailed`, never `notConnected`).
    case error
    /// The link drops: a `.disconnected` event is queued, the fake is no longer connected, and the read
    /// throws `RingLinkError.notConnected`.
    case drop
}

/// A `RingLink` that answers from a script. Time is virtual: waiting moves `clock` forward at once, so
/// timeouts and stalls are tested instantly and the same way every time.
///
/// Without a script for a request, it answers like a healthy ring holding a week of synthetic data
/// (`SyntheticRing`). `script(_:_:)` replaces the answer to the next matching request.
///
/// It is also a `RingSignalReading`: `connectHeldOnly` connects only when its "system" holds the pinned
/// ring, and `readSignal` answers from `signalAnswers`.
public final class FakeRing: RingSignalReading, @unchecked Sendable {
    /// One step of a scripted answer.
    public enum Reply: Sendable, Equatable {
        /// A notification on the UART notify characteristic.
        case uart([UInt8])
        /// A notification on the V2 notify characteristic.
        case bigData([UInt8])
        /// Nothing for this long before the next step.
        case pause(Duration)
        /// The ring drops the connection.
        case disconnect(String?)
    }

    /// What the "system" of the fake holds connected, as `CoreBluetoothLink` sees it on a phone. The fake
    /// sorts it with the same `SystemHold.classify` and picks its route with the same `ConnectRoute.plan`
    /// as the phone's link.
    public enum SystemLink: Sendable, Equatable {
        /// Nothing: the ring is reached by a scan when it advertises (`ringAdvertising`).
        case none
        /// iOS has the pinned ring paired to this phone and keeps its own link. Normal: the sync goes
        /// through that link, no hold is reported, and the link stays after the sync lets go.
        case pinnedRing
        /// iOS holds a ring that is not the pinned one (another ring is paired to this phone). The
        /// pinned ring is still reached when it advertises; otherwise the connect ends with
        /// `.heldBySystem` and the hold is reported.
        case otherRing
        /// iOS holds both the pinned ring and another ring: the sync goes through the pinned ring's link.
        case pinnedAndOtherRing
    }

    /// This phone's identifier for the pinned ring and for another ring, in the fake's "system".
    public static let pinnedRingID = UUID(uuidString: "00000000-0000-4000-8000-000000000001")!
    public static let otherRingID = UUID(uuidString: "00000000-0000-4000-8000-000000000002")!
    /// The identifier iOS gives a device that copies the pinned ring's address, and that (made-up) address.
    public static let lookalikeID = UUID(uuidString: "00000000-0000-4000-8000-000000000003")!
    public static let pinnedRingAddress = RingAddress(bytes: [0x02, 0, 0, 0, 0, 1])!

    public let clock: VirtualClock
    /// The ring's "today" for its synthetic history. `passMidnight` moves it on.
    public var today: RingDay { locked { newestDay.adding(days: midnights) ?? newestDay } }
    /// The newest day it holds readings of, and how many midnights its clock passed since. The readings keep
    /// their dates, so each moves one "days ago" on at a midnight, and the new day has none.
    private let newestDay: RingDay
    private var midnights = 0

    private let lock = NSLock()
    private var pending: [(at: Duration, order: Int, event: RingLinkEvent)] = []
    /// Events that reached the link while nobody waited (`letQueueFill`), each with its stamp.
    private var arrived: [RingArrival] = []
    private var order = 0
    private var scripts: [(match: @Sendable (RingCommand) -> Bool, replies: [Reply])] = []
    private var isConnected = false
    private var _writes: [GuardedWrite] = []
    private var _connects = 0
    private var _disconnects = 0
    private var _disconnectsWhileCancelled = 0
    private var _holdChecks = 0
    private var _connectError: RingLinkError?
    private var _discoverError: RingLinkError?
    private var _systemHold = false
    private var _disconnectDrainTimesOut = false
    private var _systemLink: SystemLink = .none
    private var _reachedRing = false
    private var _connectsThroughSystemLink = 0
    private var _connectsByScan = 0
    private var _ringAdvertising = true
    private var _pinHasIdentifier = true
    private var _lookalikeAdvertising = false
    private var _connectionStalls = false
    private var _systemLinkReturnsAfter: Duration?
    private var _battery = BatteryStatus(percent: 76, charging: false)
    private var _settings: [RingSetting] = [
        .heartRate(enabled: true, intervalMinutes: 10), .spo2(enabled: true), .stress(enabled: true),
        .hrv(enabled: true), .temperature(enabled: true),
    ]
    private var _emptyActivityDays: Set<Int> = []
    private var _onWrite: (@Sendable (RingCommand) -> Void)?
    private var _clockSetTo: WallSecond?
    private var _writeReadyAfter: Duration = .zero
    private var _arrivalClock: (@Sendable () -> PhoneTime)?
    private var _discovers = 0
    private var _heldOnlyConnects = 0
    private var _signalAnswers: [FakeSignal] = []
    /// Signal answers that came after their read's timeout, waiting for their time to come (sorted by time).
    private var _lateSignals: [(at: Duration, dBm: Int)] = []
    private var _signalReads = 0
    private var _signalReadTimes: [Duration] = []
    private var _signalReadInFlight = false
    private var _overlappingSignalReads = 0
    private var _onSignalRead: (@Sendable (Int) -> Void)?

    /// The gap between two notifications of one answer.
    public let gap: Duration

    public init(today: RingDay, clock: VirtualClock = VirtualClock(), gap: Duration = .milliseconds(20)) {
        self.newestDay = today
        self.clock = clock
        self.gap = gap
    }

    private func locked<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }

    // MARK: - Setting up the fake

    /// The next request `command` gets `replies` instead of the healthy answer. Several scripts for the
    /// same request are used in the order they were added.
    public func script(_ command: RingCommand, _ replies: [Reply]) {
        script(where: { $0 == command }, replies)
    }

    /// The next request that `match` accepts gets `replies`.
    public func script(where match: @escaping @Sendable (RingCommand) -> Bool, _ replies: [Reply]) {
        locked { scripts.append((match, replies)) }
    }

    /// Drops every script no request has met yet, so the next requests get the healthy answer.
    public func clearScripts() {
        locked { scripts.removeAll() }
    }

    /// The ring's midnight passes (or its clock is set to the next date): requests answered from now on count
    /// "days ago" from the new date.
    public func passMidnight() { moveDate(days: 1) }

    /// The ring's clock is set `days` dates on (back when negative; readings dated after its new today are then
    /// not given, nor any older than its week before).
    public func moveDate(days: Int) { locked { midnights += days } }

    /// The phone does not get to run for `length`: the clock moves on, and what the ring sends meanwhile reaches
    /// the link, stamped with its own time, and waits in the queue.
    public func letQueueFill(for length: Duration) {
        let end = clock.elapsed + length
        while let next = locked({ pending.first }), next.at <= end {
            clock.advance(to: next.at)
            let stamp = locked({ _arrivalClock })?()
            locked {
                pending.removeFirst()
                arrived.append(RingArrival(event: next.event, at: stamp))
            }
        }
        clock.advance(to: end)
    }

    /// `connect` fails with this error.
    public var connectError: RingLinkError? {
        get { locked { _connectError } }
        set { locked { _connectError = newValue } }
    }

    /// `discover` fails with this error.
    public var discoverError: RingLinkError? {
        get { locked { _discoverError } }
        set { locked { _discoverError = newValue } }
    }

    /// Forces what `checkSystemHold` answers (true: a hold is reported whatever `systemLink` says).
    public var systemHold: Bool {
        get { locked { _systemHold } }
        set { locked { _systemHold = newValue } }
    }

    /// What the system holds connected (see `SystemLink`).
    public var systemLink: SystemLink {
        get { locked { _systemLink } }
        set { locked { _systemLink = newValue } }
    }

    /// Whether the pinned ring advertises, so a scan can reach it. A ring iOS holds does not advertise;
    /// set this to false for a ring that is held elsewhere (the Mac) or out of range.
    public var ringAdvertising: Bool {
        get { locked { _ringAdvertising } }
        set { locked { _ringAdvertising = newValue } }
    }

    /// Whether the pin has this phone's identifier for the ring. Without it the pinned ring held by iOS
    /// cannot be recognised and counts as another ring.
    public var pinHasIdentifier: Bool {
        get { locked { _pinHasIdentifier } }
        set { locked { _pinHasIdentifier = newValue } }
    }

    /// Another device advertises the pinned ring's address, and is seen before the ring.
    public var lookalikeAdvertising: Bool {
        get { locked { _lookalikeAdvertising } }
        set { locked { _lookalikeAdvertising = newValue } }
    }
    /// The pinned ring advertises, but the connection to it is not made before the timeout.
    public var connectionStalls: Bool {
        get { locked { _connectionStalls } }
        set { locked { _connectionStalls = newValue } }
    }

    /// iOS brings its own link to the pinned ring back this long after a connect starts (the ring came
    /// back into range, or Bluetooth was turned back on). The connect by identifier that runs alongside
    /// the scan then completes, if that is before the connect's timeout.
    public var systemLinkReturnsAfter: Duration? {
        get { locked { _systemLinkReturnsAfter } }
        set { locked { _systemLinkReturnsAfter = newValue } }
    }

    public var batteryStatus: BatteryStatus {
        get { locked { _battery } }
        set { locked { _battery = newValue } }
    }

    /// The ring's logging settings; settings writes change them, as on a real ring.
    public var settings: [RingSetting] {
        get { locked { _settings } }
        set { locked { _settings = newValue } }
    }

    /// days_ago values whose activity reply is "no data".
    public var emptyActivityDays: Set<Int> {
        get { locked { _emptyActivityDays } }
        set { locked { _emptyActivityDays = newValue } }
    }

    /// How long each write waits for the ring to be ready to take it (the Bluetooth link's wait).
    public var writeReadyAfter: Duration {
        get { locked { _writeReadyAfter } }
        set { locked { _writeReadyAfter = newValue } }
    }

    /// Called after each write, outside the fake's lock (tests use it to cancel at a chosen point).
    public var onWrite: (@Sendable (RingCommand) -> Void)? {
        get { locked { _onWrite } }
        set { locked { _onWrite = newValue } }
    }

    /// The answers to the next signal reads, one per read, in order. When it is empty, a read gets
    /// `defaultSignal`.
    public var signalAnswers: [FakeSignal] {
        get { locked { _signalAnswers } }
        set { locked { _signalAnswers = newValue } }
    }

    /// What a signal read gets when `signalAnswers` is empty: -60 dBm after 50 ms.
    public static let defaultSignal: FakeSignal = .dBm(-60, after: .milliseconds(50))

    /// Called at the start of each signal read, outside the fake's lock, with the read's number (1 for the
    /// first). Tests use it to cancel while a read is in flight.
    public var onSignalRead: (@Sendable (Int) -> Void)? {
        get { locked { _onSignalRead } }
        set { locked { _onSignalRead = newValue } }
    }

    /// The ring sends these by itself, from now on, as a script's steps would arrive: notifications nobody
    /// asked for, or a drop (`.pause` delays the steps after it).
    public func notify(_ replies: [Reply]) {
        enqueue(replies)
    }

    // MARK: - What happened

    /// Every request written, in order.
    public var writes: [GuardedWrite] { locked { _writes } }
    /// The requests written, in order.
    public var commands: [RingCommand] { writes.map(\.command) }
    public var connectCount: Int { locked { _connects } }
    public var disconnectCount: Int { locked { _disconnects } }
    /// Disconnects asked for from a task that was already cancelled (the link must still let go).
    public var disconnectsWhileCancelled: Int { locked { _disconnectsWhileCancelled } }
    /// Connects that went through the system's own link to the pinned ring (`SystemLink.pinnedRing`),
    /// also one that came back partway through the connect.
    public var connectsThroughSystemLink: Int { locked { _connectsThroughSystemLink } }
    /// Connects that reached the pinned ring by its advertisement.
    public var connectsByScan: Int { locked { _connectsByScan } }
    /// How many times the engine asked `checkSystemHold`.
    public var holdCheckCount: Int { locked { _holdChecks } }
    /// The time the last clock set wrote, if any.
    public var clockSetTo: WallSecond? { locked { _clockSetTo } }
    /// How many times `discover` was called.
    public var discoverCount: Int { locked { _discovers } }
    /// How many times `connectHeldOnly` was called, whatever it ended with.
    public var connectHeldOnlyCount: Int { locked { _heldOnlyConnects } }
    /// How many times `readSignal` was called.
    public var signalReads: Int { locked { _signalReads } }
    /// When each signal read was asked for, on `clock`.
    public var signalReadTimes: [Duration] { locked { _signalReadTimes } }
    /// Signal reads asked for while another was still in flight. A run that keeps one read in flight at a
    /// time leaves it at 0.
    public var overlappingSignalReads: Int { locked { _overlappingSignalReads } }

    // MARK: - RingLink

    public func connect(timeout: Duration) async throws {
        let error: RingLinkError? = locked { () -> RingLinkError? in
            _connects += 1
            _reachedRing = false
            if let error = _connectError {
                clock.advance(by: timeout)
                return error
            }
            let pin = RingPin(address: Self.pinnedRingAddress, peripheralID: _pinHasIdentifier ? Self.pinnedRingID : nil)
            let hold = holdNow()
            switch ConnectRoute.plan(pin: pin, hold: hold) {
            case .systemLink:
                // The system's link: the connect completes at once.
                _connectsThroughSystemLink += 1
            case .scan(let alsoConnectTo):
                // Every device that advertises the pinned ring's address, sorted as the phone's link does.
                var search = PinnedSearch(pin: pin)
                for id in (_lookalikeAdvertising ? [Self.lookalikeID] : []) + (_ringAdvertising ? [Self.pinnedRingID] : []) {
                    if search.take(address: Self.pinnedRingAddress, peripheralID: id) { break }
                }
                if search.foundPinned, _connectionStalls {
                    clock.advance(by: timeout)
                    return search.timeoutError(hold: hold)
                }
                if search.foundPinned {
                    _connectsByScan += 1
                } else if alsoConnectTo != nil, let after = _systemLinkReturnsAfter, after < timeout {
                    // iOS brings its link back partway through: the connect by identifier completes.
                    clock.advance(by: after)
                    _systemLink = _systemLink == .otherRing ? .pinnedAndOtherRing : .pinnedRing
                    _systemLinkReturnsAfter = nil
                    _connectsThroughSystemLink += 1
                } else {
                    clock.advance(by: timeout)
                    return search.timeoutError(hold: hold)
                }
            }
            _reachedRing = true
            isConnected = true
            pending.removeAll()
            arrived.removeAll()
            _lateSignals.removeAll()
            return nil
        }
        if let error { throw error }
        enqueue([.uart(SyntheticRing.packetSize())])
    }

    public func discover(timeout: Duration) async throws {
        try locked { () throws -> Void in
            _discovers += 1
            guard isConnected else { throw RingLinkError.notConnected }
            if let error = _discoverError { throw error }
        }
    }

    public func write(_ request: GuardedWrite, onlyIf check: @escaping @Sendable () -> Bool) async throws -> Bool {
        guard locked({ isConnected }) else { throw RingLinkError.notConnected }
        // As on the Bluetooth link: after any wait for the ring to be ready, right before the bytes go out.
        clock.advance(by: writeReadyAfter)
        guard check() else { return false }
        let hook = locked { () -> (@Sendable (RingCommand) -> Void)? in
            _writes.append(request)
            return _onWrite
        }
        let replies = answer(to: request.command)
        enqueue(replies)
        hook?(request.command)
        return true
    }

    public func nextEvent(timeout: Duration) async throws -> RingLinkEvent? {
        try await nextArrival(timeout: timeout)?.event
    }

    public func stampArrivals(with phoneNow: @escaping @Sendable () -> PhoneTime) {
        locked { _arrivalClock = phoneNow }
    }

    public func nextArrival(timeout: Duration) async throws -> RingArrival? {
        if let waited = locked({ arrived.isEmpty ? nil : arrived.removeFirst() }) {
            if case .disconnected = waited.event { locked { isConnected = false } }
            return waited
        }
        let event = locked { () -> RingLinkEvent? in
            let now = clock.elapsed
            if let first = pending.first, first.at <= now + timeout {
                pending.removeFirst()
                clock.advance(to: first.at)
                if case .disconnected = first.event { isConnected = false }
                return first.event
            }
            clock.advance(by: timeout)
            return nil
        }
        guard let event else { return nil }
        return RingArrival(event: event, at: locked({ _arrivalClock })?())
    }

    /// When true, `disconnectAndDrainResult` reports `completed: false` (simulating a 5-second drain timeout).
    public var disconnectDrainTimesOut: Bool {
        get { locked { _disconnectDrainTimesOut } }
        set { locked { _disconnectDrainTimesOut = newValue } }
    }

    public func disconnect() async { _ = await disconnectAndDrainResult() }

    public func disconnectAndDrain() async -> [RingLinkEvent] {
        await disconnectAndDrainResult().events
    }

    public func disconnectAndDrainResult() async -> LinkDrain {
        let cancelled = Task.isCancelled
        return locked {
            let tail = arrived.map(\.event) + pending.prefix { $0.at <= clock.elapsed }.map(\.event)
            let timedOut = _disconnectDrainTimesOut
            _disconnects += 1
            if cancelled { _disconnectsWhileCancelled += 1 }
            isConnected = false
            pending.removeAll()
            arrived.removeAll()
            _lateSignals.removeAll()
            return LinkDrain(events: tail, completed: !timedOut)
        }
    }

    /// Like the phone's link (`SystemHold.isProblem`): the pinned ring held by the system is normal and
    /// never a hold; a hold is reported only when the connect did not reach the ring and another ring is
    /// held (or when forced).
    public func checkSystemHold() async -> Bool {
        locked { () -> Bool in
            _holdChecks += 1
            return _systemHold || SystemHold.isProblem(reachedPinnedRing: _reachedRing, now: holdNow())
        }
    }

    // MARK: - RingSignalReading

    /// Connects only when the fake's "system" holds the pinned ring: the same `ConnectRoute.plan` as
    /// `connect` must give `.systemLink`, which completes at once and counts as a connect through the system
    /// link. Nothing is discovered or subscribed, so no packet-size notice is queued. Any other route throws
    /// `notHeldBySystem` at once: no connect and no scan are counted and the clock does not move. A
    /// `connectError` still applies first, as in `connect`: the clock moves by `timeout`, then it is thrown.
    public func connectHeldOnly(timeout: Duration) async throws {
        let error: RingLinkError? = locked { () -> RingLinkError? in
            _heldOnlyConnects += 1
            _reachedRing = false
            if let error = _connectError {
                _connects += 1
                clock.advance(by: timeout)
                return error
            }
            let pin = RingPin(address: nil, peripheralID: _pinHasIdentifier ? Self.pinnedRingID : nil)
            guard case .systemLink = ConnectRoute.plan(pin: pin, hold: holdNow()) else {
                return .notHeldBySystem
            }
            _connects += 1
            _connectsThroughSystemLink += 1
            _reachedRing = true
            isConnected = true
            pending.removeAll()
            arrived.removeAll()
            _lateSignals.removeAll()
            return nil
        }
        if let error { throw error }
    }

    /// One signal read, answered from `signalAnswers` (see `FakeSignal`). Without a connection it throws
    /// `notConnected`. A late answer from an earlier read that comes while this read waits is taken by this
    /// read, as a phone's link would hand it over; one that came while no read waited is dropped.
    public func readSignal(timeout: Duration) async throws -> Int? {
        let number = locked { () -> Int in
            _signalReads += 1
            _signalReadTimes.append(clock.elapsed)
            if _signalReadInFlight { _overlappingSignalReads += 1 }
            _signalReadInFlight = true
            return _signalReads
        }
        let hook = locked { _onSignalRead }
        hook?(number)
        // A second read asked for while this one is in flight is seen here.
        await Task.yield()
        let outcome = locked { () -> SignalOutcome in
            _signalReadInFlight = false
            return answerSignal(timeout: timeout)
        }
        switch outcome {
        case .reading(let dBm):
            return dBm
        case .failed(let error):
            throw error
        case .dropped:
            enqueue([.disconnect("synthetic drop")])
            throw RingLinkError.notConnected
        }
    }

    private enum SignalOutcome {
        case reading(Int?)
        case failed(RingLinkError)
        case dropped
    }

    /// The answer to the read asked for now. Called with the lock held.
    private func answerSignal(timeout: Duration) -> SignalOutcome {
        guard isConnected else { return .failed(.notConnected) }
        let now = clock.elapsed
        // Late answers that came while no read waited were dropped.
        _lateSignals.removeAll { $0.at < now }
        let answer = _signalAnswers.isEmpty ? Self.defaultSignal : _signalAnswers.removeFirst()
        let own: (at: Duration, dBm: Int)?
        switch answer {
        case .error:
            return .failed(.connectFailed("synthetic signal error"))
        case .drop:
            isConnected = false
            _lateSignals.removeAll()
            return .dropped
        case .none:
            own = nil
        case .dBm(let dBm, after: let after):
            own = (now + max(after, .zero), dBm)
        }
        let deadline = now + max(timeout, .zero)
        if let late = _lateSignals.first, late.at <= deadline, late.at <= own?.at ?? deadline {
            // An earlier read's late answer comes while this read waits: this read takes it.
            _lateSignals.removeFirst()
            if let own { addLateSignal(own) }
            clock.advance(to: late.at)
            return .reading(late.dBm)
        }
        if let own, own.at <= deadline {
            clock.advance(to: own.at)
            return .reading(own.dBm)
        }
        if let own { addLateSignal(own) }
        clock.advance(to: deadline)
        return .reading(nil)
    }

    /// Keeps a late answer until its time comes. Called with the lock held.
    private func addLateSignal(_ signal: (at: Duration, dBm: Int)) {
        _lateSignals.append(signal)
        _lateSignals.sort { $0.at < $1.at }
    }

    /// What the fake's "system" holds, sorted as the phone's link sorts it. Called with the lock held.
    private func holdNow() -> SystemHold {
        var held: [HeldPeripheral] = []
        if _systemLink == .pinnedRing || _systemLink == .pinnedAndOtherRing {
            held.append(HeldPeripheral(id: Self.pinnedRingID, name: "R09 sample"))
        }
        if _systemLink == .otherRing || _systemLink == .pinnedAndOtherRing {
            held.append(HeldPeripheral(id: Self.otherRingID, name: "R09 other"))
        }
        return SystemHold.classify(pinID: _pinHasIdentifier ? Self.pinnedRingID : nil, held: held)
    }

    // MARK: - Answers

    private func enqueue(_ replies: [Reply]) {
        locked {
            var at = max(clock.elapsed, pending.last?.at ?? .zero)
            for reply in replies {
                let event: RingLinkEvent
                switch reply {
                case .pause(let length):
                    at += length
                    continue
                case .uart(let bytes): event = .uart(bytes)
                case .bigData(let bytes): event = .bigData(bytes)
                case .disconnect(let why): event = .disconnected(why)
                }
                at += gap
                order += 1
                pending.append((at, order, event))
            }
            pending.sort { $0.at != $1.at ? $0.at < $1.at : $0.order < $1.order }
        }
    }

    private func answer(to command: RingCommand) -> [Reply] {
        let scripted: [Reply]? = locked { () -> [Reply]? in
            guard let index = scripts.firstIndex(where: { $0.match(command) }) else { return nil }
            return scripts.remove(at: index).replies
        }
        if let scripted { return scripted }
        return locked { healthyAnswer(to: command) }
    }

    /// A healthy ring's answer. Called with the lock held.
    private func healthyAnswer(to command: RingCommand) -> [Reply] {
        switch command {
        case .battery:
            return [.uart(SyntheticRing.battery(_battery))]
        case .activity(let daysAgo):
            let day = _emptyActivityDays.contains(daysAgo) || !(0...6).contains(daysAgo - midnights) ? nil
                : newestDay.adding(days: midnights - daysAgo)
            return SyntheticRing.activity(day: day).map { .uart($0) }
        case .hrLog(let day):
            // Only the ring's own last seven days are kept: a day after its today, or before that week, has
            // nothing (a phone whose date differs from the ring's asks for one: chaos loop round 4).
            if day > newestDay || day > (newestDay.adding(days: midnights) ?? newestDay) || newestDay.adding(days: max(midnights, 0) - 6).map({ day < $0 }) == true {
                return SyntheticRing.heartRateLogNoData().map { .uart($0) }
            }
            return SyntheticRing.heartRateLog(day: day).map { .uart($0) }
        case .hrv(let daysAgo):
            // Each day its own values, so a reading saved on the wrong day shows (issue 191).
            guard (0...6).contains(daysAgo - midnights) else { return [.uart(SyntheticRing.packet(RingCommandID.hrv, [0xFF]))] }
            return SyntheticRing.halfHourSeries(RingCommandID.hrv, base: 30 + 5 * min(daysAgo - midnights, 30)).map { .uart($0) }
        case .stress:
            guard midnights == 0 else { return [.uart(SyntheticRing.packet(RingCommandID.stress, [0xFF]))] }
            return SyntheticRing.halfHourSeries(RingCommandID.stress, base: 20).map { .uart($0) }
        case .settingsRead(let kind):
            guard let setting = _settings.first(where: { $0.kind == kind }) else { return [] }
            return [.uart(SyntheticRing.settingsRead(setting))]
        case .settingsWrite(let setting):
            _settings = _settings.map { $0.kind == setting.kind ? setting : $0 }
            return [.uart(SyntheticRing.settingsWriteAck(setting.kind))]
        case .setTime(let time, _):
            _clockSetTo = time
            return []
        case .v2(let type):
            let frame: [UInt8]
            switch type {
            case .sleep: frame = midnights < 0 ? SyntheticRing.emptyFrame(.sleep) : SyntheticRing.sleepFrame(midnights: midnights)
            case .spo2: frame = SyntheticRing.spo2Frame(midnights: midnights)
            case .temperature:
                // Three frames, one notification each, as the R09 sends them.
                return SyntheticRing.temperatureFrames(midnights: midnights).map { .bigData($0) }
            }
            return SyntheticRing.chunks(frame).map { .bigData($0) }
        case .liveStart, .liveStop:
            return []
        }
    }
}
#endif
