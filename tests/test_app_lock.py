"""App lock and the fresh confirmation before sharing or restoring (issues 142 and 143). The rules are in
RingDiaryCore (AppLockTests); here: that the app goes through them."""
from pathlib import Path

HERE = Path(__file__).resolve().parent.parent
APP = HERE / "ios" / "RingDiary" / "RingDiary"


def _read(name: str) -> str:
    return (APP / name).read_text(encoding="utf-8")


def _from(text: str, start: str, end: str) -> str:
    return text[text.index(start):text.index(end, text.index(start))]


def test_everything_is_covered_in_the_first_frame_and_sheets_too():
    app = _read("RingDiaryApp.swift")
    assert ".overlay { if lock.cover != .none { AppLockCover(lock: lock) } }" in app
    assert ".accessibilityHidden(lock.cover != .none)" in app
    lock = _read("AppLock.swift")
    assert "made.windowLevel = .alert + 1" in lock
    assert "accessibilityViewIsModal = true" in lock
    # iOS can drop the scene in the background and make a new one: the window belongs to the one on the screen.
    assert "guard let scene, window?.windowScene !== scene else { return }" in lock
    for notice in ("willDeactivate", "didEnterBackground", "didActivate"):
        assert f"on(UIScene.{notice}Notification)" in lock, notice
    # Without a queue the cover is up before iOS goes on to take the app switcher's picture.
    assert "queue: nil" in lock
    # The cover holds no reading: it doesn't know the models that have them.
    cover = _from(lock, "struct AppLockCover: View", "struct AppLockRow")
    assert "EnvironmentObject" not in cover and "RingSyncModel" not in cover


def test_syncs_and_reminders_do_not_ask_about_the_lock():
    users = sorted(p.name for p in APP.glob("*.swift") if "AppLock.shared" in p.read_text(encoding="utf-8"))
    # "New in Raavu" only looks whether the cover is off, so it doesn't count as shown while nobody can read it.
    assert users == ["AppLock.swift", "FeatureTourViews.swift", "RingDiaryApp.swift"]
    news = (APP / "FeatureTourViews.swift").read_text(encoding="utf-8")
    assert news.count("lock.") == news.count("lock.cover == .none") == 1
    def calls(what: str) -> dict:
        counts = {p.name: p.read_text(encoding="utf-8").count(what) for p in APP.glob("*.swift")}
        return {name: count for name, count in counts.items() if count}
    assert calls("DeviceOwner.ask(") == {"AppLock.swift": 1, "DeleteAllRun.swift": 1}
    # Sharing and restoring go through the check that also drops a yes from before Raavu was left.
    assert calls("DeviceOwner.confirm(") == {"AllDaysPage.swift": 1, "DoctorReportPage.swift": 1, "RingSyncModel.swift": 2}
    assert calls("ShareLink(") == {"SetupCheckSection.swift": 1}, "a share button that shows readings asks first"


def test_sharing_and_restoring_ask_first_and_a_no_leaves_everything():
    page = _read("DoctorReportPage.swift")
    for opener, end, work in (("func makeFiles()", "@Published", "DoctorReportFiles.write("),
                              ("func makeDataFiles()", "private func ownerConfirms", "DoctorReportFiles.writeData(")):
        make = _from(page, opener, end)
        assert make.index("guard await ownerConfirms(shown, id: id) else {") < make.index(work), opener
        # One question for making and sharing.
        assert make.count("ownerConfirms(") == 1
    confirms = _from(page, "private func ownerConfirms", "private func show(")
    assert "self.ticket.isCurrent(id) && self.state == .ready(shown)" in confirms
    # Left while the files were still being written: they are removed, and no share sheet opens.
    left = _from(page, "UIApplication.didEnterBackgroundNotification", ".onDisappear")
    assert "report.leftTheApp()" in left and "func leftTheApp() { ticket.invalidate() }" in page
    model = _read("RingSyncModel.swift")
    for opener, end, work in (("func restorePhoneBackup(", "static func restoreText(", "MacBackupCopy.copyPickedBackup(url)"),
                              ("func importFromMac(", "func restorePhoneBackup(", "MacBackupCopy.newest(")):
        action = _from(model, opener, end)
        assert (action.index("isImporting = true")
                < action.index("guard await DeviceOwner.confirm(AppLockWording.restoreReason) == .goAhead else {")
                < action.index("isImporting = false") < action.index(work)), opener


def test_the_widget_follows_the_lock():
    model = _read("RingSyncModel.swift")
    assert model.count("let hidden = Self.widgetHidesReadings") == 2
    assert "appLock: UserDefaults.standard.bool(forKey: AppLockFlow.key)" in model
    assert "RingSyncModel.shared.privacyModeChanged()" in _read("AppLock.swift")


def test_the_docs_tell_of_it():
    phone = (HERE / "docs" / "IPHONE.md").read_text(encoding="utf-8")
    assert "Ring tab > Settings > Display > App lock" in phone
    assert "Require Face ID" in phone   # how it differs from the iPhone's own lock
    assert "App lock" in (HERE / "docs" / "PRIVACY.md").read_text(encoding="utf-8")
    assert "App lock" in (HERE / "README.md").read_text(encoding="utf-8")
