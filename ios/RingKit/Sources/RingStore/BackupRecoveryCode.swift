// RingStore: the recovery code of Your backups (issue 298). The key that locks the copies lives in the keychain, and
// iCloud Keychain brings it to a new iPhone. Where that doesn't happen (iCloud Keychain off, another Apple account), the
// copies would stay shut for good. The code is the way in that needs only the person: 28 signs to keep somewhere safe.
//
// The code and the key are one thing in two forms:
//   code = 16 random bytes and a 12-bit check, as 28 signs of Crockford's base 32 (no I, L, O or U), in 7 groups of 4
//   key  = those 16 bytes, then the first 16 bytes of SHA-256(label + those 16 bytes)
// So one keychain item is enough: the code can be worked out from such a key at any time, and a key made from a code is an
// ordinary 32-byte app key to `BackupLock`, also in versions from before the code. Whoever doesn't know the 16 bytes has
// 2^128 to try. A key from before the code is 32 random bytes and has no code: `init(key:)` is nil.
import Foundation

public struct BackupRecoveryCode: Hashable, Sendable {
    /// Why what was typed is no recovery code. What was typed itself is never part of it.
    public enum TypingProblem: Error, Hashable, Sendable {
        /// Not 28 letters and digits: how many there are.
        case length(Int)
        /// Something in it is never part of a code.
        case unknownSign(Character)
        /// 28 letters and digits, but at least one is wrong.
        case mistyped
    }

    public static let groupCount = 7
    public static let groupLength = 4
    public static let length = groupCount * groupLength

    private static let signs = Array("0123456789ABCDEFGHJKMNPQRSTVWXYZ")
    private static let secretBytes = 16
    private static let checkBits = 12

    private let secret: Data

    private init(secret: Data) { self.secret = secret }

    /// A new code, from the system's cryptographic random numbers.
    public static func new() -> BackupRecoveryCode {
        var random = SystemRandomNumberGenerator()
        return BackupRecoveryCode(secret: Data((0..<secretBytes).map { _ in UInt8.random(in: .min ... .max, using: &random) }))
    }

    /// The code of a backup key; nil for a key that wasn't made from one.
    public init?(key: Data) {
        guard key.count == 32 else { return nil }
        self.init(secret: Data(key.prefix(Self.secretBytes)))
        guard self.key == key else { return nil }
    }

    /// The key it stands for (`BackupKeyKind.appKey`).
    public var key: Data { secret + Self.hash("raavu backup key from its recovery code v1", secret).prefix(Self.secretBytes) }

    /// The 7 groups of 4 signs.
    public var groups: [String] {
        var bits = secret.flatMap { byte in (0..<8).reversed().map { byte >> $0 & 1 } }
        let check = Self.check(secret)
        bits += (0..<Self.checkBits).reversed().map { UInt8(check >> $0 & 1) }
        let all = stride(from: 0, to: bits.count, by: 5).map { at in
            Self.signs[bits[at..<at + 5].reduce(0) { $0 << 1 | Int($1) }]
        }
        return stride(from: 0, to: all.count, by: Self.groupLength).map { String(all[$0..<$0 + Self.groupLength]) }
    }

    /// "7K2M-…", as it is shown and copied.
    public var text: String { groups.joined(separator: "-") }

    /// The code as a person typed or pasted it: small letters, spaces and dashes don't matter, and O, I and L are read as the
    /// digits they look like. `copies` are the ids of the keys that lock the copies it is typed for: with them one wrong
    /// sign, as from a note that is hard to read, is found and put right.
    public init(typed: String, for copies: Set<Data> = []) throws {
        let values = try Self.values(typed)
        guard values.count == Self.length else { throw TypingProblem.length(values.count) }
        if let code = Self(values: values) {
            self = code
            return
        }
        for at in values.indices {
            for other in Self.signs.indices where other != values[at] {
                var tried = values
                tried[at] = other
                if let code = Self(values: tried), copies.contains(BackupLock.keyID(code.key)) {
                    self = code
                    return
                }
            }
        }
        throw TypingProblem.mistyped
    }

    /// Whether `typed` is group `number` (0 to 6), or the whole code.
    public func matches(_ typed: String, group number: Int) -> Bool {
        guard let values = try? Self.values(typed) else { return false }
        let read = String(values.map { Self.signs[$0] })
        return read == groups[number] || read == groups.joined()
    }

    /// Nil when the check doesn't fit.
    private init?(values: [Int]) {
        let bits = values.flatMap { value in (0..<5).reversed().map { value >> $0 & 1 } }
        let bytes = stride(from: 0, to: Self.secretBytes * 8, by: 8).map { at in
            UInt8(bits[at..<at + 8].reduce(0) { $0 << 1 | $1 })
        }
        secret = Data(bytes)
        guard bits.dropFirst(Self.secretBytes * 8).reduce(0, { $0 << 1 | $1 }) == Self.check(secret) else { return nil }
    }

    private static func values(_ typed: String) throws -> [Int] {
        try typed.uppercased().filter { !$0.isWhitespace && !isDash($0) }.map { sign in
            switch sign {
            case "O": return 0
            case "I", "L": return 1
            default:
                guard let value = signs.firstIndex(of: sign) else { throw TypingProblem.unknownSign(sign) }
                return value
            }
        }
    }

    /// Also the longer dashes that iOS makes of two short ones.
    private static func isDash(_ sign: Character) -> Bool {
        sign.unicodeScalars.allSatisfy { $0.properties.generalCategory == .dashPunctuation } || sign == "\u{2212}"
    }

    private static func check(_ secret: Data) -> Int {
        let start = [UInt8](hash("raavu recovery code check v1", secret).prefix(2))
        return (Int(start[0]) << 8 | Int(start[1])) >> (16 - checkBits)
    }

    private static func hash(_ label: String, _ secret: Data) -> Data {
        var sha = RingSHA256()
        sha.update(Array(label.utf8))
        sha.update(Array(secret))
        return Data(sha.finalize())
    }
}

/// Which key locks a new copy. Once the person has saved a recovery code, every copy is locked with its key. Before that it is
/// the key of the first copy, or of the one that the person brought back: its code may be written down somewhere. Never just
/// the newest: another phone on the same Apple account can add a newer one, and the code wouldn't open those copies.
public enum BackupKeyChoice: Equatable, Sendable {
    case use(Data)
    /// This phone holds no key yet.
    case makeNew
    /// The key of the saved code is no longer on this phone. Nothing is saved: the person would believe that their code
    /// opens the copy.
    case codeKeyMissing

    /// `held`: every key this phone holds, newest first. `codeKeyID`: the id of the key whose code the person saved.
    /// `inUse`: of the keys in use without one, the first that is here counts. With none of them here it is the newest.
    public static func forNewCopy(held: [Data], codeKeyID: Data?, inUse: [Data]) -> BackupKeyChoice {
        func key(_ id: Data) -> Data? { held.first { BackupLock.keyID($0) == id } }
        if let codeKeyID { return key(codeKeyID).map(BackupKeyChoice.use) ?? .codeKeyMissing }
        return (inUse.lazy.compactMap(key).first ?? held.first).map(BackupKeyChoice.use) ?? .makeNew
    }
}
