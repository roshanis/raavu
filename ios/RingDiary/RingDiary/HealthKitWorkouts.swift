import Foundation
import HealthKit
import RingDiaryCore

/// Reads a day's workouts from Health, for the Activity card, which shows those recorded on an Apple Watch (issue 222).
/// It reads workouts and their heart rate and nothing else, writes nothing, keeps nothing and gets nothing in the
/// background. Health doesn't tell an app that reading was refused: there are then just no workouts.
final class HealthKitWorkouts: @unchecked Sendable {
    static let shared = HealthKitWorkouts()

    private let store = HKHealthStore()
    private let heartRate = HKQuantityType(.heartRate)

    /// Apple's sheet: may Raavu read workouts and heart rate? Returns at once, with no sheet, once the person has answered.
    func requestPermission() async throws {
        try await store.requestAuthorization(toShare: [], read: [HKObjectType.workoutType(), heartRate])
    }

    /// The day's workouts for the card; nil when they can't be read now (Health is locked with the phone, for example).
    static func load(day: String) async -> [WatchWorkout]? {
        guard let interval = WatchWorkout.interval(of: day) else { return nil }
#if DEBUG && targetEnvironment(simulator)
        // Sample mode shows two made-up ones. An app with pretend rings never reads Health.
        guard RingSyncModel.demoFile != nil else { return nil }
        return [
            WatchWorkout(id: "sample-1", kind: .walk, start: interval.start + 7 * 3600 + 300, end: interval.start + 7 * 3600 + 2100,
                         seconds: 1800, averageHR: 104, highestHR: 122),
            WatchWorkout(id: "sample-2", kind: .strength, start: interval.start + 18 * 3600, end: interval.start + 18 * 3600 + 3000,
                         seconds: 2640, averageHR: 118, highestHR: 151),
        ]
#else
        guard HealthKitWriter.isAvailable else { return nil }
        return try? await shared.read(interval)
#endif
    }

    private func read(_ day: DateInterval) async throws -> [WatchWorkout] {
        let started = HKQuery.predicateForSamples(withStart: day.start, end: day.end, options: .strictStartDate)
        let query = HKSampleQueryDescriptor(predicates: [.workout(started)], sortDescriptors: [SortDescriptor(\.startDate)])
        // Health can't be asked for one kind of device only: a query has no filter on the product type, and the device a
        // workout can name is optional. So the day's other workouts are read too, and left out here.
        let found = try await query.result(for: store)
        return WatchWorkout.shown(on: day, of: found.map { ($0.sourceRevision.productType, workout($0)) })
    }

    private func workout(_ w: HKWorkout) -> WatchWorkout {
        let beats = w.statistics(for: heartRate), perMinute = HKUnit.count().unitDivided(by: .minute())
        return WatchWorkout(id: w.uuid.uuidString, kind: Self.kind(w.workoutActivityType), start: w.startDate, end: w.endDate,
                            seconds: w.duration, averageHR: beats?.averageQuantity()?.doubleValue(for: perMinute),
                            highestHR: beats?.maximumQuantity()?.doubleValue(for: perMinute))
    }

    private static func kind(_ type: HKWorkoutActivityType) -> WatchWorkout.Kind {
        switch type {
        case .walking: return .walk
        case .running: return .run
        case .cycling, .handCycling: return .cycling
        case .swimming: return .swim
        case .hiking: return .hike
        case .traditionalStrengthTraining, .functionalStrengthTraining: return .strength
        case .coreTraining: return .core
        case .highIntensityIntervalTraining: return .intervals
        case .yoga: return .yoga
        case .pilates: return .pilates
        case .cardioDance, .socialDance: return .dance
        case .rowing: return .rowing
        case .elliptical: return .elliptical
        case .stairClimbing, .stairs: return .stairs
        case .climbing: return .climbing
        case .soccer: return .soccer
        case .tennis: return .tennis
        case .badminton: return .badminton
        case .basketball: return .basketball
        case .golf: return .golf
        case .boxing: return .boxing
        case .kickboxing, .martialArts: return .martialArts
        case .downhillSkiing, .crossCountrySkiing, .snowboarding, .snowSports: return .winterSports
        // Also kinds whose nearest name would be wrong: a step bench is no stairs, and skating can be on wheels.
        default: return .other
        }
    }
}
