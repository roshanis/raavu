"""Ring tab > Settings > Delete all my data (issue 178, section C): it covers every place the app stores something,
nothing opens or syncs until it is finished, and the page and the privacy text agree. The rules themselves
are tested in Swift (DeleteAllTests)."""

import plistlib
import re
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
IOS = ROOT / "ios"
APP = IOS / "RingDiary" / "RingDiary"


def _code(path: Path) -> str:
    return "\n".join(re.sub(r"(?<!:)//.*", "", line) for line in path.read_text(encoding="utf-8").splitlines())


def _sources():
    for path in sorted(IOS.rglob("*.swift")):
        if "Tests" not in path.parts and ".build" not in path.parts:
            yield path, _code(path)


def _function(code: str, opener: str) -> str:
    start = code.index(opener)
    depth = 0
    for i in range(code.index("{", start), len(code)):
        depth += {"{": 1, "}": -1}.get(code[i], 0)
        if depth == 0:
            return code[start:i + 1]
    raise AssertionError(opener)


def test_every_place_the_app_stores_something_is_covered():
    """A new storage place fails here until Delete all my data covers it."""
    for path, code in _sources():
        for place in ("documentDirectory", "cachesDirectory", "libraryDirectory", "NSHomeDirectory",
                      "containerURL(forSecurityApplicationGroup", "NSUbiquitousKeyValueStore", "suiteName:"):
            assert place not in code, f"{path.name}: {place}"
        # Application Support: only the folder "Ring", and the deletion's own mark.
        for match in re.finditer(r"\.applicationSupportDirectory", code):
            after = code[match.start():match.start() + 300]
            assert 'appendingPathComponent("Ring", isDirectory: true)' in after or path.name == "DeleteAllRun.swift", path.name
    # Keychain: the widget's entry (deleted) and the backup keys (kept, and the page says so).
    adds = sorted(path.name for path, code in _sources() if "SecItemAdd(" in code)
    assert adds == ["BackupKeychain.swift", "WidgetPublisher.swift"]


def test_the_pass_covers_files_copies_settings_widget_and_notifications():
    run = _function(_code(APP / "DeleteAllRun.swift"), "private func deleteEverything()")
    steps = ["RingFolder.url()", "DeleteAllData.removeFolder(folder)", "FileManager.default.temporaryDirectory",
             "WidgetPublisher.removeForDeletion()", "removeAllPendingNotificationRequests()",
             "removeAllDeliveredNotifications()", "DeleteAllData.removeSettings(domain: domain)", "state = .after("]
    at = [run.index(step) for step in steps]
    assert at == sorted(at)
    assert "BackupKeychain" not in run and "backups" not in run


def test_nothing_is_deleted_before_the_yes_and_the_mark():
    start = _function(_code(APP / "DeleteAllRun.swift"), "func start(removeFromHealth: Bool) async")
    steps = ["busyForDeletion", "state = .working", "Self.confirmed()", "removeForDeletion()", "mark.set()",
             "closeForDeletion()", "deleteEverything()"]
    at = [start.index(step) for step in steps]
    assert at == sorted(at)
    page = _code(APP / "DeleteAllPage.swift")
    assert page.count("run.start(") == 1
    assert "run.start(" in page[page.index(".confirmationDialog("):]


def test_nothing_opens_syncs_or_writes_while_a_deletion_is_unfinished():
    ring = _code(APP / "RingSyncModel.swift")
    for opener in ("func start()", "private func openStoreIfNeeded()", "func appBecameActive()",
                   "private func runSync(", "func planAutomaticSync()", "func refreshPhoneSummary() async",
                   "private func publishWidget()"):
        assert "DeleteAllRun.shared.blocksWork" in _function(ring, opener), opener
    health = _code(APP / "HealthExport.swift")
    assert "DeleteAllRun.shared.blocksWork" in _function(health, "func trigger(_ trigger: HealthTrigger)")
    app = _code(APP / "RingDiaryApp.swift")
    root = _function(app, "struct RingDiaryApp: App")
    # The models read files and settings when they are made: the App itself holds none of them.
    assert re.findall(r"@StateObject private var (\w+)", root) == ["deletion"]
    first = _function(root, "init()")
    assert first.index("blocksWork") < first.index("RingSyncModel.shared.start()")
    refresh = root[root.index(".backgroundTask("):]
    assert refresh.index("blocksWork") < refresh.index("backgroundRefresh()")
    assert root.index("deletion.state.hidesApp") < root.index("DeleteAllScreen(") < root.index("AppWithData()")


def test_face_id_has_its_text_and_a_failed_question_means_no():
    info = plistlib.loads((IOS / "RingDiary" / "Config" / "Info.plist").read_bytes())
    assert info["NSFaceIDUsageDescription"] == "Raavu asks for Face ID before it deletes all your data."
    asked = _function(_code(APP / "DeleteAllRun.swift"), "static func confirmed() async -> Bool")
    assert "return error?.code == LAError.passcodeNotSet.rawValue" in asked


def test_docs_name_the_page():
    for doc in ("README.md", "docs/PRIVACY.md", "docs/IPHONE.md"):
        assert "Delete all my data" in (ROOT / doc).read_text(encoding="utf-8"), doc
    privacy = (ROOT / "docs" / "PRIVACY.md").read_text(encoding="utf-8")
    assert "`Library/Application Support/delete-all-confirmed`" in privacy
