import Foundation

// DailyTimeline: builds one chronological daily timeline from measurements Raavu already records
// (wake time and sleep length, hourly steps, daytime heart rate, daytime stress, and daily tags),
// with minute-level scrubbing across 00:00 to 24:00.
// Pure local wellness logic; no network, no Bluetooth, no score changes, no medical claims.

public enum TimelineEventKind: String, Equatable, Sendable {
    case wake
    case firstMovement
    case peakActivity
    case elevatedHR
    case higherStress

    public var symbol: String {
        switch self {
        case .wake: return "sunrise"
        case .firstMovement: return "figure.walk"
        case .peakActivity: return "flame"
        case .elevatedHR: return "heart"
        case .higherStress: return "waveform.path.ecg"
        }
    }
}

public struct TimelineEvent: Equatable, Identifiable, Sendable {
    public var id: String { "\(kind.rawValue)-\(minuteOfDay)" }
    public let minuteOfDay: Int
    /// The time as shown ("06:42").
    public let timeLabel: String
    public let kind: TimelineEventKind
    public let title: String
    public let detail: String?

    public init(minuteOfDay: Int, kind: TimelineEventKind, title: String, detail: String? = nil) {
        let clamped = max(0, min(1439, minuteOfDay))
        self.minuteOfDay = clamped
        self.timeLabel = ClockText.minute(clamped)
        self.kind = kind
        self.title = title
        self.detail = detail
    }
}

public struct TimelinePoint: Equatable, Sendable {
    public let minuteOfDay: Int
    public let value: Double

    public init(minuteOfDay: Int, value: Double) {
        self.minuteOfDay = max(0, min(1439, minuteOfDay))
        self.value = value
    }
}

/// Interpolated/nearest sensor snapshot for a scrubbed minute of the day.
public struct TimelineReading: Equatable, Sendable {
    public let minuteOfDay: Int
    public let timeLabel: String
    public let hrBPM: Int?
    public let stress: Int?
    public let hourSteps: Int?
    public let summaryLine: String
}

public struct DailyTimeline: Equatable, Sendable {
    public let events: [TimelineEvent]
    public let hrPoints: [TimelinePoint]
    public let stressPoints: [TimelinePoint]
    public let hourlySteps: [Int]
    public let loggedTags: [TagKind]

    public var hasContent: Bool {
        !events.isEmpty || !hrPoints.isEmpty || !stressPoints.isEmpty || hourlySteps.contains(where: { $0 > 0 })
    }

    /// Returns the nearest readings around `minuteOfDay` (within 35 minutes for HR/stress, plus the clock hour's steps).
    public func reading(at minuteOfDay: Int) -> TimelineReading {
        let m = max(0, min(1439, minuteOfDay))
        let timeLabel = ClockText.minute(m)
        let hr = nearest(in: hrPoints, to: m, maxDistance: 35).map { Int($0.value.rounded()) }
        let stressVal = nearest(in: stressPoints, to: m, maxDistance: 35).map { Int($0.value.rounded()) }
        let hour = m / 60
        let hourSteps = (hourlySteps.count == 24 && hourlySteps[hour] > 0) ? hourlySteps[hour] : nil

        var parts: [String] = [timeLabel]
        if let hr { parts.append("\(hr) bpm") }
        if let stressVal { parts.append("Stress \(stressVal)") }
        if let hourSteps {
            let s = Wording.steps(hourSteps) ?? "\(hourSteps)"
            parts.append("\(s) steps in \(ClockText.hour(hour)) hour")
        }
        if parts.count == 1 {
            parts.append("No readings around this time")
        }

        return TimelineReading(
            minuteOfDay: m,
            timeLabel: timeLabel,
            hrBPM: hr,
            stress: stressVal,
            hourSteps: hourSteps,
            summaryLine: parts.joined(separator: " · ")
        )
    }

    private func nearest(in points: [TimelinePoint], to minute: Int, maxDistance: Int) -> TimelinePoint? {
        var best: TimelinePoint? = nil
        var bestDist = maxDistance + 1
        for p in points {
            let d = abs(p.minuteOfDay - minute)
            if d < bestDist {
                bestDist = d
                best = p
            }
        }
        return best
    }
}

