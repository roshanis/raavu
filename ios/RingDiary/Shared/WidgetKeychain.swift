import Foundation
import RingDiaryCore
import Security

/// The keychain entry the app writes and the widget reads: `widget.json`'s bytes, one generic password on this
/// iPhone. It names no keychain group: the app's add puts it in the app's own default group (its application
/// identifier), and the widget, which joins that group (Config/RingWidget.entitlements), searches every group it
/// has. Its protection is set once, when the app adds it (`WidgetPublisher`), and never appears in a query.
/// Nothing here writes or deletes.
enum WidgetKeychain {
    /// What names the entry: its class, service and account.
    static var query: [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: service,
         kSecAttrAccount: WidgetShare.keychainAccount]
    }

    /// A Debug build for the Simulator (the one with pretend rings) has an entry of its own, also where an unsigned build
    /// has no keychain group to keep it apart from the ordinary app's.
    private static var service: String {
#if DEBUG && targetEnvironment(simulator)
        WidgetShare.pretendKeychainService
#else
        WidgetShare.keychainService
#endif
    }

    /// The keychain's answer (errSecSuccess, errSecItemNotFound, errSecInteractionNotAllowed while the phone
    /// has not been unlocked since it restarted, ...) and the entry's bytes, which are nil unless it found them.
    static func read() -> (status: OSStatus, data: Data?) {
        var match = query
        match[kSecReturnData] = true
        match[kSecMatchLimit] = kSecMatchLimitOne
        var found: CFTypeRef?
        let status = SecItemCopyMatching(match as CFDictionary, &found)
        return (status, status == errSecSuccess ? found as? Data : nil)
    }
}
