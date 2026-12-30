// RingStore: a locked (encrypted) phone backup (#128, #99). The copy of the database is sealed on the
// phone with AES-256-GCM before it is written anywhere, so a folder in iCloud Drive (or any other place)
// only ever holds a file that cannot be read without the owner's key.
//
// The file: a 34-byte header, then the sealed copy.
//   0  "RRBK"            magic
//   4  1                 version
//   5  key kind          1 = a random key kept by the app (`BackupKeyKind.appKey`), 2 = a password
//   6  key id (8)        the first 8 bytes of SHA-256("roshi-ring backup key v1" + key): which key opens it,
//                        so a wrong key is told apart from a damaged file; it says nothing about the key
//   14 salt (16)         for a password; zeros for an app key
//   30 rounds (4, BE)    the password's key-stretching rounds; 0 for an app key
//   34 nonce (12) + ciphertext + tag (16)    AES-GCM, with the whole header as additional data
// RingKit is Foundation-only and builds on Linux, where CryptoKit does not exist: the sealing itself is
// behind `BackupSealer`. `AESGCMBackupSealer` (CryptoKit) exists on Apple platforms only; the header,
// key ids and errors are tested everywhere with a test sealer, and the real one on the Mac.
import Foundation
#if canImport(CryptoKit)
import CryptoKit
#endif

public enum BackupKeyKind: UInt8, Sendable {
    case appKey = 1
    case password = 2
}

public enum BackupLockError: Error, Equatable, Sendable {
    /// The file is not a locked backup (no "RRBK" header): for example a plain copy from before.
    case notLocked
    /// A locked backup of a newer version than this app reads.
    case newerVersion
    /// The key given is not the one that locked it.
    case wrongKey
    /// The key is right but the file does not open: it was cut off or changed.
    case damaged
    /// A key that is not 32 bytes.
    case badKey
}

/// Seals and opens bytes with a 32-byte key. `aad` is authenticated but not encrypted.
public protocol BackupSealer {
    func seal(_ plain: Data, key: Data, aad: Data) throws -> Data
    /// Throws when the tag does not match (wrong key, or the bytes were changed).
    func open(_ sealed: Data, key: Data, aad: Data) throws -> Data
}

public struct BackupLockHeader: Equatable, Sendable {
    public static let magic = Data("RRBK".utf8)
    public static let version: UInt8 = 1
    public static let size = 34

    public var kind: BackupKeyKind
    public var keyID: Data
    public var salt: Data
    public var rounds: UInt32

    public init(kind: BackupKeyKind, keyID: Data, salt: Data = Data(count: 16), rounds: UInt32 = 0) {
        self.kind = kind
        self.keyID = keyID
        self.salt = salt
        self.rounds = rounds
    }

    public var bytes: Data {
        var d = Self.magic
        d.append(Self.version)
        d.append(kind.rawValue)
        d.append(keyID.prefix(8))
        d.append(salt.prefix(16))
        d.append(contentsOf: [UInt8(rounds >> 24 & 0xFF), UInt8(rounds >> 16 & 0xFF),
                              UInt8(rounds >> 8 & 0xFF), UInt8(rounds & 0xFF)])
        return d
    }

    /// The header at the start of `file`.
    public static func read(_ file: Data) throws -> BackupLockHeader {
        let b = [UInt8](file.prefix(size))
        guard b.count == size, Data(b[0..<4]) == magic else { throw BackupLockError.notLocked }
        guard b[4] == version else { throw BackupLockError.newerVersion }
        guard let kind = BackupKeyKind(rawValue: b[5]) else { throw BackupLockError.newerVersion }
        let rounds = UInt32(b[30]) << 24 | UInt32(b[31]) << 16 | UInt32(b[32]) << 8 | UInt32(b[33])
        return BackupLockHeader(kind: kind, keyID: Data(b[6..<14]), salt: Data(b[14..<30]), rounds: rounds)
    }
}

