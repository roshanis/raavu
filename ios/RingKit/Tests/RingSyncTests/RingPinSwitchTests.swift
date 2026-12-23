// RingSyncTests: PR 905 ring-switching identity check (`RingPin.isSameRing(as:)`).
// Synthetic addresses and UUIDs only.
import Foundation
import XCTest
@testable import RingSync

final class RingPinSwitchTests: XCTestCase {
    private let addrA = RingAddress(bytes: [0x02, 0x00, 0x00, 0x00, 0x00, 0x01])!
    private let addrB = RingAddress(bytes: [0x02, 0x00, 0x00, 0x00, 0x00, 0x02])!
    private let idA = UUID(uuidString: "11111111-1111-1111-1111-111111111111")!
    private let idB = UUID(uuidString: "22222222-2222-2222-2222-222222222222")!

    func testSameAddressIsSameRingEvenIfPeripheralIDChanged() {
        let first = RingPin(address: addrA, peripheralID: idA)
        let second = RingPin(address: addrA, peripheralID: idB)
        XCTAssertTrue(first.isSameRing(as: second))
    }

    func testDifferentAddressIsDifferentRingEvenWithSamePeripheralID() {
        let first = RingPin(address: addrA, peripheralID: idA)
        let second = RingPin(address: addrB, peripheralID: idA)
        XCTAssertFalse(first.isSameRing(as: second))
    }

    func testPairedRingWithoutAddressMatchesOnlyByPeripheralID() {
        let known = RingPin(address: addrA, peripheralID: idA)
        let samePaired = RingPin(address: nil, peripheralID: idA)
        let otherPaired = RingPin(address: nil, peripheralID: idB)
        XCTAssertTrue(known.isSameRing(as: samePaired))
        XCTAssertFalse(known.isSameRing(as: otherPaired))
        XCTAssertTrue(samePaired.isSameRing(as: known))
        XCTAssertFalse(otherPaired.isSameRing(as: known))
    }

    /// The question before a ring is chosen is stricter: an equal address with another identifier isn't enough.
    func testOnlyTheIdentifierShowsSurelyTheSameRing() {
        let saved = RingPin(address: addrA, peripheralID: idA)
        for (other, sure) in [(RingPin(address: addrA, peripheralID: idA), true), (RingPin(address: nil, peripheralID: idA), true),
                              (RingPin(address: addrA, peripheralID: idB), false), (RingPin(address: addrB, peripheralID: idA), false),
                              (RingPin(address: addrA, peripheralID: nil), false), (RingPin(address: nil, peripheralID: idB), false)] {
            XCTAssertEqual(saved.isSurely(other), sure)
            XCTAssertEqual(other.isSurely(saved), sure)
        }
    }

    func testDisjointPinsAreNeverSameRing() {
        let addressOnly = RingPin(address: addrA, peripheralID: nil)
        let idOnly = RingPin(address: nil, peripheralID: idA)
        XCTAssertFalse(addressOnly.isSameRing(as: idOnly))
    }
}
