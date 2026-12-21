import Foundation

// Ring nearby's rules and words (the Ring nearby design, sections 5.2 to 5.8), kept apart from Bluetooth
// so they are tested on Linux: from raw signal readings to Closer, Further or About the same; when a
// session may start and how many are left today; the "connected now" line; how a session ended; and
// every text of the page. Pure: no clock is read here. Every time comes in as an argument, in seconds on
// the session's clock (0 at the tap), so the tests use made-up numbers only.
//
// Nothing here talks to the ring. Raavu sends no command to the ring for Ring nearby: the phone only
// reads the strength of the signal on its own side, over the link iOS already holds.

// MARK: - The meter
//
// Everything from here to "End of the meter" is used only by the closer or further meter, and is tested in
// NearbySignalTests.swift; nothing below the block uses anything in it.

/// What the meter says now.
public enum SignalState: Equatable, Sendable {
    /// No level yet in this session: fewer than 3 valid readings so far.
    case starting
    /// About the same.
    case steady
    /// The level rose by at least `SignalTrend.stepDB` since the reference.
    case closer
    /// The level fell by at least `SignalTrend.stepDB` since the reference.
    case further
    /// A level existed, but the window now has fewer than 3 readings (for example after misses). The
    /// reference is kept.
    case waiting
}

/// A step of `SignalTrend.stepDB` crossed: the page plays one haptic and, with VoiceOver on, one
/// announcement, through `AnnouncementGate`. Settling into About the same is no event.
public enum SignalEvent: Equatable, Sendable {
    case closer
    case further
}

/// From raw readings to Closer, Further or About the same (design 5.4).
///
/// Feed every read to `add(dBm:at:)`, in the order the reads were asked, with `seconds` on the session's
/// clock (it never goes back). The rules, as the tests pin them:
/// 1. Valid: an integer from -110 to -1 dBm (`validRange`). nil (no answer, or an error), 127, 0 and
///    above, and below -110 are misses: they never enter the window, but the call still moves the clock
///    on, so old readings can drop out.
/// 2. Window: the valid readings no more than `windowSeconds` (8 s) old at this call (a reading exactly
///    8 s old is still in), and of those at most the newest `windowCount` (5).
/// 3. Level: with 5 or 3 readings their median; with 4, the median of the newest 3; with fewer than 3,
///    no level.
/// 4. Reference: the first level of the session. That first level also makes the state About the same
///    (`.steady`), with no event.
/// 5. Trend, at every call that leaves a level (a miss included, since time moved on): level minus
///    reference at least +6 dB (`stepDB`) is Closer, at most -6 dB is Further; either way the reference
///    becomes this level, the change time becomes `seconds`, and the call returns the event. Otherwise a
///    Closer or Further state becomes About the same once `seconds` minus the change time is at least
///    `settleSeconds` (5 s), with no event; else it stays.
/// 6. Waiting is shown on top of the trend: while the window has fewer than 3 readings after a level
///    existed, the state is `.waiting`, and the reference, the trend (Closer, Further or About the same)
///    and the change time are kept. When a level comes back, rule 5 goes on from them.
/// 7. Events: one each time the reference moves (each 6 dB step crossed), also when the state was
///    already Closer or Further.
public struct SignalTrend: Equatable, Sendable {
    /// Valid readings, in dBm. 127 (believed to mean "not available"), 0 and above, and below -110 are not.
    public static let validRange = -110 ... -1
    /// How far back the window reaches, in seconds.
    public static let windowSeconds: Double = 8
    /// At most this many readings, the newest, are in the window.
    public static let windowCount = 5
    /// The step, in dB, that makes Closer or Further.
    public static let stepDB = 6
    /// Closer or Further settles into About the same after this many seconds without a new step.
    public static let settleSeconds: Double = 5
    /// The signal bar's steps: at or above the first, 5 bars; at or above the second, 4; and so on; below
    /// the last, 1. A strength, not a distance.
    public static let barSteps = [-60, -70, -80, -90]

    private struct Sample: Equatable, Sendable {
        var at: Double
        var dBm: Int
    }

    private var window: [Sample] = []
    /// The first level of the session, then the level of each step crossed. nil before the first level.
    private(set) var reference: Int?
    /// Closer, Further or About the same, kept through `.waiting`.
    private var trend: SignalState = .starting
    /// When the last step was crossed.
    private var changedAt: Double?

    /// What the meter says now.
    public private(set) var state: SignalState = .starting
    /// The median of the window, in dBm, or nil when the window has fewer than 3 readings.
    public private(set) var level: Int?

    public init() {}

