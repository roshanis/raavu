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
        # Application Support: only the folder "Ring", the deletion's marks and the note of what stays in Health.
        assert "applicationSupportDirectory" not in code or path.name == "RingFolder.swift", path.name
        for match in re.finditer(r"RingFolder\.support\b[^\n]*", code):
            assert "DeleteAllFlow(" in code[match.start() - 40:match.start()] or "keptFileName" in match[0], path.name
    # Keychain: the widget's entry (deleted) and the backup keys (kept, and the page says so).
    adds = sorted(path.name for path, code in _sources() if "SecItemAdd(" in code)
    assert adds == ["BackupKeychain.swift", "WidgetPublisher.swift"]


def test_the_pass_covers_files_copies_settings_widget_and_notifications():
    worker = _code(APP / "DeleteAllRun.swift")
    run = _function(worker, "func erase(confirmed: Date) async")
    # The gate first, then the note of what stays in Health before the ledger goes, and the settings last.
    steps = ["DataGate.shared.set(shut: true)", "DeleteAllData.removeRing(RingFolder.path, healthRecord: HealthExportRunner.ledgerFileName)",
             "HealthExportRunner.noteWhatStaysInHealth(ledger: $0, confirmed: confirmed)", "FileManager.default.temporaryDirectory",
             "WidgetPublisher.removeForDeletion()", "Self.removeNotifications()",
             "DeleteAllData.removeSettings(domain: domain)", "CFPreferencesAppSynchronize("]
    at = [run.index(step) for step in steps]
    assert at == sorted(at)
    assert "BackupKeychain" not in run and "backups" not in run
    notes = _function(worker, "private static func removeNotifications() async")
    assert notes.index("removeAllPendingNotificationRequests()") < notes.index("pendingNotificationRequests().count")
    assert notes.index("removeAllDeliveredNotifications()") < notes.index("deliveredNotifications().count")
    # Looking where the folder is makes nothing, so a full disk can't stop a deletion.
    folder = _code(APP / "RingFolder.swift")
    assert "create" not in folder[:folder.index("static func url() throws")]


def test_the_yes_comes_from_the_confirmation_only():
    page = _code(APP / "DeleteAllPage.swift")
    assert page.count("run.start(") == 1
    assert "run.start(" in page[page.index(".confirmationDialog("):]


def test_running_plans_are_stopped_and_waited_for_and_none_adds_anything_after():
    ring = _code(APP / "RingSyncModel.swift")
    close = _function(ring, "func closeForDeletion() async")
    running = re.search(r"let running = \[([^\]]*)\]", close)[1]
    assert running == "startTask, reminderPlan, weekPlan, dreamPlan, expiryPlan, driftTask"
    assert close.index("task?.cancel()") < close.index("await task?.value")
    # Every notification is added in one of those tasks, right after a look at its cancellation.
    adds = [m.start() for m in re.finditer(r"await center\.add\(", ring)]
    assert len(adds) == 5 == len(re.findall(r"\bcenter\.add\(|\.add\(request\)", ring))
    for at in adds:
        opened = max(ring.rfind(f"{name} = Task {{", 0, at) for name in running.split(", "))
        assert opened > 0 and "Task.isCancelled" in ring[opened:at]
    # A permission question answered during a deletion saves nothing.
    for m in re.finditer(r"requestAuthorization\(options: \[\.alert, \.sound\]\)\) \?\? false\n", ring):
        assert ring[m.end():].lstrip().startswith("guard !DeleteAllRun.shared.blocksWork else { return }")


