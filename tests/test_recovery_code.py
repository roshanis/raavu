"""The recovery code and "I've used Raavu before" (issue 298). What a code is, which copy a restore opens and what it adds
are tested in RingStore, RingKit and RingDiaryCore. These checks hold what only the app target can break, and it has no
tests of its own: when a code counts, who can see it, and that nothing opens or saves by itself."""

import re
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
APP = ROOT / "ios" / "RingDiary" / "RingDiary"


def _code(name: str) -> str:
    return "\n".join(line.split("//", 1)[0] for line in (APP / name).read_text(encoding="utf-8").splitlines())


def _body(code: str, start: str) -> str:
    """A type's function (or a view's property), from its first line to the brace that closes it."""
    code = code[code.index(start):]
    return code[:code.index("\n    }\n")]


MODEL, SHEET, SECTION = _code("RecoveryCodeModel.swift"), _code("RecoveryCodeSheet.swift"), _code("BackupSection.swift")
BACKUPS, KEYCHAIN = _code("PhoneBackupModel.swift"), _code("BackupKeychain.swift")
RESTORE, VIEW = _code("RestoreModel.swift"), _code("RestoreView.swift")


def test_a_code_is_never_logged_stored_or_sent():
    for path in sorted(APP.glob("*.swift")):
        code = _code(path.name)
        if "BackupRecoveryCode" not in code:
            continue
        for word in ("print(", "NSLog", "Logger", "os_log", "URLSession", "UIActivityViewController", "ShareLink", ".write(to:"):
            assert word not in code, (path.name, word)
    # The settings hold which key the code belongs to, not the code and not the key.
    use = _body(BACKUPS, "func useCode(")
    assert "let id = BackupLock.keyID(code.key)" in use and "defaults.set(id, forKey: Key.codeKeyID)" in use
    assert use.count("defaults.set(") == 1 and "code.text" not in BACKUPS


def test_a_code_counts_only_once_the_person_has_it():
    # Its key goes into the keychain in `keep`, after the typed part was right.
    assert MODEL.count("BackupKeychain.keep(") == 1 and MODEL.count("useCode(") == 1
    keep = _body(MODEL, "private func keep(")
    kept = keep.index("BackupKeychain.keep(code.key)")
    assert kept < keep.index("return", kept) < keep.index("backups.useCode(code)")
    check = _body(MODEL, "func check(")
    assert check.index("guard code.matches(typed, group: group) else {") < check.index("return") < check.index("keep(code)")
    back = _body(MODEL, "func bringKeyBack(")
    refused = back.index("guard BackupLock.keyID(code.key) == id else {")
    assert refused < back.index("return", refused) < back.index("keep(code)")
    assert len(re.findall(r"(?<!func )\bkeep\(code\)", MODEL)) == 2


def test_a_code_typed_for_a_restore_counts_only_after_yes_bring_it_back():
    # It can be another person's: until their history was confirmed and is back, its key stays out of the keychain, where
    # the newest key would lock this person's own next backup.
    typed = _body(RESTORE, "func typed(")
    assert typed.index("guard missingKeys.contains(BackupLock.keyID(code.key)) else {") < typed.index("typedCodes.append(code)")
    assert "BackupKeychain" not in typed and "useCode" not in typed
    keep = _body(RESTORE, "private func keepKey(")
    assert "typedCodes.first(where: { BackupLock.keyID($0.key) == id })" in keep and "let id = copy.look.keyID" in keep
    assert keep.index("BackupKeychain.keep(code.key)") < keep.index("return false") < keep.index("ring.backups.useCode(code)")
    # Without a code too: the copies after a restore open with the key of the one brought back, not with one that came later.
    assert keep.index("return false") < keep.index("ring.backups.noteKey(id)")
    assert RESTORE.count("BackupKeychain.keep(") == 1 and RESTORE.count("useCode(") == 1 and RESTORE.count("keepKey(") == 2
    back = _body(RESTORE, "func bringBack(")
    assert back.index("ring.restorePhoneBackup(") < back.index("case .done(let summary):") < back.index("await keepKey(of: copy)") < back.index("ring.goOnSaving(")
    # Until then the search and the restore get it by hand.
    assert len(re.findall(r"typed: typed\b", RESTORE)) == 3 and "typed: typedKeys)" in back
    # Another folder or file starts without them, and the page doesn't keep the text.
    for end in ("private func take(", "func startAgain("):
        assert "typedCodes = []" in _body(RESTORE, end), end
    assert '.onChange(of: model.stage) { typed = "" }' in VIEW
    # It is for the copy on the page: one that the person chose stays the one that is opened.
    assert "lookAgain()" in typed and "if let chosen { open(chosen, saying: line) } else { look(saying: line) }" in _body(RESTORE, "private func lookAgain(saying")


