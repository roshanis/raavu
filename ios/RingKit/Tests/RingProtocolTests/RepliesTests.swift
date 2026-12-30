// RingProtocolTests: battery, live readings, unsolicited events and the Bluetooth constants.
// Source of truth: docs/PROTOCOL.md §1, §5, §8, §9. Hand-made packets with synthetic values.
import XCTest
@testable import RingProtocol

final class RepliesTests: XCTestCase {
    func testBattery() {
        XCTAssertEqual(BatteryStatus(reply: packet("03 55 01")), BatteryStatus(percent: 85, charging: true))
        XCTAssertEqual(BatteryStatus(reply: packet("03 64 00")), BatteryStatus(percent: 100, charging: false))
        XCTAssertEqual(BatteryStatus(reply: packet("03 00 00")), BatteryStatus(percent: 0, charging: false))
        XCTAssertNil(BatteryStatus(reply: packet("03 65 00")))     // above 100
        XCTAssertNil(BatteryStatus(reply: packet("03 50 02")))     // charging byte not 0 or 1
        XCTAssertNil(BatteryStatus(reply: packet("83 50 00")))     // error reply
        XCTAssertNil(BatteryStatus(reply: packet("73 0C 50 00")))
    }

    func testLiveReadings() {
        let hr = LiveReading(packet: packet("69 01 00 48"))
        XCTAssertEqual(hr?.kind, .heartRate)
        XCTAssertEqual(hr?.value, 72)
        XCTAssertEqual(hr?.isOK, true)
        let notWorn = LiveReading(packet: packet("69 01 01 00"))
        XCTAssertEqual(notWorn?.errorCode, 1)
        XCTAssertEqual(notWorn?.isOK, false)
        XCTAssertEqual(LiveReading(packet: packet("69 03 00 61"))?.kind, .spo2)
        XCTAssertNil(LiveReading(packet: packet("69 02 00 61")))
        XCTAssertNil(LiveReading(packet: packet("E9 01 00 48")))
    }

    func testDeviceEvents() {
        XCTAssertEqual(DeviceEvent(packet: packet("73 0C 50 01")), .batteryUpdate(BatteryStatus(percent: 80, charging: true)))
        XCTAssertEqual(DeviceEvent(packet: packet("73 0C C8 01")), .otherDeviceEvent(kind: 0x0C))
        XCTAssertEqual(DeviceEvent(packet: packet("73 01")), .newHeartRateData)
        XCTAssertEqual(DeviceEvent(packet: packet("73 03")), .newSpO2Data)
        XCTAssertEqual(DeviceEvent(packet: packet("73 04")), .newStepData)
        XCTAssertEqual(DeviceEvent(packet: packet("73 12")), .liveActivity)
        XCTAssertEqual(DeviceEvent(packet: packet("73 99")), .otherDeviceEvent(kind: 0x99))
        XCTAssertEqual(DeviceEvent(packet: packet("2F F4")), .packetSize(244))
        XCTAssertEqual(DeviceEvent(packet: packet("02 01")), .button(0x01))
        XCTAssertNil(DeviceEvent(packet: packet("03 50 00")))
    }

    func testBluetoothConstants() {
        XCTAssertEqual(RingBLE.uartService, "6E40FFF0-B5A3-F393-E0A9-E50E24DCCA9E")
        XCTAssertEqual(RingBLE.v2Service, "DE5BF728-D711-4E47-AF26-65E3012A5DC7")
        XCTAssertTrue(RingBLE.uartWrite.hasPrefix("6E400002-"))
        XCTAssertTrue(RingBLE.uartNotify.hasPrefix("6E400003-"))
        XCTAssertTrue(RingBLE.v2Write.hasPrefix("DE5BF72A-"))
        XCTAssertTrue(RingBLE.v2Notify.hasPrefix("DE5BF729-"))
        XCTAssertEqual(RingBLE.manufacturerCompanyID, 0x1234)
        for c in RingCharacteristic.allCases {
            // Each characteristic shares the rest of its service's UUID (or is a 16-bit UUID).
            XCTAssertEqual(c.uuid.count, c.service.count)
            XCTAssertEqual(c.uuid.dropFirst(8), c.service.dropFirst(8))
            XCTAssertTrue(c.matches(uuidString: c.uuid.lowercased()))
        }
        XCTAssertEqual(RingCharacteristic.uartWrite.writeKind, .withoutResponse)
        XCTAssertEqual(RingCharacteristic.v2Write.writeKind, .withResponse)
        XCTAssertNil(RingCharacteristic.uartNotify.writeKind)
        XCTAssertNil(RingCharacteristic.firmwareRevision.writeKind)
        XCTAssertFalse(RingCharacteristic.uartWrite.matches(uuidString: RingBLE.uartNotify))
    }
}
