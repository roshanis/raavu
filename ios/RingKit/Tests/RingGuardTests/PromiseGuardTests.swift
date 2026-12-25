// RingGuardTests: the ring-safety promises (docs/PROMISES.md R1, R2) on the phone's guard, with random
// packets from a fixed seed. Command ids are written out here, never read from PacketGuard, so a change to
// the allow-list fails a test. Made-up bytes only.
import Foundation
import XCTest
@testable import RingGuard
import RingTime

/// A small seeded random source (SplitMix64), so a failure always comes back the same way.
struct SeededBytes {
    private var state: UInt64
    init(_ seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    mutating func byte() -> UInt8 { UInt8(truncatingIfNeeded: next()) }
    mutating func bytes(_ n: Int) -> [UInt8] { (0..<n).map { _ in byte() } }
    mutating func pick<T>(_ items: [T]) -> T { items[Int(next() % UInt64(items.count))] }
}

final class PromiseGuardTests: XCTestCase {
    /// The UART commands the phone may ever send (docs/PROTOCOL.md), written out.
    private let allowed: Set<UInt8> = [0x01, 0x03, 0x15, 0x16, 0x2C, 0x36, 0x37, 0x38, 0x39, 0x3A, 0x43, 0x69, 0x6A]
    private let v2Allowed: [[UInt8]] = [
        [0xBC, 0x2A, 0x01, 0x00, 0xFF, 0x00, 0xFF],
        [0xBC, 0x27, 0x01, 0x00, 0xFF, 0x00, 0xFF],
        [0xBC, 0x25, 0x01, 0x00, 0x3E, 0x81, 0x02],
    ]

    private func everyContext() -> [GuardContext] {
        var out: [GuardContext] = []
        for mode in GuardMode.allCases {
            for pulled in [false, true] {
                out.append(GuardContext(buildMode: mode, markerMode: mode, hostNow: testNow, historyPulled: pulled))
            }
        }
        return out
    }

    func test_R1_powerOffAndFactoryResetAreRefusedInEveryContext() {
        var rng = SeededBytes(8)
        for cmd: UInt8 in [0x08, 0xFF] {
            for context in everyContext() {
                for _ in 0..<50 {
                    let p = packet(cmd, rng.bytes(14))
                    XCTAssertNotNil(PacketGuard.verdict(p, on: .uartWrite, context: context).refusal, "\(p)")
                    XCTAssertThrowsError(try PacketGuard.check(p, on: .uartWrite, context: context))
                }
            }
        }
    }

    func test_R1_settingsDeleteIsRefusedInEveryContext() {
        var rng = SeededBytes(3)
        for context in everyContext() {
            for cmd: UInt8 in [0x16, 0x2C, 0x36, 0x38] {
                for _ in 0..<20 {
                    XCTAssertNotNil(PacketGuard.verdict(packet(cmd, [0x03] + rng.bytes(13)), on: .uartWrite,
                                                        context: context).refusal)
                }
            }
            for _ in 0..<20 {
                XCTAssertNotNil(PacketGuard.verdict(packet(0x3A, [0x03, 0x03] + rng.bytes(12)), on: .uartWrite,
                                                    context: context).refusal)
            }
        }
    }

    func test_R1_aRandomPacketPassesOnlyWhenItsCommandIsOnTheList() {
        var rng = SeededBytes(1)
        let contexts = everyContext()
        var passed = Set<UInt8>()
        for _ in 0..<40_000 {
            let cmd = rng.byte()
            let payload: [UInt8]
            let kind = rng.next() % 3
            if kind == 0 {
                // All 00: the shape of a battery, stress or live-stop request, so allowed packets get reached.
                payload = [UInt8](repeating: 0, count: 14)
            } else if kind == 1 {
                // Looks like a read or a write, so the settings shapes get reached.
                payload = [rng.pick([0x01, 0x02, 0x03])] + (0..<13).map { _ in rng.pick([0, 0, 0, 1, 2, 3, 5, 30, 61]) }
            } else {
                payload = rng.bytes(14)
            }
            let p = packet(cmd, payload)
            let context = rng.pick(contexts)
            if PacketGuard.verdict(p, on: .uartWrite, context: context).refusal == nil {
                passed.insert(cmd)
                XCTAssertTrue(allowed.contains(cmd), String(format: "0x%02x passed", cmd))
            }
        }
        XCTAssertFalse(passed.isEmpty, "no random packet ever passed")

        // A bad checksum, a short packet and any other V2 request are refused; any other characteristic too.
        let full = GuardContext(buildMode: .live, markerMode: .live, hostNow: testNow, historyPulled: true)
        var bad = packet(0x03)
        bad[15] ^= 1
        XCTAssertNotNil(PacketGuard.verdict(bad, on: .uartWrite, context: full).refusal)
        XCTAssertNotNil(PacketGuard.verdict(Array(packet(0x03).prefix(15)), on: .uartWrite, context: full).refusal)
        for _ in 0..<2000 {
            let v2 = [0xBC] + rng.bytes(6)
            let ok = PacketGuard.verdict(v2, on: .v2Write, context: full).refusal == nil
            XCTAssertEqual(ok, v2Allowed.contains(v2))
        }
        for frame in v2Allowed { XCTAssertNil(PacketGuard.verdict(frame, on: .v2Write, context: full).refusal) }
        let other = "00002A19-0000-1000-8000-00805F9B34FB"   // a standard characteristic, not the ring's write
        XCTAssertNotNil(PacketGuard.verdict(packet(0x03), characteristic: other, context: full).refusal)
    }

