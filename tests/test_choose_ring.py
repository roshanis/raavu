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
    assert "RingTryout.run(nextPin, link: link, pins: trialPins)" in choose
    assert re.search(r"if end == \.reached \{\s+keep\(candidate, as: nextPin\)\s+\} else \{", choose)
    for word in ("pinStore.save", "defaults.", "ringName =", "resetDeviceSyncState", "saveLog", "trialPins.keep"):
        assert word not in choose, word
    # One place keeps a tried ring, and the link reads its ring only through the store that can hold a try.
    assert MODEL.count("trialPins.keep()") == 1
    assert MODEL.count("CoreBluetoothLink(pinStore: trialPins)") == 1 and MODEL.count("CoreBluetoothLink(pinStore:") == 1
    link = (ROOT / "ios/RingKit/Sources/RingSync/CoreBluetoothLink.swift").read_text(encoding="utf-8")
    assert "func choose(" not in link and link.count("pinStore.save(") == 1


def test_the_first_sync_starts_from_nothing_known_about_the_ring_before():
    keep = _func("private func keep(_ candidate: RingCandidate")
    assert keep.index("resetDeviceSyncState()") < keep.index("trialPins.keep()") < keep.index("runSync(userActive: true")
    assert "link?.cancelConnectionNow()" in keep
    # The ring's clock too: a ring chosen on a day the last one's clock was set gets its own.
    assert "PhoneRingStore.forgetClockSet()" in _func("private func resetDeviceSyncState()")
    forget = (APP / "PhoneRingStore.swift").read_text(encoding="utf-8")
    forget = forget[forget.index("static func forgetClockSet()"):][:300]
    assert "forKey: clockDayKey" in forget and "forKey: clockOffsetKey" in forget


def test_nothing_else_uses_the_link_while_a_ring_is_tried():
    choose = _func("func choose(_ candidate: RingCandidate")
    assert choose.index("isFinding = true") < choose.index("RingTryout.run(")
    assert "guard connectingTo == nil else { return }" in _func("func ringCameIntoRange()")
    assert "connectingTo == nil else { return }" in _func("private func refreshPairing()")
    assert "!isFinding" in _func("func forgetRing()").split("else")[0]
    ran_out = _func("private func tryoutTimeRanOut()")
    assert ran_out.index("link?.cancelConnectionNow()") < ran_out.index("endTryoutTime()")


def test_the_list_says_what_a_tap_changes_on_the_ring():
    section = (APP / "RingSettingsSection.swift").read_text(encoding="utf-8")
    assert "RingWording.tapYourRing" in section and "RingWording.connecting(to:" in section
