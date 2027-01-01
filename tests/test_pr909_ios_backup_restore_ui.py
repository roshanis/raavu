"""Tests for PR 909: iOS Ring tab > Settings > Your backups > Restore from a backup UI invariants."""

from pathlib import Path

REPO = Path(__file__).resolve().parent.parent
APP = REPO / "ios" / "RingDiary" / "RingDiary"


def test_phone_backup_restore_uses_coordinated_read_and_no_deletes():
    mac_copy = (APP / "MacBackupCopy.swift").read_text(encoding="utf-8")
    store = (APP / "PhoneRingStore.swift").read_text(encoding="utf-8")
    model = (APP / "RingSyncModel.swift").read_text(encoding="utf-8")
    section = (APP / "BackupSection.swift").read_text(encoding="utf-8")
    screen = (APP / "SettingsPage.swift").read_text(encoding="utf-8")
    restore = (APP / "RestoreModel.swift").read_text(encoding="utf-8")
    view = (APP / "RestoreView.swift").read_text(encoding="utf-8")

    # Coordinated read-only copy of picked file (never modifies user's backup).
    assert "static func copyPickedBackup(_ url: URL)" in mac_copy
    assert "url.startAccessingSecurityScopedResource()" in mac_copy
    assert "options: [.withoutChanges]" in mac_copy

    # Store delegates to RingHistory.importPhoneBackup (which enforces withNoDeletes).
    assert "func importPhoneBackup(atPath path: String, keys: [Data], sealer: BackupSealer," in store
    assert "history.importPhoneBackup(atPath: path, keys: keys, sealer: sealer, now: minute)" in store

    # Model imports off-thread and refreshes summary; the page that opened the copy removes it, whatever happens.
    assert "func restorePhoneBackup(atPath path: String, typed: [Data]) async -> RestoreResult" in model
    assert "store.importPhoneBackup(atPath: path" in model
    assert "MacBackupCopy.copyPickedBackup(url)" in restore
    for end in ("private func askForCode(", "private func fail(", "func startAgain()", "func close()"):
        body = restore[restore.index(end):]
        assert "end()" in body[:body.index("\n    }\n")], end
    assert "Self.remove(ended.folder)" in restore and ".onDisappear { model.close() }" in view

    # UI exposes Restore in both on/off states and wires fileImporter cleanly.
    assert section.count("restoreButton") >= 3  # both branches + definition
    assert "PhoneBackupRestoreWording.buttonTitle" in section
    assert "sheet = .restore(nil)" in section and "RestoreView(place: .settings, folder: folder)" in section
    # One picker for the whole page and one for the sheet; a locked copy is opened with the phone's own keys.
    assert screen.count(".fileImporter(") == 1 and view.count(".fileImporter(") == 1
    assert "BackupKeychain.all()" in model and "AESGCMBackupSealer()" in model
    # Nothing is added before the person has seen from when to when the copy goes and said it is theirs.
    calls = [p.name for p in sorted(APP.glob("*.swift")) if "ring.restorePhoneBackup(" in p.read_text(encoding="utf-8")]
    assert calls == ["RestoreModel.swift"] and restore.count("ring.restorePhoneBackup(") == 1
    bring_back = restore[restore.index("func bringBack()"):]
    assert "guard stage == .choose, let copy else { return }" in bring_back[:bring_back.index("ring.restorePhoneBackup(")]
    assert view.count("model.bringBack()") == 1 and "SetupMainButton(RestoreWording.yes) { model.bringBack() }" in view
