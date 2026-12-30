// RingKit: the umbrella module. `import RingKit` gives the app every module below;
// RingSync and RingHealth are separate products.
// Source of truth: each module's own (see ios/RingKit/README.md).
@_exported import RingDecode
@_exported import RingGuard
@_exported import RingIngest
@_exported import RingProtocol
@_exported import RingScores
@_exported import RingStore
@_exported import RingTime

/// A battery reading as the battery rules take it, by a name the app can use: RingStore's stored row is a `BatteryReading` too.
public typealias RingBatteryReading = RingScores.BatteryReading
