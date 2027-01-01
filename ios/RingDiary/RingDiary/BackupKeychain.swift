import Foundation
import RingKit
import Security

/// The keys that lock Your backups (#128): random 256-bit keys, each its own item in the keychain,
/// marked synchronizable so iCloud Keychain (end-to-end encrypted) keeps them on the owner's other
/// devices and brings them to a new iPhone on the same Apple account. With iCloud Keychain off they stay
/// on this phone. A key is never logged or sent by the app, and never overwritten or removed. It is shown only as its
/// recovery code (`BackupRecoveryCode`), after the person asked for it. A new one is made only when none is there or the
/// person makes a new code, so a key that arrives later from iCloud is kept beside it and every copy keeps the key that
/// opens it (`BackupLock.key(for:among:)`).
enum BackupKeychain {
    private static let service = "roshi-ring.backup-key"

    /// The keychain can't be read now, for example before the first unlock after a restart. That is not "no key".
    struct NotReadable: Error {}

    /// Every backup key this phone holds, newest first.
    static func read() throws -> [Data] {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrSynchronizable as String: kSecAttrSynchronizableAny,
            kSecMatchLimit as String: kSecMatchLimitAll,
            kSecReturnAttributes as String: true,
            kSecReturnData as String: true,
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return [] }
        guard status == errSecSuccess, let items = result as? [[String: Any]] else { throw NotReadable() }
        let keys = items
            .sorted { ($0[kSecAttrCreationDate as String] as? Date ?? .distantPast)
                    > ($1[kSecAttrCreationDate as String] as? Date ?? .distantPast) }
            .compactMap { $0[kSecValueData as String] as? Data }
            .filter { $0.count == 32 }
        // There are items, and none can be used: a new key must not take their place.
        if keys.isEmpty, !items.isEmpty { throw NotReadable() }
        return keys
    }

    /// The same, for opening a copy: none when the keychain can't be read.
    static func all() -> [Data] { (try? read()) ?? [] }

    enum Current: Sendable {
        /// `isNew`: it was made just now.
        case key(Data, isNew: Bool)
        /// The key of the code the person saved is gone (`BackupKeyChoice.codeKeyMissing`).
        case codeKeyMissing
        /// The keychain can't be read or written now.
        case unavailable
    }

    /// The key new copies are locked with (`BackupKeyChoice`), or a new one, made and kept now.
    static func current(codeKeyID: Data?, lastKeyID: Data?) -> Current {
        guard let held = try? read() else { return .unavailable }
        switch BackupKeyChoice.forNewCopy(held: held, codeKeyID: codeKeyID, lastKeyID: lastKeyID) {
        case .use(let key): return .key(key, isNew: false)
        case .codeKeyMissing: return .codeKeyMissing
        case .makeNew:
            let key = BackupRecoveryCode.new().key
            return keep(key) ? .key(key, isNew: true) : .unavailable
        }
    }

    /// Adds `key` beside the others. True when it is there afterwards, also when it was before.
    static func keep(_ key: Data) -> Bool {
        let add: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: BackupLock.keyID(key).hexText,
            kSecAttrSynchronizable as String: true,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock,
            kSecAttrLabel as String: "Raavu backup key",
            kSecValueData as String: key,
        ]
        let status = SecItemAdd(add as CFDictionary, nil)
        return status == errSecSuccess || status == errSecDuplicateItem
    }
}

extension Data {
    var hexText: String { map { String(format: "%02x", $0) }.joined() }

    /// Nil unless `hexText` is what the line above gives.
    init?(hexText: String) {
        let digits = hexText.compactMap(\.hexDigitValue)
        guard digits.count == hexText.count, digits.count % 2 == 0 else { return nil }
        self.init(stride(from: 0, to: digits.count, by: 2).map { UInt8(digits[$0] * 16 + digits[$0 + 1]) })
    }
}