    /// The signal bar, 1 to 5, or 0 (an empty bar) without a level.
    public var bars: Int {
        guard let level else { return 0 }
        return 1 + Self.barSteps.filter { level >= $0 }.count
    }

    /// Adds one read (nil for a miss) at `seconds` on the session's clock. Returns the event when a 6 dB
    /// step was crossed, else nil.
    public mutating func add(dBm: Int?, at seconds: Double) -> SignalEvent? {
        if let dBm, Self.validRange.contains(dBm) {
            window.append(Sample(at: seconds, dBm: dBm))
        }
        window.removeAll { seconds - $0.at > Self.windowSeconds }
        if window.count > Self.windowCount {
            window.removeFirst(window.count - Self.windowCount)
        }
        level = Self.median(window.map(\.dBm))

        guard let level else {
            state = reference == nil ? .starting : .waiting
            return nil
        }
        guard let reference else {
            self.reference = level
            trend = .steady
            state = .steady
            return nil
        }
        var event: SignalEvent?
        if level - reference >= Self.stepDB {
            event = .closer
        } else if level - reference <= -Self.stepDB {
            event = .further
        }
        if let event {
            self.reference = level
            changedAt = seconds
            trend = event == .closer ? .closer : .further
        } else if trend == .closer || trend == .further, let changedAt, seconds - changedAt >= Self.settleSeconds {
            trend = .steady
        }
        state = trend
        return event
    }

    /// With 5 or 3 values their median; with 4, the median of the newest 3; fewer than 3, nil. The values
    /// are oldest first.
    private static func median(_ values: [Int]) -> Int? {
        guard values.count >= 3 else { return nil }
        let odd = values.count % 2 == 0 ? Array(values.dropFirst()) : values
        return odd.sorted()[odd.count / 2]
    }
}

/// At most one haptic and one VoiceOver announcement per `spacingSeconds` (3 s). An event inside the 3 s
/// is dropped, not queued, and a dropped event does not start the 3 s again: the next event is let
/// through once at least 3 s have passed since the last one let through.
public struct AnnouncementGate: Equatable, Sendable {
    /// The least time between two events let through, in seconds.
    public static let spacingSeconds: Double = 3

    private var lastAllowed: Double?

    public init() {}

    /// Whether an event at `seconds` (on the session's clock) is played. True also records it.
    public mutating func allows(at seconds: Double) -> Bool {
        if let lastAllowed, seconds - lastAllowed < Self.spacingSeconds { return false }
        lastAllowed = seconds
        return true
    }
}

/// One read, as the app hands it to the page: nil `dBm` for a miss, `at` on the session's clock. The
/// sequence number makes two equal readings in a row two changes. Kept in memory on the page only.
public struct NearbyReading: Equatable, Sendable {
    public var sequence: Int
    public var dBm: Int?
    public var at: Duration

    public init(sequence: Int, dBm: Int?, at: Duration) {
        self.sequence = sequence
        self.dBm = dBm
        self.at = at
    }
}

/// What Ring nearby's page shows during a session, worked out from the readings in the order they came.
/// The app's model (never the page) hands it each `NearbyReading` as it arrives, so no reading is lost to
/// a view update. It feeds `SignalTrend` and `AnnouncementGate`: each event the trend reports and the gate
/// lets through becomes `event`, and `eventCount` grows by one, so the page plays one haptic and posts one
/// VoiceOver announcement each time `eventCount` changes. An event inside the gate's 3 s is not played and
/// does not start the 3 s again.
public struct NearbyMeter: Equatable, Sendable {
    private var trend = SignalTrend()
    private var gate = AnnouncementGate()
    /// How many readings came in this session, misses included. 0 until the first one: the page says
    /// "Connecting to your ring…" until then.
    public private(set) var readings = 0
    /// The last event let through, or nil before the first.
    public private(set) var event: SignalEvent?
    /// How many events were let through: one more for each.
    public private(set) var eventCount = 0

    public init() {}

    /// Starting, About the same, Closer, Further or waiting.
    public var state: SignalState { trend.state }
    /// The signal bar, 1 to 5, or 0 without a level.
    public var bars: Int { trend.bars }
    /// The level in dBm, or nil without one.
    public var level: Int? { trend.level }

    /// The big word on the page.
    public var word: String {
        switch state {
        case .starting: return NearbyWording.starting
        case .steady: return NearbyWording.steady
        case .closer: return NearbyWording.closer
        case .further: return NearbyWording.further
        case .waiting: return NearbyWording.waiting
        }
    }

    /// The meter's VoiceOver value: for About the same, Closer or Further the word, then the bar when there
    /// is one ("Closer, Signal 3 of 5"); otherwise "Reading the signal…" or the waiting line.
    public var voiceOverValue: String {
        switch state {
        case .starting: return NearbyWording.starting
        case .waiting: return NearbyWording.waiting
        case .steady, .closer, .further:
            return bars > 0 ? word + ", " + NearbyWording.signalBarValue(bars) : word
        }
    }

