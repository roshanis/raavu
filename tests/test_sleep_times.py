"""Corrected sleep times (issue 76): they sit on top of the ring's night, which is never rewritten."""
import re
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
APP = ROOT / "ios" / "RingDiary" / "RingDiary"
KIT = ROOT / "ios" / "RingKit" / "Sources" / "RingKit"
CORE = ROOT / "ios" / "RingDiaryCore" / "Sources" / "RingDiaryCore"


def test_every_read_of_a_night_goes_through_the_correction():
    history = (KIT / "RingHistory.swift").read_text()
    # The raw night is converted nowhere else, and only `recordedNight` hands it out.
    for line in history.splitlines():
        if "RingHistory.night(" in line or "Self.night(" in line:
            assert "sleepTimes.applied(" in line, line
    assert history.count("database.sleepForDay(") == 4 and history.count("database.sleepSessions(") == 3
    # The app asks the history, never the database, for a night.
    for path in APP.glob("*.swift"):
        text = path.read_text()
        assert "database.sleepForDay(" not in text and "database.sleepSessions(" not in text, path.name


def test_a_correction_never_changes_what_the_ring_is_asked():
    """The end of last night decides whether a sync reads the night again: the ring's own end, never the corrected one."""
    store = (APP / "PhoneRingStore.swift").read_text()
    stored = store[store.index("private func storedNight("):]
    stored = stored[:stored.index("\n    }\n")]
    assert "store.recordedNight(for: today)" in stored and "sleepRecord" not in stored
    assert store.count("NightOnPhone.ended(") == 1 and store.count("try storedNight(for: today, in: store)") == 2
    # And a score that moved with a correction, also of an earlier night, isn't called a newer sync.
    assert "page.corrections = store.correctionStamp(for: day)" in store
    assert "correction: page.corrections" in (APP / "DashboardModel.swift").read_text()


def test_a_correction_writes_only_its_own_file():
    for path in (KIT / "SleepTimes.swift", APP / "SleepTimesSheet.swift"):
        text = path.read_text()
        assert not any(word in text for word in ("INSERT", "UPDATE ", "DELETE", "upsertSleep", "execute(")), path.name
    store = (APP / "PhoneRingStore.swift").read_text()
    save = store[store.index("func correctSleep("):]
    save = save[:save.index("\n    }\n")]
    # Refused during a sync and over a file that can't be read, and on the disk before it is shown.
    assert "guard !syncing" in save and "guard sleepTimesProblem != .notReadable" in save
    assert "keeping: damaged" in save, "a damaged file is kept beside the new one"
    assert save.index("times.write(to:") < save.index("setSleepTimes(times)") < save.index("dataChanged()")


def test_the_docs_say_where_the_corrections_are():
    name = 'fileName = "sleep-times.json"'
    assert name in (KIT / "SleepTimes.swift").read_text()
    for doc in ("PRIVACY.md", "FAQ.md", "SCORES.md"):
        assert "sleep-times.json`" in (ROOT / "docs" / doc).read_text(), doc


def test_the_sheet_looks_like_the_rest_of_the_app():
    """The app's own page and card colours, and a title that fits between Cancel and Save at the largest text size."""
    sheet = (APP / "SleepTimesSheet.swift").read_text()
    assert ".groupedPage()" in sheet and ".listRowBackground(Surface.card)" in sheet
    assert ".navigationTitle(SleepTimesWording.sheetTitle)" in sheet
    title = re.search(r'sheetTitle = "([^"]+)"', (CORE / "SleepTimesWording.swift").read_text())[1]
    assert len(title) <= 12
