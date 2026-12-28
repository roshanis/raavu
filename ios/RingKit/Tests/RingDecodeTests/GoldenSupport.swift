// RingDecodeTests: loading the golden files and turning decoder output into the same JSON form.
// The golden files are written by tools/make_decode_golden.py from parsers.py (synthetic inputs only).
// They are read through #filePath, so the package needs no resources declaration.
import Foundation
import RingDecode
import RingTime
import XCTest

/// A JSON value, compared exactly (numbers as Double, which holds every value the decoders produce).
indirect enum JSONValue: Decodable, Equatable, CustomStringConvertible {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Double.self) {
            self = .number(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([JSONValue].self) {
            self = .array(value)
        } else {
            self = .object(try container.decode([String: JSONValue].self))
        }
    }

    var description: String {
        switch self {
        case .null: return "null"
        case .bool(let b): return b ? "true" : "false"
        case .number(let n): return String(describing: n)
        case .string(let s): return "\"\(s)\""
        case .array(let a): return "[" + a.map(\.description).joined(separator: ", ") + "]"
        case .object(let o):
            return "{" + o.keys.sorted().map { "\"\($0)\": \(o[$0]!.description)" }.joined(separator: ", ") + "}"
        }
    }

    subscript(key: String) -> JSONValue? {
        if case .object(let o) = self { return o[key] }
        return nil
    }

    var string: String? {
        if case .string(let s) = self { return s }
        return nil
    }

    var array: [JSONValue]? {
        if case .array(let a) = self { return a }
        return nil
    }
}

struct GoldenCase: Decodable {
    let name: String
    let func_: String
    let args: [String: JSONValue]
    let expect: [String: JSONValue]

    enum CodingKeys: String, CodingKey {
        case name, func_ = "func", args, expect
    }
}

enum Golden {
    static var directory: URL {
        let primary = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Golden")
        if FileManager.default.fileExists(atPath: primary.path) { return primary }
        if let root = ProcessInfo.processInfo.environment["RAAVU_TEST_ROOT"], !root.isEmpty {
            return URL(fileURLWithPath: root).appendingPathComponent("ios/RingKit/Tests/RingDecodeTests/Golden")
        }
        return primary
    }

    static func load(_ file: String) throws -> [GoldenCase] {
        let data = try Data(contentsOf: directory.appendingPathComponent(file))
        return try JSONDecoder().decode([GoldenCase].self, from: data)
    }

    // MARK: Arguments

    /// {"hex": "aa bb"} -> bytes. Nil for anything else.
    static func bytes(_ value: JSONValue?) -> Data? {
        guard let text = value?["hex"]?.string else { return nil }
        var out = [UInt8]()
        for part in text.split(separator: " ") {
            guard part.count == 2, let byte = UInt8(part, radix: 16) else { return nil }
            out.append(byte)
        }
        return Data(out)
    }

    static func packets(_ value: JSONValue?) -> [Data]? {
        guard let items = value?.array else { return nil }
        let decoded = items.compactMap { bytes($0) }
        return decoded.count == items.count ? decoded : nil
    }

    /// {"dt": "YYYY-MM-DDTHH:MM"} -> its day (the decoders use only the date).
    static func day(_ value: JSONValue?) -> RingDay? {
        guard let text = value?["dt"]?.string else { return nil }
        return WallMinute(iso: text)?.ringDay
    }

    // MARK: Output in the golden JSON form

    static func dt(_ time: WallMinute) -> JSONValue { .object(["dt": .string(time.iso)]) }
    static func int(_ value: Int) -> JSONValue { .number(Double(value)) }

    static func hex(_ data: Data) -> JSONValue {
        let digits = Array("0123456789abcdef")
        let text = data.map { String(digits[Int($0 >> 4)]) + String(digits[Int($0 & 0x0F)]) }.joined(separator: " ")
        return .object(["hex": .string(text)])
    }

    static func json(_ rows: [TimedValue]) -> JSONValue { .array(rows.map { .array([dt($0.time), int($0.value)]) }) }

    static func json(_ rows: [StepsSlot]) -> JSONValue {
        .array(rows.map { .array([dt($0.start), int($0.steps), $0.calories.map(int) ?? .null, int($0.distanceMeters)]) })
    }

    static func json(_ rows: [TemperatureReading]) -> JSONValue {
        .array(rows.map { .array([dt($0.time), .number($0.celsius)]) })
    }

    static func json(_ sessions: [SleepSession]) -> JSONValue {
        .array(sessions.map { session in
            .object([
                "start": dt(session.start),
                "end": dt(session.end),
                "stages": .array(session.stages.map { .array([dt($0.start), .string($0.stage), int($0.minutes)]) }),
            ])
        })
    }

    static func json(_ pref: PrefReading) -> JSONValue {
        var object: [String: JSONValue] = ["kind": .string(pref.kind.rawValue), "enabled": .bool(pref.enabled)]
        if let interval = pref.intervalMinutes { object["interval_min"] = int(interval) }
        return .object(object)
    }

    /// Runs the Swift decoder for one golden case: {"result": ...} or {"raises": "ValueError"}.
    /// Nil when the case's arguments cannot be read (a broken golden file).
    static func run(_ c: GoldenCase) -> [String: JSONValue]? {
        let a = c.args
        func result(_ value: JSONValue) -> [String: JSONValue] { ["result": value] }
        switch c.func_ {
        case "parse_steps":
            guard let p = packets(a["packets"]) else { return nil }
            return result(json(RingDecoder.steps(p)))
        case "parse_hr_log":
            guard let p = packets(a["packets"]), let d = day(a["day"]) else { return nil }
            return result(json(RingDecoder.hrLog(p, day: d)))
        case "parse_stress":
            guard let p = packets(a["packets"]), let d = day(a["day"]) else { return nil }
            return result(json(RingDecoder.stress(p, day: d)))
        case "parse_hrv":
            guard let p = packets(a["packets"]), let d = day(a["day"]) else { return nil }
            return result(json(RingDecoder.hrv(p, day: d)))
        case "reassemble_bigdata":
            guard let p = packets(a["packets"]) else { return nil }
            return result(.array(RingDecoder.reassembleBigData(p).map(hex)))
        case "parse_spo2":
            guard let f = bytes(a["frame"]), let d = day(a["now"]) else { return nil }
            return result(json(RingDecoder.spo2(f, now: d)))
        case "parse_temperature":
            guard let f = bytes(a["frame"]), let d = day(a["now"]) else { return nil }
            return result(json(RingDecoder.temperature(f, now: d)))
        case "parse_sleep":
            guard let f = bytes(a["frame"]), let d = day(a["now"]) else { return nil }
            return result(json(RingDecoder.sleep(f, now: d)))
        case "parse_pref":
            guard let p = bytes(a["packet"]) else { return nil }
            do {
                return result(json(try RingDecoder.pref(p)))
            } catch {
                return ["raises": .string("ValueError")]
            }
        default:
            return nil
        }
    }
}