def test_nothing_opens_syncs_or_writes_while_a_deletion_is_unfinished():
    ring = _code(APP / "RingSyncModel.swift")
    for opener in ("func start()", "private func openStoreIfNeeded()", "func appBecameActive()",
                   "private func runSync(", "func planAutomaticSync()", "func refreshPhoneSummary() async",
                   "private func publishWidget()", "func findRing()", "func choose(", "func importFromMac(",
                   "func chooseBackupFolder(", "func backUpNow()", "private func backUpByItself(synced: Bool)", "func weekSettled(", "func markWeekSeen(",
                   "func restorePhoneBackup(", "func goOnSaving(", "func startNearby() async"):
        assert "DeleteAllRun.shared.blocksWork" in _function(ring, opener), opener
    health = _code(APP / "HealthExport.swift")
    assert "DeleteAllRun.shared.blocksWork" in _function(health, "func trigger(_ trigger: HealthTrigger)")
    # An answer that comes late: Apple's sheet, the folder check, iCloud's word about the last copy.
    asked = _function(health, "private func askThenRun()")
    assert asked.index("blocksWork") < asked.index("Task {")
    late = asked[asked.index("} catch {"):]
    assert late.index("blocksWork") < late.index("saveSwitch()")
    backups = _code(APP / "PhoneBackupModel.swift")
    assert "private var deleting: Bool { DeleteAllRun.shared.blocksWork }" in backups
    for opener in ("func keep(", "func refresh(_ fresh", "func backUpNow(", "func backUpByItself(", "func setDaily("):
        assert "!deleting" in _function(backups, "private " + opener if "private " + opener in backups else opener), opener
    chosen = _function(backups, "func chooseFolder(")
    assert chosen.count("!deleting") == 2 and chosen.rindex("!deleting") < chosen.index("startUsing(")
    # The same for a folder that a restore goes on with, and for a recovery code.
    goes_on = _function(backups, "func goOn(")
    assert goes_on[:goes_on.index("startUsing(")].count("!deleting") == 2
    code = _function(backups, "func useCode(")
    assert code.index("!deleting") < code.index("defaults.set(")
    assert backups.count("defaults.set(") == sum(_function(backups, name).count("defaults.set(") for name in (
        "private func startUsing(", "func setDaily(", "func useCode(", "private func keep(", "private func refresh(_ fresh")) + 2   # the owner number, and:
    assert "if hasFolder || state.chosenAt != nil, !deleting, defaults.object(forKey: Key.daily) == nil { defaults.set(false, forKey: Key.daily) }" in backups
    # Health is asked again after a cold start without making the ring model, which reads and tidies the settings.
    assert "RingSyncModel.shared" not in _function(health, "private func makeRunner()")
    removal = _function(health, "func removeForDeletion() async") + _function(health, "private func removeNow(")
    assert "RingSyncModel" not in removal
    # A deletion that ends with Keep my data has not hidden when the last run was.
    assert "removeNow(keepingLastRun: true)" in removal and "!keepingLastRun {" in removal
    worker = _code(APP / "DeleteAllRun.swift")
    assert "HealthExportModel.shared.turnOffForDeletion()" in _function(worker, "func turnOffHealth() -> Bool")
    off = _function(health, "func turnOffForDeletion() -> Bool")
    assert off.index("turnedOff()") < off.index("saveSwitch()") < off.index("return CFPreferencesAppSynchronize(")
    assert "available" not in off
    # A report for the doctor is written outside the main actor, also after its page was closed.
    assert "DoctorReportModel.isWriting" in _function(worker, "var isBusy: Bool")
    report = _code(APP / "DoctorReportPage.swift")
    assert report.count("Task.detached") == 2
    for opener in ("func makeFiles()", "func makeDataFiles()"):
        make = _function(report, opener)
        assert make.index("blocksWork") < make.index("Self.writing += 1") < make.index("Task.detached")
        # Counted until the files are shown. Without a confirmation nothing was written, so the count ends there.
        refused, written = make.split("Task.detached")
        assert written.index("show(urls") < written.index("Self.writing -= 1")
        assert refused.count("Self.writing -= 1") == 1
        assert refused.index("await ownerConfirms(") < refused.index("Self.writing -= 1") < refused.index("return\n            }")
    assert "exclusiveLinkUse" in ring[ring.index("var busyForDeletion"):][:200]
    summary, days = _code(APP / "SummaryModel.swift"), _code(APP / "DashboardModel.swift")
    for code, opener in ((summary, "func usePickedFolder("), (summary, "func folderWasFound("), (days, "private func recordRevision(")):
        assert "DeleteAllRun.shared.blocksWork" in _function(code, opener), opener
    app = _code(APP / "RingDiaryApp.swift")
    root = _function(app, "struct RingDiaryApp: App")
    # The models read files and settings when they are made: the App itself holds none of them.
    assert re.findall(r"@StateObject private var (\w+)", root) == ["deletion"]
    first = _function(root, "init()")
    assert first.index("blocksWork") < first.index("RingSyncModel.shared.start()")
    refresh = root[root.index(".backgroundTask("):]
    assert refresh.index("blocksWork") < refresh.index("backgroundRefresh()")
    # Nothing on the screens can be tapped while Face ID is asked.
    assert root.index("AppWithData()") < root.index(".disabled(deletion.blocksWork)") < root.index(".overlay {")
    assert root.index("deletion.state.hidesApp") < root.index("DeleteAllScreen(") < root.index("AppWithData()")