    /// Takes the next reading. Readings come in the order they were read.
    public mutating func take(_ reading: NearbyReading) {
        let seconds = Self.seconds(reading.at)
        readings += 1
        guard let next = trend.add(dBm: reading.dBm, at: seconds), gate.allows(at: seconds) else { return }
        event = next
        eventCount += 1
    }

    /// A time on the session's clock in seconds, with its fraction (`Duration`'s seconds and attoseconds).
    public static func seconds(_ duration: Duration) -> Double {
        let (seconds, attoseconds) = duration.components
        return Double(seconds) + Double(attoseconds) / 1e18
    }
}

extension NearbyWording {
    /// The meter's VoiceOver label (its value is `NearbyMeter.voiceOverValue`).
    public static let signalLabel = "Signal"

    /// The line under a disabled Start looking, or nil when a session may start. The first that applies:
    /// sample mode; a sync running, the ring chooser searching or a test running (`busy`); no sessions left
    /// today (`dailyLimit`); then the "connected now" line unless it is `inRange`. The app's model makes the
    /// same checks itself before it starts a session.
    public static func refusal(sampleMode: Bool, syncRunning: Bool, choosingRing: Bool, testRunning: Bool,
                               sessionsLeft: Int, range: NearbyRange) -> String? {
        if sampleMode { return Self.sampleMode }
        if syncRunning || choosingRing || testRunning { return busy }
        if sessionsLeft <= 0 { return dailyLimit }
        if range != .inRange { return line(for: range) }
        return nil
    }
}

// MARK: - End of the meter

/// When a session may start, and its limits (design 5.2, 5.3 and 5.6).
public enum NearbyPolicy {
    /// How long the held-link connect may take.
    public static let connectSeconds = 20
    /// A session stops by itself this long after the tap.
    public static let sessionSeconds = 180
    /// The next read is asked for this long after the previous answer.
    public static let readIntervalSeconds = 1
    /// After a read that timed out, the next read is asked for this long after the timeout instead, so a
    /// late answer finds no read waiting and is dropped.
    public static let quietAfterTimeoutSeconds = 3
    /// How long one read waits for its answer.
    public static let readTimeoutSeconds = 2
    /// This many misses in a row end the session.
    public static let maxMisses = 5
    /// How often the page asks for the "connected now" line while no session runs.
    public static let rangePollSeconds = 3
    /// Sessions a day, counted from the tap on the phone's local calendar day.
    public static let maxSessionsPerDay = 10

    /// Whether Ring nearby (or the blink test) may take the ring's connection now: only while no sync
    /// runs, the ring chooser is not searching, no page holds the link, and no test runs. The app's other
    /// checks (a chosen ring, not the sample, the "connected now" line, sessions left today) come after.
    public static func mayStart(syncRunning: Bool, choosingRing: Bool, linkHeld: Bool, testRunning: Bool) -> Bool {
        !syncRunning && !choosingRing && !linkHeld && !testRunning
    }

    /// How many sessions may still start today. `stored` is the saved day and count (nil when nothing is
    /// saved); `today` is today's day in the same form (the app uses one form, for example "2026-11-19").
    /// Only a stored day equal to `today` counts; any other day, earlier or later, gives the full number.
    /// A stored count above the limit gives 0, and a count below 0 counts as 0.
    public static func sessionsLeft(stored: (day: String, count: Int)?, today: String) -> Int {
        guard let stored, stored.day == today else { return maxSessionsPerDay }
        return maxSessionsPerDay - min(maxSessionsPerDay, max(0, stored.count))
    }
}

/// The "connected now" line (design 5.7).
public enum NearbyRange: Equatable, Sendable {
    /// Raavu may not use Bluetooth.
    case allowedNot
    /// Bluetooth is off.
    case off
    /// Not known yet (Bluetooth starting, or the app's own connection just ended).
    case unknown
    /// iOS holds the chosen ring now, so it is within Bluetooth range.
    case inRange
    /// iOS does not hold the chosen ring now.
    case notInRange

    /// Asked in this order, the first that applies wins: not allowed; then Bluetooth off (`poweredOn`
    /// false), or not known (`poweredOn` nil); then paired to this phone: true in range, false not in
    /// range, nil not known.
    public static func decide(notAllowed: Bool, poweredOn: Bool?, paired: Bool?) -> NearbyRange {
        if notAllowed { return .allowedNot }
        switch poweredOn {
        case false?: return .off
        case nil: return .unknown
        case true?: break
        }
        switch paired {
        case true?: return .inRange
        case false?: return .notInRange
        case nil: return .unknown
        }
    }
}

