// RingHealthTests: the device every sample names, and the identifiers, never carry a ring name, a device
// address or a random identifier.
// Source of truth: HealthDevice and HealthIDs (HealthSample.swift). Synthetic days only.
import Foundation
import XCTest
import RingHealth
import RingTime

final class HealthDeviceTests: XCTestCase {
    func testNoRingNameOrIdentifier() throws {
        XCTAssertEqual(HealthDevice.name, "Ring")
        XCTAssertEqual(HealthDevice.model, "R09")
        let day = H.day("2026-11-18")
        var texts = [HealthDevice.name, HealthDevice.model, HealthIDs.prefix, HealthIDs.bed(wakeDay: day)]
        texts += (0..<96).map { HealthIDs.steps(slot: day.midnight.adding(minutes: 15 * $0)!) }
        texts += (0..<HealthIDs.maxStages).map { HealthIDs.stage(wakeDay: day, place: $0) }
        let patterns = [
            "R09_[0-9A-Fa-f]{4}",                                                   // the ring's advertised name
            "[0-9A-Fa-f]{2}([:-])([0-9A-Fa-f]{2}\\1){4}[0-9A-Fa-f]{2}",             // a device address
            "[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}",   // a UUID
        ]
        for pattern in patterns {
            let regex = try NSRegularExpression(pattern: pattern)
            for text in texts {
                let found = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text))
                XCTAssertNil(found, "\(text) matches \(pattern)")
            }
        }
        // The patterns do find what they look for.
        let probe = try NSRegularExpression(pattern: patterns[0])
        let sample = "R09_" + "00AA"
        XCTAssertNotNil(probe.firstMatch(in: sample, range: NSRange(sample.startIndex..., in: sample)))
        // Every identifier starts with the prefix and holds only ASCII letters, digits, ".", "-" and ":".
        for id in texts.dropFirst(3) {
            XCTAssertTrue(id.hasPrefix("roshiring."), id)
            XCTAssertTrue(id.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || ".-:".contains($0)) }, id)
        }
    }
}
