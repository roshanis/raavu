import Foundation
import HealthKit
import RingHealth

/// The only code in the app that talks to HealthKit. It asks to write two kinds, steps and sleep, and
/// reads nothing: no query of any sort, and no background delivery. It saves RingHealth's samples, each
/// with its sync identifier and version (so Health replaces an older copy instead of adding a second one)
/// and the fixed device "Ring" by "Colmi", model "R09"; and it deletes only what this app saved.
final class HealthKitWriter: HealthWriting, @unchecked Sendable {
    /// A sample whose kind and value do not go together; never made by RingHealth's mapping.
    struct UnusableSample: Error {}

    /// Whether this device has Health at all (not on every iPad, for example).
    static var isAvailable: Bool { HKHealthStore.isHealthDataAvailable() }

    private let store = HKHealthStore()
    private let stepType = HKQuantityType(.stepCount)
    private let sleepType = HKCategoryType(.sleepAnalysis)
    /// Every sample names the device only by these three fields; the ring's advertised name and addresses
    /// never reach Health.
    private let device = HKDevice(name: HealthDevice.name, manufacturer: HealthDevice.manufacturer,
                                  model: HealthDevice.model, hardwareVersion: nil, firmwareVersion: nil,
                                  softwareVersion: nil, localIdentifier: nil, udiDeviceIdentifier: nil)

    /// Apple's sheet: may Raavu write steps and sleep? Nothing is asked to be read. Returns at once,
    /// with no sheet, once the person has answered for both kinds.
    func requestPermission() async throws {
        try await store.requestAuthorization(toShare: [stepType, sleepType], read: [])
    }

    func status(_ kind: HealthKind) -> HealthShareStatus {
        switch store.authorizationStatus(for: sampleType(kind)) {
        case .sharingAuthorized: return .allowed
        case .sharingDenied: return .refused
        case .notDetermined: return .notAsked
        @unknown default: return .refused
        }
    }

    func save(_ samples: [HealthSample]) async throws {
        guard !samples.isEmpty else { return }
        try await store.save(samples.map { try object($0) })
    }

    /// Deletes this app's samples of `kind` whose sync identifier is one of `syncIDs`. An identifier with no
    /// sample counts nothing (check M4).
    func delete(syncIDs: [String], kind: HealthKind) async throws -> Int {
        guard !syncIDs.isEmpty else { return 0 }
        let predicate = HKQuery.predicateForObjects(withMetadataKey: HKMetadataKeySyncIdentifier,
                                                    allowedValues: syncIDs)
        return try await deleteMatching(kind, predicate)
    }

    /// Deletes every sample of `kind` that this app saved: chosen by their source, this app
    /// (`HKSource.default()`). If that delete fails or finds nothing, the samples are chosen by `knownIDs`
    /// instead (every identifier in the ledger and every one the window's groups can have). After a failure, or when
    /// that finds some that choosing by source did not, older entries may be left: it throws `HealthRemovedByIDOnly`.
    func deleteAllFromThisApp(_ kind: HealthKind, knownIDs: [String]) async throws -> Int {
        let bySource: Int
        do {
            bySource = try await deleteMatching(kind, HKQuery.predicateForObjects(from: HKSource.default()))
        } catch {
            throw HealthRemovedByIDOnly(removed: try await delete(syncIDs: knownIDs, kind: kind))
        }
        if bySource > 0 { return bySource }
        let byID = try await delete(syncIDs: knownIDs, kind: kind)
        guard byID == 0 else { throw HealthRemovedByIDOnly(removed: byID) }
        return 0
    }

    /// One delete. Apple does not say what a delete that matches nothing returns; if it is Health's "no
    /// data" error (`HKError.Code.errorNoData`), it counts as nothing deleted, not as a failure, so a sweep
    /// of identifiers that are not in Health cannot stop every run (check M4).
    private func deleteMatching(_ kind: HealthKind, _ predicate: NSPredicate) async throws -> Int {
        do {
            return try await store.deleteObjects(of: sampleType(kind), predicate: predicate)
        } catch let error as HKError where error.code == .errorNoData {
            return 0
        }
    }

    private func sampleType(_ kind: HealthKind) -> HKSampleType {
        switch kind {
        case .steps: return stepType
        case .sleep: return sleepType
        }
    }

    /// The HealthKit sample for one of RingHealth's: steps as a count over the slot, sleep as one value of
    /// sleep analysis, with the sync identifier, the version and, for a night that has one, the time zone.
    private func object(_ sample: HealthSample) throws -> HKSample {
        var metadata: [String: Any] = [
            HKMetadataKeySyncIdentifier: sample.syncID,
            HKMetadataKeySyncVersion: NSNumber(value: sample.version),
        ]
        if let zone = sample.timeZoneID { metadata[HKMetadataKeyTimeZone] = zone }
        let start = Date(timeIntervalSince1970: TimeInterval(sample.start))
        let end = Date(timeIntervalSince1970: TimeInterval(sample.end))
        switch sample.kind {
        case .steps:
            guard let steps = sample.steps, sample.sleep == nil else { throw UnusableSample() }
            return HKQuantitySample(type: stepType, quantity: HKQuantity(unit: .count(), doubleValue: Double(steps)),
                                    start: start, end: end, device: device, metadata: metadata)
        case .sleep:
            guard let value = sample.sleep, sample.steps == nil else { throw UnusableSample() }
            return HKCategorySample(type: sleepType, value: Self.sleepAnalysis(value).rawValue,
                                    start: start, end: end, device: device, metadata: metadata)
        }
    }

    /// RingHealth's sleep values by name: in bed, awake, and the three stages of sleep. Never "asleep" or
    /// "asleep, unspecified".
    static func sleepAnalysis(_ value: HealthSleepValue) -> HKCategoryValueSleepAnalysis {
        switch value {
        case .inBed: return .inBed
        case .awake: return .awake
        case .core: return .asleepCore
        case .deep: return .asleepDeep
        case .rem: return .asleepREM
        }
    }
}
