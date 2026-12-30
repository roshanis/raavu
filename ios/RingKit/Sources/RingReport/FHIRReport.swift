// RingReport: the report as a FHIR R4 file (HL7 FHIR 4.0.1, JSON), for health record systems.
// Source of truth: the doctor report plan (docs/IPHONE.md, "Report for your doctor") and the FHIR R4
// specification (Bundle, Patient, Device, Observation; LOINC codes, UCUM units).
import RingTime

/// How one measure is written in FHIR: its codes, category and unit.
public struct FHIRCoding: Equatable, Sendable {
    public let system: String
    public let code: String
    public let display: String
}

public enum FHIRReport {
    public static let loinc = "http://loinc.org"
    public static let ucum = "http://unitsofmeasure.org"
    public static let categorySystem = "http://terminology.hl7.org/CodeSystem/observation-category"
    /// The code system for the measures that get no standard code (the ring's own HRV and SpO2 values).
    /// An identifier, not a link: it keeps the spelling from before the rename so a reader matching
    /// (system, code) sees the same key in reports made before and after it.
    public static let localSystem = "https://github.com/roshanis/vilya/fhir/measure"

    /// The codes of each measure. HRV has no LOINC code on purpose: the ring does not publish how it
    /// works out the value, so no standard HRV code (such as SDNN or RMSSD) can be claimed for it. SpO2
    /// has none for the same reason: the standard codes say "arterial blood" and "pulse oximetry", which a
    /// consumer ring's estimate is not (App Store 1.4.1; FDA General Wellness guidance, 6 Jan 2026).
    public static func codings(_ metric: ReportMetric) -> [FHIRCoding] {
        switch metric {
        case .sleep: return [FHIRCoding(system: loinc, code: "93832-4", display: "Sleep duration")]
        case .restingHR: return [FHIRCoding(system: loinc, code: "40443-4", display: "Heart rate --resting")]
        case .hrv:
            return [FHIRCoding(system: localSystem, code: "hrv-night",
                               display: "Night heart rate variability, the ring's own value")]
        case .spo2:
            return [FHIRCoding(system: localSystem, code: "spo2-night",
                               display: "Night SpO2, the ring's own estimate")]
        case .skinTemp: return [FHIRCoding(system: loinc, code: "39106-0", display: "Temperature of Skin")]
        case .steps:
            return [FHIRCoding(system: loinc, code: "41950-7", display: "Number of steps in 24 hour Measured")]
        }
    }

    /// The observation category: "activity" for every measure. HL7 defines it for data a person records
    /// outside a practitioner's supervision, such as steps and sleep from a wearable. "vital-signs" would
    /// file a consumer ring's estimates next to clinical measurements, so it is never used.
    public static func category(_ metric: ReportMetric) -> (code: String, display: String) {
        ("activity", "Activity")
    }

    /// The UCUM unit code, the unit as people read it, and the decimals written.
    public static func unit(_ metric: ReportMetric) -> (code: String, text: String, decimals: Int) {
        switch metric {
        case .sleep: return ("min", "min", 0)
        case .restingHR: return ("/min", "beats/minute", 0)
        case .hrv: return ("ms", "ms", 1)
        case .spo2: return ("%", "%", 1)
        case .skinTemp: return ("Cel", "\u{00B0}C", 2)
        case .steps: return ("/d", "steps/day", 0)
        }
    }

    /// The whole FHIR file for `report`. `seed` makes the resource identifiers of this report (the app
    /// passes a new random text for each report, so two reports never share identifiers; tests pass a
    /// fixed one). `offsetSeconds` gives the phone's offset from UTC at a wall time, for the times written.
    public static func json(_ report: DoctorReport, seed: String, offsetSeconds: (WallMinute) -> Int) -> String {
        bundle(report, seed: seed, offsetSeconds: offsetSeconds).text()
    }

    public static func bundle(_ report: DoctorReport, seed: String, offsetSeconds: (WallMinute) -> Int) -> JSONText {
        let patientURL = "urn:uuid:" + uuid(seed, "patient")
        let deviceURL = "urn:uuid:" + uuid(seed, "device")
        var patient: [(String, JSONText)] = [("resourceType", .string("Patient")), ("id", .string("patient"))]
        if let name = report.name {
            patient.append(("name", .array([.object([("text", .string(name))])])))
        }
        let device: [(String, JSONText)] = [
            ("resourceType", .string("Device")),
            ("id", .string("ring")),
            ("deviceName", .array([.object([("name", .string("R09 smart ring")),
                                            ("type", .string("user-friendly-name"))])])),
            ("modelNumber", .string("R09")),
            ("type", .object([("text", .string("Smart ring"))])),
            ("patient", .object([("reference", .string(patientURL))])),
            ("note", .array([.object([("text", .string(ReportWording.wellnessNote))])])),
        ]
        var entries: [JSONText] = [
            entry(patientURL, patient),
            entry(deviceURL, device),
        ]
        let issued = instant(report.made, offsetSeconds)
        for metric in ReportMetric.allCases {
            for day in report.days {
                guard let value = day.value(metric), value.isFinite,
                      let period = period(metric, day, offsetSeconds) else { continue }
                let id = metric.rawValue + "-" + day.date.iso
                entries.append(entry("urn:uuid:" + uuid(seed, id),
                                     observation(id: id, metric: metric, value: value, period: period,
                                                 issued: issued, patient: patientURL, device: deviceURL)))
            }
        }
        return .object([
            ("resourceType", .string("Bundle")),
            ("id", .string(uuid(seed, "bundle"))),
            ("type", .string("collection")),
            ("timestamp", .string(issued)),
            ("entry", .array(entries)),
        ])
    }