public enum BackupLock {
    /// Which key opens a file: 8 bytes of a SHA-256 of the key with a fixed label.
    public static func keyID(_ key: Data) -> Data {
        var sha = RingSHA256()
        sha.update(Array("roshi-ring backup key v1".utf8))
        sha.update(Array(key))
        return Data(sha.finalize().prefix(8))
    }

    /// Whether `file` starts like a locked backup (it may still be damaged).
    public static func isLocked(_ file: Data) -> Bool {
        file.prefix(4) == BackupLockHeader.magic
    }

    /// `plain` (a checked copy of the database) sealed with `key`.
    public static func lock(_ plain: Data, key: Data, kind: BackupKeyKind = .appKey, salt: Data = Data(count: 16),
                            rounds: UInt32 = 0, sealer: BackupSealer) throws -> Data {
        guard key.count == 32 else { throw BackupLockError.badKey }
        let header = BackupLockHeader(kind: kind, keyID: keyID(key), salt: salt, rounds: rounds).bytes
        return header + (try sealer.seal(plain, key: key, aad: header))
    }

    /// The copy inside `file`, opened with `key`.
    public static func unlock(_ file: Data, key: Data, sealer: BackupSealer) throws -> Data {
        guard key.count == 32 else { throw BackupLockError.badKey }
        let header = try BackupLockHeader.read(file)
        guard header.keyID == keyID(key) else { throw BackupLockError.wrongKey }
        do {
            return try sealer.open(Data(file.dropFirst(BackupLockHeader.size)), key: key,
                                   aad: Data(file.prefix(BackupLockHeader.size)))
        } catch {
            throw BackupLockError.damaged
        }
    }
}

#if canImport(CryptoKit)
/// AES-256-GCM through CryptoKit, with a fresh random 12-byte nonce for every seal.
public struct AESGCMBackupSealer: BackupSealer {
    public init() {}

    public func seal(_ plain: Data, key: Data, aad: Data) throws -> Data {
        guard let box = try AES.GCM.seal(plain, using: SymmetricKey(data: key), authenticating: aad).combined else {
            throw BackupLockError.damaged
        }
        return box
    }

    public func open(_ sealed: Data, key: Data, aad: Data) throws -> Data {
        try AES.GCM.open(AES.GCM.SealedBox(combined: sealed), using: SymmetricKey(data: key), authenticating: aad)
    }

    /// A new random 32-byte key.
    public static func newKey() -> Data {
        SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
    }
}
#endif

extension BackupLock {
    /// The checked copy `copy` locked with `key`, written as the new file `copy.path + ".locked"` beside
    /// it (the same temporary folder, which the app removes afterwards). The plain copy is left where it
    /// is for the caller to remove; only the locked one is ever put into the backups folder.
    public static func lockCopy(_ copy: PhoneBackupCopy, key: Data, sealer: BackupSealer) throws -> PhoneBackupCopy {
        let plain = try Data(contentsOf: URL(fileURLWithPath: copy.path))
        guard Int64(plain.count) == copy.bytes, RingSHA256.hex(plain) == copy.sha256 else {
            throw BackupLockError.damaged
        }
        let locked = try lock(plain, key: key, sealer: sealer)
        let path = copy.path + ".locked"
        guard FileManager.default.createFile(atPath: path, contents: locked) else { throw BackupLockError.damaged }
        // contentSHA256 stays the database snapshot's, so an unchanged database is still seen as unchanged
        // (PhoneBackupSave) although every locked file differs (a new random nonce each time).
        return PhoneBackupCopy(path: path, bytes: Int64(locked.count), sha256: RingSHA256.hex(locked),
                               contentSHA256: copy.contentSHA256, hasReadings: copy.hasReadings)
    }

    /// The key among `keys` that opens `file` (the one whose key id is in its header), or nil.
    public static func key(for file: Data, among keys: [Data]) -> Data? {
        guard let header = try? BackupLockHeader.read(file) else { return nil }
        return keys.first { $0.count == 32 && keyID($0) == header.keyID }
    }
}