def test_the_code_is_shown_after_the_phones_own_question_and_not_in_the_app_switcher():
    load = _body(MODEL, "func load()")
    shown = load[load.index("case .save, .show:"):]
    assert shown.index("DeviceOwner.confirm(RecoveryCodeWording.showReason) == .goAhead") < shown.index("BackupKeychain.read()")
    # The sheet that opens by itself asks too, unless the key was made for the copy just saved.
    assert shown.index("if purpose == .first, !backups.takeNewKey(BackupLock.keyID(key)) {") < shown.rindex("DeviceOwner.confirm(") < shown.rindex("stage = .code(code)")
    assert MODEL.count("DeviceOwner.confirm(") == 2 and "newKeyID = isNew && isFirstCopy ? keyID : nil" in BACKUPS
    assert "CodeGroups(groups: scenePhase == .active ? code.groups :" in SHEET
    assert ".opacity(scenePhase == .active ? 1 : 0)" in VIEW[VIEW.index("struct CodeField"):]
    copy = _body(MODEL, "func copy(")
    assert ".localOnly: true" in copy and ".expirationDate: Date().addingTimeInterval(120)" in copy
    assert MODEL.count("UIPasteboard") == 1 and "UIPasteboard" not in SHEET + VIEW + SECTION


def test_a_keychain_that_cant_be_read_never_gets_a_new_key():
    # An empty answer and no answer are not the same: a second key would lock copies that no saved code opens.
    current = _body(KEYCHAIN, "static func current(codeKeyID:")
    assert current.index("try? read()") < current.index("return .unavailable") < current.index("BackupKeyChoice.forNewCopy(")
    backup = _body(BACKUPS, "private func save(")
    assert "BackupKeychain.current(codeKeyID: codeKeyID, inUse: inUse)" in backup
    # Nor does one whose items can't be used.
    assert "if keys.isEmpty, !items.isEmpty { throw NotReadable() }" in _body(KEYCHAIN, "static func read(")
    assert "if case .codeKeyMissing = key { codeKeyMissing = true } else { problem = PhoneBackupWording.problem(.noKey) }" in backup


def test_the_sheet_opens_by_itself_only_after_the_first_copy_in_a_chosen_folder():
    assert BACKUPS.count("isFirstCopy = true") == 2
    # Also in a folder that a restore goes on with: its key can have come through iCloud Keychain, and then there is no code yet.
    assert all("isFirstCopy = true" in _body(BACKUPS, f"func {name}(") for name in ("chooseFolder", "goOn"))
    assert BACKUPS.count("offersCode = isFirstCopy && self.codeKeyID == nil") == 1
    offer = SECTION[SECTION.index("struct CodeOffer"):]
    assert "content.task(id: backups.offersCode && ready)" in offer
    # A page that went away in the meantime doesn't use the offer up.
    assert offer.index("!Task.isCancelled, backups.offersCode") < offer.index("backups.codeWasOffered()") < offer.index("            open()")
    assert "CodeOffer(backups: backups, ready: sheet == nil) { sheet = .code(.first) }" in SECTION and SECTION.count(".code(.first)") == 1
    assert "CodeOffer(backups: ring.backups, ready: model.stage == .done) { showsCode = true }" in VIEW


def test_a_restore_goes_on_with_a_folder_only_when_it_was_asked():
    offers = _body(RESTORE, "var offersFolder: Bool")
    assert "!ring.backups.hasFolder || picked == refused" in offers
    assert "Toggle(RestoreWording.keepFolder, isOn: $model.keepsFolder)" in VIEW
    on = _body(BACKUPS, "func goOn(")
    assert on.index("PhoneBackupFiles.adopt(") < on.index("startUsing(") < on.index("state.recordingAdopted(") < on.index("backUpNow(store:")
    # Only the folder they looked into, and the page waits for the first copy and says when there is none.
    assert "seen: seen, opened: opened" in on and on.index("?.value") < on.index("RestoreWording.firstCopyMissing(")


