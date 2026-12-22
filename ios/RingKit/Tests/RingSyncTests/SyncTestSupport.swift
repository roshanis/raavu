// RingSyncTests: shared set-up. Synthetic data only: a made-up ring (FakeRing) and an in-memory database.
import Foundation
import XCTest
@testable import RingSync
import RingKit

enum SyncFixture {
    /// The ring's and the phone's "today" in these tests.
    static let today = RingDay(iso: "2026-11-10")!
    /// The phone's wall clock when a test sync starts.
    static let start = WallSecond(iso: "2026-11-10T08:00:00")!

    static func day(_ daysAgo: Int) -> RingDay { today.adding(days: -daysAgo)! }

    /// The wall clock `elapsed` after the start (the fake's virtual time moves it on, never back), moved by
    /// `shift` whole seconds, added on its own so a negative shift is never cut toward zero with the
    /// elapsed time's fraction.
    static func wall(after elapsed: Duration, shift: Int64 = 0) -> WallSecond {
        WallSecond(secondsSince1970: start.secondsSince1970 + elapsed.components.seconds + shift)!
    }

    /// Short safety nets, so the virtual time of a test stays small. The rules are the same.
    static let timeouts = SyncTimeouts(connect: .seconds(10), discovery: .seconds(10), firstReply: .seconds(5),
                                       stall: .seconds(3), request: .seconds(20), bigDataRequest: .seconds(30),
                                       optionalReply: .seconds(1), endMarkerGrace: .seconds(1),
                                       bigDataFrameGap: .seconds(3), settle: .seconds(1), maxFailuresInARow: 2)

    /// The rows a healthy full pull stores: 7 days × 3 activity slots, 7 × 22 heart-rate readings,
    /// 7 × 48 HRV slots, 48 stress slots, one night, two days × 24 hours of SpO2, and three days × 48
    /// temperatures (one V2 frame per day, as the R09 sends them).
    static let fullRows = ["steps": 21, "hr": 154, "hrv": 336, "stress": 48, "sleep_sessions": 1, "spo2": 48,
                           "temp": 144]
}

/// A fake ring, a history and an engine wired together.
final class SyncHarness {
    let fake: FakeRing
    let history: RingHistory
    let engine: SyncEngine
    let progress: ProgressLog

    init(build: GuardMode = .readOnly, marker: GuardMode = .owner, settingsWrites: Bool = true) throws {
        let fake = FakeRing(today: SyncFixture.today)
        let clock = fake.clock
        let log = ProgressLog()
        progress = log
        self.fake = fake
        history = try RingHistory.inMemory()
        engine = SyncEngine(link: fake, history: history, buildMode: build, settingsWrites: settingsWrites,
                            markerMode: { marker },
                            wallNow: { SyncFixture.wall(after: clock.elapsed) }, clock: clock,
                            timeouts: SyncFixture.timeouts, onProgress: { log.append($0) })
    }

    func run(_ options: SyncOptions = SyncOptions()) async -> SyncResult {
        await engine.run(options)
    }

    /// Stored samples of one kind.
    func count(_ kind: String) throws -> Int {
        try history.database.connection.scalar("SELECT COUNT(*) FROM samples WHERE kind = ?", [.text(kind)])?.int ?? 0
    }

    /// Raw reply rows stored under a label.
    func rawCount(label: String) throws -> Int {
        try history.database.connection.scalar("SELECT COUNT(*) FROM raw_packets WHERE label = ?",
                                               [.text(label)])?.int ?? 0
    }

    struct Run: Equatable {
        var status: String
        var notes: String
    }

    /// Every logged run.
    func runs() throws -> [Run] {
        try history.database.connection.query("SELECT status, notes FROM sync_runs ORDER BY synced_at").map {
            Run(status: $0[0].string ?? "", notes: $0[1].string ?? "")
        }
    }

    /// Temperature readings stored for the day `daysAgo` before the test's today.
    func temps(daysAgo: Int) throws -> [SeriesPoint] {
        let day = SyncFixture.day(daysAgo)
        return try history.database.series(kind: "temp", start: day.midnight, end: day.adding(days: 1)!.midnight)
    }

    /// The raw rows stored under a label, as bytes, one list per batch, in the order they were stored.
    func rawBatches(label: String) throws -> [[[UInt8]]] {
        var batches: [[[UInt8]]] = []
        var lastBatch: Int64? = nil
        for row in try history.database.rawPackets() where row.label == label {
            let bytes = PacketHex.decode(row.hex) ?? []
            if batches.isEmpty || row.batch != lastBatch {
                batches.append([bytes])
            } else {
                batches[batches.count - 1].append(bytes)
            }
            lastBatch = row.batch
        }
        return batches
    }

    /// The statuses of the steps for `command`, in order.
    func statuses(_ result: SyncResult, _ command: RingCommand) -> [SyncStepStatus] {
        result.steps.filter { $0.command == command }.map(\.status)
    }
}

/// Progress reports, collected from the engine's actor.
final class ProgressLog: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [SyncProgress] = []
    /// Called on the engine's actor with each report, after it is logged: a test looks at what is
    /// stored at that moment.
    var onAppend: ((SyncProgress) -> Void)?

    func append(_ progress: SyncProgress) {
        lock.lock()
        items.append(progress)
        let hook = onAppend
        lock.unlock()
        hook?(progress)
    }

    var all: [SyncProgress] {
        lock.lock()
        defer { lock.unlock() }
        return items
    }
}

/// Whether a command is a history request.
func isHistory(_ command: RingCommand) -> Bool {
    switch command {
    case .activity, .hrLog, .hrv, .stress, .v2: return true
    default: return false
    }
}

@Sendable func isSetTime(_ command: RingCommand) -> Bool {
    if case .setTime = command { return true }
    return false
}