/// How a session ended, in the page's terms (design 5.5). The app maps the run's ending to one of these;
/// the run's "not reached" with its error becomes `.notReached`, `.bluetoothOff` or `.bluetoothNotAllowed`.
public enum NearbyEnd: Equatable, Sendable {
    /// 3 minutes since the tap.
    case timeUp
    /// iOS did not hold the ring when asked, so nothing was tried.
    case notHeld
    /// The connect failed or took too long.
    case notReached
    /// The connect failed because Bluetooth is off.
    case bluetoothOff
    /// The connect failed because Raavu may not use Bluetooth.
    case bluetoothNotAllowed
    /// The connection dropped.
    case linkDropped
    /// 5 misses in a row.
    case signalUnreadable
    /// Stop, leaving the page, the app no longer active, or the background time running out.
    case cancelled
    /// A second start on the same run.
    case alreadyRunning
}

/// Ring nearby's words (design 5.8), tested word for word. Bluetooth off or not allowed use the existing
/// `RingWording.bluetoothOff` and `RingWording.bluetoothNotAllowed`.
public enum NearbyWording {
    public static let entry = "Ring nearby"
    public static let title = "Ring nearby"
    public static let about =
        "Walk around slowly with your phone. About once a second, Raavu reads how strong your ring's Bluetooth signal is and gives a rough idea whether you are getting closer or further. Raavu sends no command to the ring for this."
    public static let limits =
        "It works only while your ring is paired to this iPhone and within Bluetooth range. It shows no map and no distance, and it can't find a ring that is out of range, out of battery or connected to another phone or computer. Walls, your body and how you hold the phone change the signal, so give it a few seconds."
    public static let inRange = "This iPhone is connected to your ring now, so it is within Bluetooth range."
    public static let notInRange =
        "This iPhone isn't connected to your ring right now. It may be out of range, out of battery or connected to another phone or computer."
    public static let rangeUnknown = "Checking whether this iPhone is connected to your ring…"
    public static let start = "Start looking"
    public static let again = "Look again"
    public static let stop = "Stop"
    public static let connecting = "Connecting to your ring…"
    public static let starting = "Reading the signal…"
    public static let closer = "Closer"
    public static let further = "Further"
    public static let steady = "About the same"
    public static let waiting = "No new reading. Hold still for a moment."
    public static let hintSteady = "Move a few steps and watch the word."
    public static let timeUp = "Stopped after 3 minutes to save battery. Tap Look again to go on."
    public static let notReached =
        "Raavu couldn't reach your ring. It may be out of range, out of battery or connected to another phone or computer. Try again from another room."
    public static let linkLost =
        "The connection to your ring dropped. It may now be out of range. Go back to where the signal was stronger and tap Look again."
    public static let unreadable =
        "This iPhone is connected to your ring, so it is within Bluetooth range, but it can't read how strong the signal is right now."
    public static let busy = "Your ring is syncing. You can start when the sync is done."
    public static let dailyLimit =
        "That's 10 looks today. To save your ring's battery, Ring nearby can look again tomorrow."
    public static let stopped = "Stopped."
    public static let sampleMode = "Ring nearby needs your own ring."

    /// "2:41 left": minutes and seconds left in the session, from whole seconds on the session clock.
    /// Below 0 reads as "0:00 left".
    public static func timeLeft(seconds: Int) -> String {
        let s = max(0, seconds)
        return String(format: "%d:%02d left", s / 60, s % 60)
    }

    /// "Signal 3 of 5": the signal bar's VoiceOver value.
    public static func signalBarValue(_ bars: Int) -> String {
        "Signal \(bars) of 5"
    }

    /// The "connected now" line for a range state.
    public static func line(for range: NearbyRange) -> String {
        switch range {
        case .allowedNot: return RingWording.bluetoothNotAllowed
        case .off: return RingWording.bluetoothOff
        case .unknown: return rangeUnknown
        case .inRange: return inRange
        case .notInRange: return notInRange
        }
    }

    /// The line after a session ended, or nil when there is nothing to show (a second start on the same run).
    public static func line(for end: NearbyEnd) -> String? {
        switch end {
        case .timeUp: return timeUp
        case .notHeld: return notInRange
        case .notReached: return notReached
        case .bluetoothOff: return RingWording.bluetoothOff
        case .bluetoothNotAllowed: return RingWording.bluetoothNotAllowed
        case .linkDropped: return linkLost
        case .signalUnreadable: return unreadable
        case .cancelled: return stopped
        case .alreadyRunning: return nil
        }
    }
}