def test_the_first_setup_offers_the_way_back():
    setup = _code("SetupView.swift")
    assert "FirstSetup.usedBefore" in setup and "RestoreView(place: .setup)" in setup
    assert VIEW.count("ring.startWithRing()") == 2   # without a backup, and after it is back


def test_a_code_saved_during_a_backup_gets_a_copy_of_its_own():
    # Before the copy is locked, that one gets the new key.
    backup = _body(BACKUPS, "private func save(")
    lock = backup[backup.index("repeat {"):backup.index("guard let (locked, keyID, isNew) = lockedCopy else {")]
    assert lock.index("let codeKeyID = self.codeKeyID") < lock.index("lockedFor = codeKeyID") < lock.index("BackupKeychain.current(")
    assert lock.index("BackupLock.lockCopy(") < lock.index("} while codeKeyID != lockedFor")
    # After that, one more backup follows once this one is done, by the same way as a tap: never in the background, and never
    # by the save itself.
    assert "self.codeKeyID" in lock and backup.count("save(store") == 0
    assert "await saving?.value" in _body(BACKUPS, "func whenSaved(").split("\n")[0] and "saving = task" in backup
    follow = _body(_code("RingSyncModel.swift"), "func backUpForCode(")
    assert follow.index("await backups.whenSaved()") < follow.index("if backups.needsCopyForCode { backUpNow() }")
    assert SECTION.count("ring.backUpForCode()") == 1 and VIEW.count("ring.backUpForCode()") == 1
    # Also after a restore that doesn't go on in its folder: this phone can have one already, whose copies have another key.
    back = _body(RESTORE, "func bringBack(")
    assert back.index("ring.goOnSaving(") < back.index("} else if !kept {") < back.index("} else {", back.index("keyNotKept")) < back.index("ring.backUpForCode()")
    needs = _body(BACKUPS, "var needsCopyForCode: Bool")
    assert "state.lastBackupAt == nil || !lastCopyOpens(with: codeKeyID)" in needs, "also when none could be saved before"


def test_a_missing_key_is_looked_for_again():
    # The key of the saved code can come back through iCloud Keychain at any time.
    assert "if !isDemo, codeKeyMissing { checkCodeKey() }" in _body(BACKUPS, "func backUpByItself(")
    note = _body(BACKUPS, "func noteKey(")
    assert note.index("checkCodeKey()") < note.index("guard state.keyID == nil"), "after a restore"
    # What the look finds, a code that was typed or made, and a copy that was saved with its key each end "gone".
    assert "codeKeyMissing = !held.contains { BackupLock.keyID($0) == id }" in _body(BACKUPS, "private func checkCodeKey()")
    assert "codeKeyMissing = false" in _body(BACKUPS, "func useCode(")
    saved = _body(BACKUPS, "private func save(")
    assert saved.index("keep(state.recordingSuccess(") < saved.index("codeKeyMissing = false")


def test_a_folder_that_changed_is_looked_into_again_before_anything_comes_back():
    back = _body(RESTORE, "func bringBack(")
    look = back.index("guard await datesAreRight(for: copy) else {")
    assert look < back.index("return lookAgain(saying: RestoreWording.folderChanged)") < back.index("ring.restorePhoneBackup(")
    assert "chosen = nil" not in back, "a choice from the list stays"
    dates = _body(RESTORE, "private func datesAreRight(")
    assert "chosen = self.chosen != nil" in dates and "seen = now" in dates
    assert "PhoneBackupFiles.lookAgain(bookmark: picked.bookmark, since: before, opened: opened, chosen: chosen)" in dates
    # The folder is listed before the search, so what arrives in between counts as new.
    reader = _code("BackupFolderReader.swift")
    for start, step in (("static func newest(", ".newest()"), ("static func open(", ".open(backup)")):
        body = _body(reader, start)
        assert body.index("let listed = listing(of: folder)") < body.index(step) < body.index("seen(folder, listing: listed,")
    # What can't be kept afterwards is said, also when no folder is gone on with.
    assert back.index("} else if !kept {") < back.index("folderLine = RestoreWording.keyNotKept")
    on = _body(BACKUPS, "func goOn(")
    assert "case .failure(.notReadable): return RestoreWording.folderStillDownloading" in on
    assert "case .failure(.otherOwner): return RestoreWording.folderChangedMeanwhile" in on
