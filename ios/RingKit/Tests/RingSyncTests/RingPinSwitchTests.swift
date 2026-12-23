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

    /// Any device can advertise the address, so with another identifier it isn't known to be the same ring.
    func testSameAddressWithAnotherPeripheralIDIsNotKnownToBeTheSameRing() {
        let first = RingPin(address: addrA, peripheralID: idA)
        let second = RingPin(address: addrA, peripheralID: idB)
        XCTAssertFalse(first.isSameRing(as: second))
        XCTAssertFalse(RingPin(address: addrA).isSameRing(as: first))
        XCTAssertTrue(first.isSameRing(as: first))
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

    func testDisjointPinsAreNeverSameRing() {
        let addressOnly = RingPin(address: addrA, peripheralID: nil)
        let idOnly = RingPin(address: nil, peripheralID: idA)
        XCTAssertFalse(addressOnly.isSameRing(as: idOnly))
    }
}