    static func entry(_ url: String, _ resource: [(String, JSONText)]) -> JSONText {
        .object([("fullUrl", .string(url)), ("resource", .object(resource))])
    }

    static func observation(id: String, metric: ReportMetric, value: Double, period: (String, String),
                            issued: String, patient: String, device: String) -> [(String, JSONText)] {
        let cat = category(metric)
        let u = unit(metric)
        let codes = codings(metric).map { c -> JSONText in
            .object([("system", .string(c.system)), ("code", .string(c.code)), ("display", .string(c.display))])
        }
        return [
            ("resourceType", .string("Observation")),
            ("id", .string(id)),
            ("status", .string("final")),
            ("category", .array([.object([("coding", .array([.object([
                ("system", .string(categorySystem)), ("code", .string(cat.code)), ("display", .string(cat.display)),
            ])]))])])),
            ("code", .object([("coding", .array(codes)), ("text", .string(metric.title))])),
            ("subject", .object([("reference", .string(patient))])),
            ("effectivePeriod", .object([("start", .string(period.0)), ("end", .string(period.1))])),
            ("issued", .string(issued)),
            ("valueQuantity", .object([
                ("value", .number(ReportFormat.number(value, decimals: u.decimals))),
                ("unit", .string(u.text)),
                ("system", .string(ucum)),
                ("code", .string(u.code)),
            ])),
            // The wellness note travels with every value, not only on the Device: an importing system
            // may show an observation's own notes and drop the rest of the file.
            ("note", .array([.object([("text", .string(metric.howMade))]),
                             .object([("text", .string(ReportWording.wellnessNote))])])),
            ("device", .object([("reference", .string(device))])),
        ]
    }

    /// When a day's value was measured: the night itself for the sleep record; for the night readings
    /// the night when there is one, else 00:00 to 07:00 of the day (the app's night when the ring has no
    /// sleep record, as `DayMetrics` reads it); midnight to midnight for steps.
    static func period(_ metric: ReportMetric, _ day: ReportDay,
                       _ offsetSeconds: (WallMinute) -> Int) -> (String, String)? {
        let start: WallMinute?, end: WallMinute?
        switch metric {
        case .steps:
            start = day.date.midnight
            end = day.date.adding(days: 1)?.midnight
        default:
            start = day.night?.start ?? day.date.midnight
            end = day.night?.end ?? day.date.midnight.adding(minutes: 7 * 60)
        }
        guard let start, let end else { return nil }
        return (instant(start, offsetSeconds), instant(end, offsetSeconds))
    }

    /// "2026-11-21T23:10:00-06:00": a FHIR dateTime with seconds and the offset at that wall time.
    public static func instant(_ wall: WallMinute, _ offsetSeconds: (WallMinute) -> Int) -> String {
        let offset = offsetSeconds(wall)
        let sign = offset < 0 ? "-" : "+"
        let minutes = abs(offset) / 60
        return wall.iso + ":00" + sign + ReportFormat.pad2(minutes / 60) + ":" + ReportFormat.pad2(minutes % 60)
    }

    /// A UUID-shaped identifier made from `seed` and `name` (RFC 9562 version 8: a custom, name-based
    /// layout). Two 64-bit FNV-1a hashes with different starting values; not secret and not random, only
    /// stable for the same seed and name and different for different ones.
    public static func uuid(_ seed: String, _ name: String) -> String {
        let bytes = Array((seed + "\u{1F}" + name).utf8)
        func fnv(_ basis: UInt64) -> UInt64 {
            var h = basis
            for b in bytes { h = (h ^ UInt64(b)) &* 0x100000001b3 }
            return h
        }
        var a = fnv(0xcbf29ce484222325), b = fnv(0x84222325cbf29ce4)
        a = (a & ~0xF000) | 0x8000                        // version 8 in bits 48 to 51
        b = (b & 0x3FFF_FFFF_FFFF_FFFF) | 0x8000_0000_0000_0000   // variant 10
        func hex(_ v: UInt64, _ digits: Int) -> String {
            let s = String(v, radix: 16)
            return String(repeating: "0", count: max(0, digits - s.count)) + s
        }
        let h = hex(a, 16) + hex(b, 16)
        let c = Array(h)
        return String(c[0..<8]) + "-" + String(c[8..<12]) + "-" + String(c[12..<16]) + "-"
            + String(c[16..<20]) + "-" + String(c[20..<32])
    }
}