def test_face_id_has_its_text_and_a_failed_question_means_no():
    info = plistlib.loads((IOS / "RingDiary" / "Config" / "Info.plist").read_bytes())
    assert info["NSFaceIDUsageDescription"] == (
        "Raavu asks for Face ID before it deletes, shares or restores your data, and before it opens if you turn on "
        "App lock.")
    asked = _function(_code(APP / "DeleteAllRun.swift"), "nonisolated func confirmed() async -> Bool")
    assert "await DeviceOwner.ask(DeleteAllWording.unlockReason).allowsAction" in asked
    # Only a phone without a passcode may go on without an answer (OwnerAnswer.allowsAction, AppLockTests).
    owner = _function(_code(APP / "AppLock.swift"), "enum DeviceOwner")
    assert "return error?.code == LAError.passcodeNotSet.rawValue ? .noPasscode : .refused" in owner
    assert "ok ? .confirmed : .refused" in owner


def test_the_page_says_what_happens_with_health():
    page = _code(APP / "DeleteAllPage.swift")
    # The note with the date is one of the things that stay (DeleteAllTests), so the page always tells of it.
    assert "ForEach(DeleteAllWording.stays, id: \\.self) { Text($0) }" in page
    assert "if !offersHealth { Text(DeleteAllWording.staysInHealth) }" in page
    left = page[page.index("case .healthLeft(let left):"):page.index("case .closeRaavu:")]
    assert "heading(DeleteAllWording.healthTitle(left))" in left
    assert "couldNotGoOn ? DeleteAllWording.tryAgain : DeleteAllWording.healthAgain" in left
    assert "run.message" in left


def test_the_health_record_is_opened_only_as_a_file_in_its_own_folder():
    runner = _code(APP / "HealthExportRunner.swift")
    assert "HealthLedger.open(at: ledgerURL)" in runner and "HealthLedger(path:" not in runner
    # Every export goes by the note, with the day this install made its database.
    assert "let kept = try? kept(ledger, today: window.upperBound)" in _function(runner, "func run(store: PhoneRingStore")
    assert "kept: kept," in runner and "HealthKept.load(" not in runner
    assert "HealthKept.decide(Self.keptURL, ledger: ledger, installed: Self.installed(), today: today)" in runner
    assert '"ring.db"' in _function(runner, "private static func installed()")
    # A new install notes its day before it makes its database; a removal decides before it empties the record.
    opened = _function(_code(APP / "PhoneRingStore.swift"), "static func open() throws")
    assert (opened.index("if !FileManager.default.fileExists(atPath: file.path) { HealthExportRunner.noteInstall() }")
            < opened.index("RingHistory(path: file.path)"))
    remove = _function(runner, "func remove(now: Date) async")
    assert remove.index("if let ledger { _ = try? kept(ledger, today: window.upperBound) }") < remove.index("HealthExporter.removeAll(")
    # Every outcome of the removal reaches the page and the card.
    remove = _function(runner, "func remove(now: Date) async")
    for outcome in ("result.failed", "refused.contains(.sleep)", "refused.contains(.steps)", "foundNone.contains(.sleep)",
                    "foundNone.contains(.steps)", "!result.byIDOnly.isEmpty"):
        assert outcome in remove, outcome
    # The day is looked at again after a run, which may have repaired the note.
    start = _function(_code(APP / "HealthExport.swift"), "private func startRun()")
    assert start.index("runner.run(") < start.rindex("refreshStatuses()") < start.rindex("workEnded()")


def test_docs_name_the_page():
    for doc in ("README.md", "docs/PRIVACY.md", "docs/IPHONE.md"):
        assert "Delete all my data" in (ROOT / doc).read_text(encoding="utf-8"), doc
    privacy = (ROOT / "docs" / "PRIVACY.md").read_text(encoding="utf-8")
    for name in ("delete-all-confirmed", "delete-all-health", "health-kept.json"):
        assert f"`Library/Application Support/{name}`" in privacy, name
    assert "Delete all my data deletes it too" in privacy
    for word in ("contributors", "week.more"):
        assert word in privacy, word
