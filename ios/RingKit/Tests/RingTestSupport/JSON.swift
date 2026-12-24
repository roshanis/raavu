// Loads the synthetic golden files in ios/RingKit/Tests/Golden (written by tools/make_*_golden.py).
// Paths are relative to this source file, so no resources declaration is needed.
import Foundation
import RingStore

/// A JSON value. Numbers are kept as Double: the goldens hold only small integers and short decimals.
enum JSON: Decodable, Equatable, CustomStringConvertible {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSON])
    case object([String: JSON])

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let b = try? c.decode(Bool.self) { self = .bool(b) }
        else if let n = try? c.decode(Double.self) { self = .number(n) }
        else if let s = try? c.decode(String.self) { self = .string(s) }
        else if let a = try? c.decode([JSON].self) { self = .array(a) }
        else { self = .object(try c.decode([String: JSON].self)) }
    }

    subscript(key: String) -> JSON {
        if case .object(let o) = self, let v = o[key] { return v }
        return .null
    }

    subscript(index: Int) -> JSON {
        if case .array(let a) = self, index >= 0, index < a.count { return a[index] }
        return .null
    }

    var array: [JSON] { if case .array(let a) = self { return a }; return [] }
    var object: [String: JSON] { if case .object(let o) = self { return o }; return [:] }
    var string: String? { if case .string(let s) = self { return s }; return nil }
    var double: Double? { if case .number(let n) = self { return n }; return nil }
    var int: Int? { double.flatMap { Int(exactly: $0) } }
    var bool: Bool? { if case .bool(let b) = self { return b }; return nil }
    var isNull: Bool { self == .null }

    var description: String {
        switch self {
        case .null: return "null"
        case .bool(let b): return String(b)
        case .number(let n): return String(n)
        case .string(let s): return "\"\(s)\""
        case .array(let a): return "[" + a.map(\.description).joined(separator: ", ") + "]"
        case .object(let o): return "{" + o.keys.sorted().map { "\($0): \(o[$0]!)" }.joined(separator: ", ") + "}"
        }
    }

    /// A stored SQLite value as JSON, the way Python's json module writes it.
    init(_ value: SQLValue) {
        switch value {
        case .null: self = .null
        case .integer(let v): self = .number(Double(v))
        case .real(let v): self = .number(v)
        case .text(let v): self = .string(v)
        case .blob(let v): self = .string(PacketHex.encode(v))
        }
    }
}

enum Golden {
    static func load(_ name: String) throws -> JSON {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()          // RingTestSupport
            .deletingLastPathComponent()          // Tests
            .appendingPathComponent("Golden")
            .appendingPathComponent(name)
        let data = try Data(contentsOf: url)
        return try JSONDecoder().decode(JSON.self, from: data)
    }

    /// Rows of a query as JSON arrays.
    static func rows(_ rows: [[SQLValue]]) -> JSON {
        .array(rows.map { .array($0.map(JSON.init)) })
    }
}