public enum DailyTimelineBuilder {
    /// Minimum hourly steps to count as the first sustained movement hour.
    public static let firstMovementMinSteps = 250
    /// Minimum hourly steps to highlight a peak activity hour.
    public static let peakActivityMinSteps = 500
    /// Daytime stress threshold (0..100) highlighted on the timeline.
    public static let higherStressThreshold = 65.0
    /// Daytime heart rate threshold (bpm) highlighted as a peak effort moment.
    public static let elevatedHRThreshold = 110.0

    public static func build(
        wakeMinute: Int?,
        asleepMinutes: Int?,
        hourlySteps: [Int]?,
        dayHR: [TimelinePoint],
        dayStress: [TimelinePoint],
        tags: [TagKind] = []
    ) -> DailyTimeline {
        var events: [TimelineEvent] = []
        let steps = (hourlySteps?.count == 24) ? hourlySteps! : [Int](repeating: 0, count: 24)

        // 1. Wake up
        if let wake = wakeMinute {
            let title: String
            if let asleep = asleepMinutes, asleep > 0 {
                let dur = Wording.duration(minutes: asleep) ?? "\(asleep)\(Wording.unitGap)m"
                title = "Woke up after \(dur) asleep"
            } else {
                title = "Woke up"
            }
            events.append(TimelineEvent(minuteOfDay: wake, kind: .wake, title: title))
        }

        // 2. First sustained movement hour after wake (or after 05:00 if no sleep record)
        let wakeHour = wakeMinute.map { $0 / 60 } ?? 5
        var firstMoveHour: Int? = nil
        for h in max(0, wakeHour)..<24 where steps[h] >= firstMovementMinSteps {
            firstMoveHour = h
            let s = Wording.steps(steps[h]) ?? "\(steps[h])"
            events.append(TimelineEvent(
                minuteOfDay: h * 60,
                kind: .firstMovement,
                title: "First active hour",
                detail: "\(s) steps"
            ))
            break
        }

        // 3. Peak activity hour (if distinct from first active hour, or notably larger >= 1,000 steps)
        var peakHour: Int? = nil
        var peakSteps = peakActivityMinSteps - 1
        for h in 0..<24 where steps[h] > peakSteps {
            peakSteps = steps[h]
            peakHour = h
        }
        if let ph = peakHour, ph != firstMoveHour || peakSteps >= 1000 {
            let s = Wording.steps(peakSteps) ?? "\(peakSteps)"
            events.append(TimelineEvent(
                minuteOfDay: ph * 60,
                kind: .peakActivity,
                title: "Most active hour",
                detail: "\(s) steps"
            ))
        }

        // 4. Highest elevated daytime HR peak (>= 110 bpm, finite, sensible range)
        let validHR = dayHR.filter { $0.value.isFinite && $0.value >= 35 && $0.value <= 220 }
            .sorted { $0.minuteOfDay < $1.minuteOfDay }
        if let maxHR = validHR.max(by: { $0.value < $1.value }), maxHR.value >= elevatedHRThreshold {
            events.append(TimelineEvent(
                minuteOfDay: maxHR.minuteOfDay,
                kind: .elevatedHR,
                title: "Peak daytime heart rate",
                detail: "\(Int(maxHR.value.rounded())) bpm"
            ))
        }

        // 5. Peak higher-stress reading (>= 65)
        let validStress = dayStress.filter { $0.value.isFinite && $0.value > 0 && $0.value <= 100 }
            .sorted { $0.minuteOfDay < $1.minuteOfDay }
        if let maxStress = validStress.max(by: { $0.value < $1.value }), maxStress.value >= higherStressThreshold {
            events.append(TimelineEvent(
                minuteOfDay: maxStress.minuteOfDay,
                kind: .higherStress,
                title: "Higher stress reading",
                detail: "Stress \(Int(maxStress.value.rounded()))"
            ))
        }

        events.sort { a, b in
            if a.minuteOfDay != b.minuteOfDay { return a.minuteOfDay < b.minuteOfDay }
            return a.kind.rawValue < b.kind.rawValue
        }

        return DailyTimeline(
            events: events,
            hrPoints: validHR,
            stressPoints: validStress,
            hourlySteps: steps,
            loggedTags: tags
        )
    }
}
