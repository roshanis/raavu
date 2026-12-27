"""Choosing a ring in the app: it is saved only after it connected. The rules themselves are run by
RingKit's RingTryoutTests; these check that the app goes through them."""
import re
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
APP = ROOT / "ios/RingDiary/RingDiary"
MODEL = (APP / "RingSyncModel.swift").read_text(encoding="utf-8")


def _func(head: str) -> str:
    start = MODEL.index(head)
    return MODEL[start:MODEL.index("\n    }\n", start)]


def test_tapping_a_ring_saves_nothing_before_it_has_answered():
    choose = _func("func choose(_ candidate: RingCandidate")
    # Whether it is kept is RingKit's decision (RingTryout.choose, run by RingTryoutTests).
    assert re.search(r"RingTryout\.choose\(nextPin, link: link, pins: trialPins\) \{[^}]*keep\(candidate\)\s+\}", choose)
    assert MODEL.count(" keep(candidate)") == 1 and "RingTryout.run(" not in MODEL
    for word in ("pinStore.save", "defaults.", "ringName =", "resetDeviceSyncState", "saveLog", "trialPins.keep"):
        assert word not in choose, word
    # One place keeps a tried ring, and the link reads its ring only through the store that can hold a try.
    assert MODEL.count("trialPins.keep()") == 1
    assert MODEL.count("PhoneLink(pinStore: trialPins)") == 1 and MODEL.count("Link(pinStore:") == 1
    link = (ROOT / "ios/RingKit/Sources/RingSync/CoreBluetoothLink.swift").read_text(encoding="utf-8")
    assert "func choose(" not in link and link.count("pinStore.save(") == 1


def test_the_first_sync_starts_from_nothing_known_about_the_ring_before():
    keep = _func("private func keep(_ candidate: RingCandidate")
    # Whether it is another ring is asked while the try, with all the link learned, is still on.
    assert keep.index("trialPins.triesAnotherRing()") < keep.index("trialPins.keep()")
    assert keep.index("resetDeviceSyncState()") < keep.index("trialPins.keep()") < keep.index("runSync(userActive: true")
    assert "link?.cancelConnectionNow()" in keep
    # The ring's clock too: a ring chosen on a day the last one's clock was set gets its own.
    assert "PhoneRingStore.forgetClockSet()" in _func("private func resetDeviceSyncState()")
    forget = (APP / "PhoneRingStore.swift").read_text(encoding="utf-8")
    forget = forget[forget.index("static func forgetClockSet()"):][:300]
    assert "clockOtherRingKey" in forget and "removeObject" not in forget.split("static func clockPolicy")[0]


def test_nothing_else_uses_the_link_while_a_ring_is_tried():
    choose = _func("func choose(_ candidate: RingCandidate")
    assert choose.index("isFinding = true") < choose.index("RingTryout.choose(")
    assert "guard connectingTo == nil else { return }" in _func("func ringCameIntoRange()")
    assert "connectingTo == nil else { return }" in _func("private func refreshPairing()")
    ran_out = _func("private func tryoutTimeRanOut()")
    assert ran_out.index("link?.cancelConnectionNow()") < ran_out.index("endTryoutTime()")


def test_the_list_says_what_a_tap_changes_on_the_ring():
    section = (APP / "RingSettingsSection.swift").read_text(encoding="utf-8")
    assert section.index("RingWording.tapYourRing(ring.loggingPrefs)") < section.index("ForEach(ring.candidates)")
    assert "RingWording.connecting(to:" in section
    # What the ring records is the person's choice, so the section's other text names no fixed values.
    assert "every 30 minutes" not in section


def test_a_line_about_bluetooth_goes_once_it_is_on_or_allowed():
    """Codex on PR 259: it stayed after Bluetooth was turned on again, and a sync that failed for it could bring it back up to 5
    seconds later. The rules are in PhoneSyncTests; here, that every place asks how Bluetooth is at that moment."""
    now = MODEL[MODEL.index("private var bluetoothProblem: SyncProblem? {"):]
    assert ".bluetooth(allowed: !PhoneLink.bluetoothNotAllowed, on: link?.bluetoothIsPoweredOn)" in now[:now.index("\n    }\n")]
    # The line that stands already: when the link says that Bluetooth came on, and when the app comes to the front.
    ready = MODEL[MODEL.index("made.onBluetoothReady = {"):]
    assert "RingSyncModel.shared.recheckBluetooth()" in ready[:ready.index("\n        }\n")]
    assert "        recheckBluetooth()" in _func("func appBecameActive()")
    recheck = _func("private func recheckBluetooth()")
    assert "let allowed = !PhoneLink.bluetoothNotAllowed, on = link?.bluetoothIsPoweredOn" in recheck
    assert "for problem in [SyncProblem.bluetoothOff, .bluetoothNotAllowed] where problem.isOver(allowed: allowed, on: on) {" in recheck
    assert "if choiceMessage == RingWording.text(for: problem) { choiceMessage = nil }" in recheck
    assert "if syncProblem == problem { syncProblem = nil }" in recheck
    # The line that a sync, a search or a tapped ring leaves at its end.
    assert "let problem = Self.problem(for: result)?.atTheEnd(bluetooth: bluetoothProblem)" in _func("private func finish(")
    assert "choiceMessage = RingWording.text(for: bluetoothProblem) ?? RingWording.searchStopped" in _func("private func showNotSearched()")
    assert "return RingWording.text(for: bluetooth) ?? notConnected" in _func("static func tryoutMessage(")
    # Nowhere else is either line written, and none of it starts a search or a sync.
    assert "syncProblem = .bluetooth" not in MODEL
    assert MODEL.count("choiceMessage = RingWording.bluetooth") == 1 == MODEL[MODEL.index('case "refused":'):].count("choiceMessage = RingWording.bluetooth")
    assert not re.search(r"findRing|runSync|syncNow|scanFor|connect\(", recheck)


def test_a_try_that_failed_stays_explained_and_says_nothing_about_the_chosen_ring():
    # Every sync clears `message`; the choice has its own line, cleared only by a new search or tap, by leaving the
    # setup's list, and, when it asked for Bluetooth, once that is allowed.
    assert MODEL.count("choiceMessage = nil") == 4
    assert "choiceMessage = nil" in _func("private func clearRingList()")
    assert "\n        message = nil" in MODEL[MODEL.index("private func runSync("):]
    assert "choiceMessage = Self.tryoutMessage(end, bluetooth: bluetoothProblem," in _func("func choose(_ candidate: RingCandidate")
    assert "ring.choiceMessage" in (APP / "RingSettingsSection.swift").read_text(encoding="utf-8")
    assert "if connectingTo != nil { return .unknown }" in _func("func nearbyRange()")
