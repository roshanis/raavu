import Foundation
import RingDiaryCore
import Security
import WidgetKit

/// Writes the home screen widget's snapshot, `widget.json`, as one keychain entry (`WidgetKeychain`) in the
/// app's own keychain group, which the widget joins, and asks WidgetKit to draw the widget again. The entry
/// holds only what `WidgetSnapshot` holds: no notes, steps, vitals, battery, ring name or identifier.
///
/// It is written only when its content changed (`WidgetSnapshot.differs`). It can be read after the phone's
/// first unlock since it restarted, so a sync can write it while the phone is locked, and only on this phone:
/// it never goes to iCloud Keychain or to another phone. The widget itself gets no time to run while the phone
/// is locked (its Data Protection is Complete). An update the keychain refuses leaves the old entry, except in
/// Privacy mode (P2). Then the app tries to remove the old entry, warns if that fails too, and retries
/// the write at the next foreground (`WidgetWrite`). An entry left by an earlier install of the app (keychain items can outlive deleting the
/// app) is not read back: the first write replaces it, and only then does `current()` trust it. On the main
/// actor, as its callers are.
@MainActor
enum WidgetPublisher {
    /// The entry this install wrote, or nil when there is none, it does not decode, or this install has not
    /// written it yet. A small blocking keychain call on the main actor, made once per publish.
    static func current() -> WidgetSnapshot? {
        guard UserDefaults.standard.bool(forKey: WidgetShare.writtenKey),
              let data = WidgetKeychain.read().data else { return nil }
        return try? WidgetSnapshot.decode(data)
    }

    private static var refresh = WidgetRefresh()

    /// Retry a failed hide before any request to read the entry.
    static func update(foreground: Bool, hidden: Bool, clockReload: Bool, publish: () -> Void) {
        let action = refresh.update(foreground: foreground, hidden: hidden, clockReload: clockReload)
        if action.publish { publish() }
        if action.reload { WidgetCenter.shared.reloadTimelines(ofKind: WidgetShare.widgetKind) }
    }

    /// If both a hidden write and removal fail, leave the warning and retry on the next foreground.
    @discardableResult
    static func publish(_ snapshot: WidgetSnapshot) -> WidgetWrite.Outcome {
        // Sample mode writes `WidgetSnapshot.example`, for the widget's pictures.
        guard !RingSyncModel.pretendsRings || RingSyncModel.demoFile != nil else { return .unchanged }
        let outcome = WidgetWrite.publish(snapshot, previous: current(), write: { store($0) }, remove: { removeEntry() })
        switch outcome {
        case .written:
            UserDefaults.standard.set(true, forKey: WidgetShare.writtenKey)
        case .removed:
            UserDefaults.standard.set(false, forKey: WidgetShare.writtenKey)
        case .unchanged, .keptOld, .failed:
            break
        }
        if refresh.published(outcome, hidden: snapshot.readingsHidden == true) {
            WidgetCenter.shared.reloadTimelines(ofKind: WidgetShare.widgetKind)
        }
        return outcome
    }

    /// Removes the entry; true when it is gone (or was never there).
    private static func removeEntry() -> Bool {
        let status = SecItemDelete(WidgetKeychain.query as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }

    /// Delete all my data: removes the entry whatever install wrote it, and only when it is gone draws the
    /// widget again, without numbers. True when it is gone; if not, the deletion is tried again.
    static func removeForDeletion() -> Bool {
        guard removeEntry() else { return false }
        WidgetCenter.shared.reloadTimelines(ofKind: WidgetShare.widgetKind)
        return true
    }

    /// Replaces the entry's bytes, or adds the entry when there is none, with its protection set this once.
    private static func store(_ data: Data) -> Bool {
        let entry = WidgetKeychain.query
        let status = SecItemUpdate(entry as CFDictionary, [kSecValueData: data] as CFDictionary)
        guard status == errSecItemNotFound else { return status == errSecSuccess }
        var add = entry
        add[kSecValueData] = data
        add[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }
}

/// The widget on the Home Screen, the Lock Screen or in Today View.
enum PlacedWidget {
    /// Whether a Raavu widget is on this iPhone. Also true when iOS doesn't say.
    static func exists() async -> Bool {
        await withCheckedContinuation { done in
            WidgetCenter.shared.getCurrentConfigurations { found in
                done.resume(returning: (try? found.get())?.isEmpty != true)
            }
        }
    }
}
