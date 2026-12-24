// RingProtocol: builds and reads 16-byte UART packets and V2 frames, and the settings profile.
// Source of truth: docs/PROTOCOL.md ONLY (clean-room). Never written from the Python BLE files
// (read_connected.py, ring_sync.py, ring_check.py, tools/probe.py) or any other client.
//
// What lives here:
// - RingBLE / RingCharacteristic: service and characteristic UUIDs (§1, §9).
// - RingPacket: a validated 16-byte UART packet (§2).
// - BigDataFrame / BigDataReassembler: V2 frames and their reassembly from notifications (§3).
// - RingCommand / EncodedCommand: the closed set of requests the app may make, and their bytes.
//   There is no public way to turn arbitrary bytes into something sendable.
// - RingSetting / SettingsProfile: the logging settings (§5).
// - ReplyTracker / CompletionRule: how the app knows a (multi-packet) reply is complete.
// - BatteryStatus / LiveReading / DeviceEvent: small replies and unsolicited packets (§5, §8).
import RingTime
