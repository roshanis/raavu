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
    # Checked against the night that is stored now, not the one the sheet was opened with.
    assert save.index("history.recordedNight(for: day).map(correction.isInside)") < save.index("try keep(times)")
    # A restore's nights are saved the same way, after the same two refusals.
    restore = store[store.index("func restoreSleepTimes("):]
    restore = restore[:restore.index("\n    }\n")]
    assert "syncing" in restore and "sleepTimesProblem != .notReadable" in restore and "try keep(times)" in restore
    assert "times.add(" in restore, "a night corrected on this phone stays"
    keep = store[store.index("private func keep(_ times: SleepTimes)"):]
    keep = keep[:keep.index("\n    }\n")]
    assert "keeping: damaged" in keep, "a damaged file is kept beside the new one"
    assert keep.index("times.write(to:") < keep.index("setSleepTimes(times)") < keep.index("dataChanged()")
    assert store.count("times.write(to:") == 1


def test_a_short_night_says_what_still_counts():
    """The length of a night under 3 hours is left out; its scores and readings stay in averages, and its
    readings in the report, which has no scores."""
    note = (CORE / "SleepTimesWording.swift").read_text()
    note = note[note.index("static let shortNight"):note.index("static let nothingToChoose")]
    assert "the length of a night" in note and "scores and overnight readings still count" in note
    scores = (ROOT / "docs/SCORES.md").read_text()
    assert "its length is in no average" in scores and "still count in the other averages. The report, which has no scores, keeps its overnight readings." in scores


def test_a_night_that_cannot_be_read_keeps_the_way_back():
    cards = (APP / "DashboardCards.swift").read_text()
    unreadable = cards[cards.index("case .unreadable = SleepStagesState.of(totals: night.totals)"):]
    unreadable = unreadable[:unreadable.index("} else if let night")]
    assert "if page.isCorrected { SleepTimesRow(" in unreadable


def test_the_docs_say_where_the_corrections_are():
    name = 'fileName = "sleep-times.json"'
    assert name in (KIT / "SleepTimes.swift").read_text()
    for doc in ("PRIVACY.md", "FAQ.md", "SCORES.md"):
        assert "sleep-times.json`" in (ROOT / "docs" / doc).read_text(), doc


def test_a_refused_save_offers_the_times_of_the_night_that_is_there_now():
    """A sync brought another night while the sheet was open: Save refused the old times, and refused them again."""
    save = (APP / "SleepTimesSheet.swift").read_text().split("private func save(")[1]
    assert "if failed, let now = await ring.sleepTimeChoices(day), now != choices {" in save
    assert "(choices, start, end) = (now, now.start, now.end)" in save


def test_the_sheet_looks_like_the_rest_of_the_app():
    """The app's own page and card colours, and a title that fits between Cancel and Save at the largest text size."""
    sheet = (APP / "SleepTimesSheet.swift").read_text()
    assert ".groupedPage()" in sheet and ".listRowBackground(Surface.card)" in sheet
    assert ".navigationTitle(SleepTimesWording.sheetTitle)" in sheet
    title = re.search(r'sheetTitle = "([^"]+)"', (CORE / "SleepTimesWording.swift").read_text())[1]
    assert len(title) <= 12