    /// 3B is the setting other apps use for ring gestures. A test build once read it (`3B 01 01`); nothing sends
    /// it now, in any shape: the read, every write, the prayer counter `3B 02 01 03`, and any byte after them.
    /// The same goes for 3C, for the event ids 02 and 1D, and for A1, which is forbidden by name.
    func test_R1_noGestureOrEventCommandPassesInAnyContext() {
        let golden = try? GuardGolden.load()
        XCTAssertNotNil(golden)
        var payloads: [[UInt8]] = [[], [0x01], [0x02], [0x03], [0x04], [0x05], [0x06], [UInt8](repeating: 0xFF, count: 14)]
        for b1 in 0...255 {
            for b2: UInt8 in [0x00, 0x01, 0x02, 0x03, 0x05, 0x07, 0xFF] { payloads.append([UInt8(b1), b2]) }
        }
        for mode: UInt8 in 0...10 {
            for strength: UInt8 in [0x00, 0x01, 0x05, 0x0A] { payloads.append([0x02, 0x01, mode, strength]) }
        }
        for offset in 3...14 {
            for value: UInt8 in [0x01, 0x05, 0xFF] {
                var payload = [UInt8](repeating: 0, count: 14)
                payload[0] = 0x01
                payload[1] = 0x01
                payload[offset - 1] = value
                payloads.append(payload)
            }
        }
        for tail: [UInt8] in [[0x01], [0x0A, 0x00, 0x01], [0xFF]] { payloads.append([0x02, 0x01, 0x03] + tail) }
        XCTAssertTrue(payloads.contains([0x01, 0x01]))
        for context in everyContext() {
            for payload in payloads {
                for cmd: UInt8 in [0x3B, 0x3C, 0x02, 0x1D] {
                    XCTAssertEqual(PacketGuard.verdict(packet(cmd, payload), on: .uartWrite, context: context).refusal?.kind,
                                   .notOnAllowList, "\(PacketGuard.hex(cmd)) \(payload) \(context)")
                }
                XCTAssertEqual(PacketGuard.verdict(packet(0xA1, payload), on: .uartWrite, context: context).refusal?.kind,
                               .forbiddenCommand)
            }
        }
        // The Mac's guard refuses every one it was asked about too, the read and three writes among them.
        let rows = (golden?.cases ?? []).filter { $0.channel == "uart" && $0.hex.count == 32 }
        for shape: [UInt8] in [[0x01, 0x01], [0x02, 0x01, 0x01, 0x05], [0x02, 0x01, 0x00, 0x05], [0x02, 0x01, 0x03, 0x05]] {
            let key = packet(0x3B, shape).map { PacketGuard.hex($0) }.joined()
            XCTAssertTrue(rows.contains { $0.hex == key }, "golden lacks \(key)")
        }
        for row in rows where row.hex.hasPrefix("3b") || row.hex.hasPrefix("3c") {
            XCTAssertGreaterThanOrEqual(row.reason, 0, row.hex)
        }
    }

    func test_R2_theClockIsNeverSetBeforeTheHistoryIsRead() {
        let p = packet(0x01, clockPayload(testNow))
        for mode in GuardMode.allCases {
            let before = GuardContext(buildMode: mode, markerMode: mode, hostNow: testNow, historyPulled: false)
            XCTAssertNotNil(PacketGuard.verdict(p, on: .uartWrite, context: before).refusal, "\(mode)")
        }
        let after = GuardContext(buildMode: .owner, markerMode: .owner, hostNow: testNow, historyPulled: true)
        XCTAssertNil(PacketGuard.verdict(p, on: .uartWrite, context: after).refusal)
    }
}
