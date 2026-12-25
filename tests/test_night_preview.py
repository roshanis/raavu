"""Before you go to bed (issue 85): the docs name the limits the code uses, and the page keeps and sends nothing."""
import re
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
CODE = (ROOT / "ios/RingDiaryCore/Sources/RingDiaryCore/NightPreview.swift").read_text()
SHEET = (ROOT / "ios/RingDiary/RingDiary/NightPreviewSheet.swift").read_text()


def _number(name):
    return int(re.search(rf"static let {name} = (\d+)", CODE)[1])


def test_the_docs_name_the_limits():
    text = (ROOT / "docs/SCORES.md").read_text().split("## Before you go to bed")[1].split("\n## ")[0]
    assert f"last {_number('historyDays')} days" in text
    assert f"needs {_number('minimumHistory')} nights with a Readiness score" in text
    assert f"at least {_number('minimumAlike')} nights" in text
    assert f"needs {_number('minimumNights')} of them that began within {_number('window')} minutes" in text
    assert f"in that list, {_number('checkedNights')} at most" in text
    assert f"until {_number('minimumNights')} of them can be checked" in text


def test_it_stores_and_sends_nothing():
    for word in ("UserDefaults", "URLSession", ".write(", "FileManager"):
        assert word not in CODE and word not in SHEET, word
    # Read only when its page opens, from days scored like every other page's.
    store = (ROOT / "ios/RingDiary/RingDiary/PhoneRingStore.swift").read_text()
    body = store[store.index("func previewNights("):]
    body = body[:body.index("\n    }\n")]
    assert "guard !syncing" in body and "basis: d.scores.readinessBasis" in body
    # A night of 90 minutes, or one cut to two hours, is no night to look back on.
    assert "ReportNight.validMinutes.contains(night.lengthMinutes)" in body


def test_the_page_counts_every_scored_night_before_it_waits():
    """"You have 3" was shown to someone with 30 scored nights: it counted only those scored like the newest one."""
    assert "scored = all.count" in SHEET and "if scored < NightPreview.minimumHistory" in SHEET
    assert "NightPreviewWording.learning(scored)" in SHEET
    assert ".groupedPage()" in SHEET and ".listRowBackground(Surface.card)" in SHEET


def test_the_check_stands_only_under_the_range_it_checks():
    """One check of every night at its own bedtime stood under each picked time, also where there was no range."""
    assert "if let record = preview?.record { Text(NightPreviewWording.record(record)) }" in SHEET


def test_a_listed_night_shows_the_evening_it_began():
    """The list showed the morning's date next to the evening's time, so every night read a day late."""
    assert "DashboardWording.shortDate(night.bedDay)" in SHEET and "shortDate(night.iso)" not in SHEET
    store = (ROOT / "ios/RingDiary/RingDiary/PhoneRingStore.swift").read_text()
    assert "bedDay: night.start.ringDay.iso, bedMinute: night.start.minuteOfDay" in store


def test_after_midnight_the_page_looks_at_the_night_that_is_starting():
    """Opened at 00:30 it took the night after the coming one, so a Sunday's night counted as one before a weekday."""
    today = (ROOT / "ios/RingDiary/RingDiary/TodayView.swift").read_text()
    evening = today[today.index("private func evening("):]
    evening = " ".join(evening[:evening.index("\n    }\n")].split())
    assert "TagComparison.tagDay(page: page.iso, today: DashboardDates.wallDay(now) ?? today, minuteOfDay: minute, " \
           "wakeMinute: ring.wakeMinute).day" in evening
    code = " ".join(today.split())
    assert "TonightCard(line: line, wakeMinute: ring.wakeMinute, evening: evening(page, today: today, minute: minute, now: now))" in code


def test_the_page_can_be_opened_with_the_same_order_all_day():
    """The fixed order has no Tonight card, so with that switch on nothing opened the page."""
    today = " ".join((ROOT / "ios/RingDiary/RingDiary/TodayView.swift").read_text().split())
    assert "evening: isToday && sameOrderAllDay ? evening(page, today: today, minute: minute, now: now) : nil)" in today
    cards = (ROOT / "ios/RingDiary/RingDiary/DashboardCards.swift").read_text()
    assert "if let evening { NightPreviewButton(evening: evening, bedMinute: bedtime.minute) }" in cards
    assert "NightPreviewButton(evening: evening, bedMinute: line.minute)" in \
        (ROOT / "ios/RingDiary/RingDiary/MomentCards.swift").read_text()
    # Its picture turns the switch on for that launch only, by the key the app reads.
    assert 'public static let sameOrderKey = "display.same-order-all-day"' in \
        (ROOT / "ios/RingDiaryCore/Sources/RingDiaryCore/TodayMoment.swift").read_text()
    shots = (ROOT / "tools/ios_screenshots.sh").read_text()
    assert 'DEMO_DB="$DATA/sample-late-night.db" shot "04d-same-order-night-$look" sleep-need ' \
           '-display.same-order-all-day YES' in shots
    # The line hides on an evening whose note says "earlier" unless last night began later, so that sample's night is late.
    assert '--db "$DATA/sample-late-night.db" --night-end 07:42' in shots
    assert '"$UDID" "$BUNDLE" "${@:3}" >/dev/null' in shots
