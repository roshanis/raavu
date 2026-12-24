"""The Ring tab's About text must name everything the app can write to the ring.

The app sets the ring's clock once a day and can write the ring's logging settings (heart-rate
interval, blood oxygen, stress, HRV, skin temperature). An About text that says "the only thing it changes is its clock"
is wrong, and an outside review of 0.3.0 caught exactly that.
"""
from pathlib import Path

REPO = Path(__file__).resolve().parent.parent
APP = REPO / "ios" / "RingDiary" / "RingDiary"


def test_about_names_the_clock_and_the_logging_settings():
    # Since 0.6.0 the About words live in RingDiaryCore (SettingsLayout.about), shown by SettingsPage.
    assert "ForEach(SettingsLayout.about" in (APP / "SettingsPage.swift").read_text(encoding="utf-8")
    text = (REPO / "ios" / "RingDiaryCore" / "Sources" / "RingDiaryCore" / "SettingsLayout.swift").read_text(
        encoding="utf-8")
    assert "The only thing it changes on the ring" not in text
    line = next(l for l in text.splitlines() if "reads your ring over Bluetooth" in l)
    assert "its clock, after reading your data, usually once a day" in line
    assert "again if travel or daylight saving changes the local time" in line
    assert "logging settings" in line
    assert "heart rate" in line and "blood oxygen" in line and "stress" in line
    assert "HRV" in line and "skin temperature" in line


def test_ring_footer_allows_a_later_sync_to_restore_settings():
    text = (APP / "RingSettingsSection.swift").read_text(encoding="utf-8")
    assert "Steps-only syncs skip the clock and logging settings." in text
    assert "during that sync or a later one" in text
    assert "After reading the history, Raavu can send the ring the local time" in text
    assert "again if travel or daylight saving changes it" in text


def test_no_source_comment_claims_the_clock_is_the_only_write():
    for path in APP.glob("*.swift"):
        assert "only write is the ring's clock" not in path.read_text(encoding="utf-8"), path.name
