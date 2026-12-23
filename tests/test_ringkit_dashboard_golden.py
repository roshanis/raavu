"""RingKit's dashboard golden files match what the Mac's build_dashboard.build_data shows today:
ios/RingKit/Tests/RingKitTests/Golden/dashboard.json for the e2e.json database, and
battery_overview.json for the battery section of small databases with rows to the second, rows
without a level, sync runs and stored samples. Regenerate with tools/make_dashboard_golden.py after a
deliberate change to build_dashboard.py, store.py, scores.py or battery_stats.py (or to
tools/make_e2e_golden.py's synthetic syncs)."""
import json
import re
import sys
from datetime import datetime, time, timedelta
from pathlib import Path

import pytest

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "tools"))

import make_dashboard_golden  # noqa: E402


@pytest.mark.skipif(sys.version_info < (3, 12), reason="sum() of floats changed in Python 3.12")
def test_dashboard_golden_file_is_up_to_date():
    path = make_dashboard_golden.OUT
    assert path.exists(), f"missing {path}: run tools/make_dashboard_golden.py"
    assert path.read_text(encoding="utf-8") == make_dashboard_golden.make(), \
        "dashboard.json is out of date: run tools/make_dashboard_golden.py"


def test_dashboard_golden_file_holds_no_identifiers():
    text = make_dashboard_golden.OUT.read_text(encoding="utf-8")
    assert text.startswith('{"about":"Synthetic data only')
    assert not re.search(r"(?i)\b[0-9a-f]{2}(:[0-9a-f]{2}){5}\b", text)   # MAC address
    assert not re.search(r"R0\d_[0-9A-Fa-f]{4}", text)                      # ring name
    assert "/Users/" not in text and "@" not in text


def test_dashboard_golden_covers_the_edge_cases():
    pages = json.loads(make_dashboard_golden.OUT.read_text(encoding="utf-8"))["pages"]
    first, later, middle = pages
    # The first page has every day in full, with nights, steps and a baseline.
    assert len(first["days"]) == len(first["dates"]) >= 15
    assert any(d["sleep_window"] for d in first["days"])
    assert any(d["intraday"]["steps_hourly"] for d in first["days"])
    assert any(d["baseline"]["resting_hr"] is None for d in first["days"])       # calibrating at first
    assert any(d["baseline"]["resting_hr"] is not None for d in first["days"])
    # Two days later: today has no data and is still listed, empty.
    today = later["days"][-1]
    assert later["dates"][-1] == later["today"] and today["sleep_window"] is None
    assert today["intraday"]["steps_hourly"] is None and today["intraday"]["kcal"] is None
    # A page in the middle leaves out battery readings after its "now".
    assert all(t <= middle["now"] for t, _ in middle["battery"])
    assert len(middle["battery"]) < len(first["battery"])


# ---------------------------------------------------------------- battery_overview.json
OLD_PYTHON = pytest.mark.skipif(sys.version_info < (3, 12), reason="sum() of floats changed in Python 3.12")


@pytest.fixture(scope="module")
def pages():
    """Every case of battery_overview.json, worked out now by the Mac's own code."""
    return make_dashboard_golden.battery_pages()


def _stored_pages():
    return json.loads(make_dashboard_golden.BATTERY_OUT.read_text(encoding="utf-8"))["cases"]


def _carries_seconds(page):
    return any(len(ts) == 19 for ts, _, _, _ in page["battery_log"])


def _rows_in_window(page):
    """The page's battery_log rows from 00:00 `days_count` days before its day up to its "now", in the
    order the database gives them (time as stored, then source)."""
    now = datetime.fromisoformat(page["now"])
    since = datetime.combine(now.date() - timedelta(days=page["days_count"]), time())
    return [r for r in sorted(page["battery_log"], key=lambda r: (r[0], r[3]))
            if since <= datetime.fromisoformat(r[0]) <= now]


@OLD_PYTHON
def test_battery_overview_golden_file_is_up_to_date(pages):
    path = make_dashboard_golden.BATTERY_OUT
    assert path.exists(), f"missing {path}: run tools/make_dashboard_golden.py"
    assert path.read_text(encoding="utf-8") == make_dashboard_golden.make_battery(pages), \
        "battery_overview.json is out of date: run tools/make_dashboard_golden.py"


def test_battery_overview_golden_file_holds_no_identifiers():
    text = make_dashboard_golden.BATTERY_OUT.read_text(encoding="utf-8")
    assert text.startswith('{"about":"Synthetic data only')
    assert not re.search(r"(?i)\b[0-9a-f]{2}(:[0-9a-f]{2}){5}\b", text)   # MAC address
    assert not re.search(r"R0\d_[0-9A-Fa-f]{4}", text)                      # ring name
    assert "/Users/" not in text and "@" not in text


def test_check_mode_reports_each_stale_file(tmp_path):
    same, other, missing = tmp_path / "same.json", tmp_path / "other.json", tmp_path / "missing.json"
    same.write_text("a\n", encoding="utf-8")
    other.write_text("b\n", encoding="utf-8")
    assert make_dashboard_golden.stale([(same, "a\n")]) == []
    assert make_dashboard_golden.stale([(same, "a\n"), (other, "a\n"), (missing, "a\n")]) == [other, missing]


@OLD_PYTHON
def test_check_mode_covers_both_files(monkeypatch, capsys):
    """--check compares each of the two files with what would be written (the two "up to date" tests
    above work that out for real; here it is the text on disk, changed for one file at a time)."""
    tool = make_dashboard_golden
    on_disk = {path: path.read_text(encoding="utf-8") for path in (tool.OUT, tool.BATTERY_OUT)}
    for changed in (None, tool.OUT, tool.BATTERY_OUT):
        monkeypatch.setattr(tool, "golden_files",
                            lambda: [(path, text + (" " if path == changed else "")) for path, text in on_disk.items()])
        assert tool.main(["--check"]) == (0 if changed is None else 1)
        assert capsys.readouterr().out == ("" if changed is None else f"out of date: {changed}\n")


# What the page of each hand-made case must show, stated by hand. "chart" is the list of chart points,
# "label" the level label on both pages ("mac" and "phone" where they differ), "estimate" the % per hour
# of the time-left estimate with its hours left (None: no estimate), "warn" is "Charge soon", "rates"
# are the drain rates to the second and "nights" each listed night's (start level, end level, rate,
# reason).
D = "2026-04-14T"
NO_ESTIMATE = {"estimate": None, "warn": False}
BATTERY_OVERVIEW_EDGES = {
    "a reading 30 s into now's minute is left out":
        {"chart": [[D + "09:00", 80.0]], "label": "80%", "rates": [], **NO_ESTIMATE},
    "the first second of now's minute is kept":
        {"chart": [[D + "09:00", 80.0], [D + "12:00", 20.0]], "label": "20%", "estimate": (20.0, 1.0), "warn": True},
    "the same log a minute later: the reading at 12:00:30 counts":
        {"chart": [[D + "09:00", 80.0], [D + "12:00", 20.0]], "label": "20%", "rates": [[D + "10:30:15", 19.94]],
         "estimate": (19.94, 1.0), "warn": True},
    "a low reading 30 s into now's minute alone: nothing to show yet": {"chart": [], "label": "unknown", **NO_ESTIMATE},
    "two readings in one minute: the later second is the chart's point, though it is stored first":
        {"chart": [[D + "09:00", 78.0]], "label": "78%", "rates": [[D + "09:00:30", 180.0]]},
    "a sync reading and a later second in its minute: the later one is the chart's point":
        {"chart": [[D + "09:00", 77.0]], "label": "77%", "rates": [[D + "09:00:20", 270.0]]},
    # the chart and the label take the row stored last (79%); the estimate reads the first of the two (80% / 3.33)
    "the same instant written to the minute and to the second":
        {"chart": [[D + "06:00", 90.0], [D + "09:00", 79.0]], "label": "79%", "rates": [[D + "07:30:00", 3.33]],
         "estimate": (3.33, 24.0), "warn": False},
    "two sources in one minute: the later source name is the chart's point":
        {"chart": [[D + "09:00", 80.0]], "label": "80%", "rates": []},
    "a recovered row and a sync reading written to the same minute": {"chart": [[D + "09:00", 81.0]], "label": "81%"},
    "the last reading in the window has an unknown level: the label keeps the last known level":
        {"chart": [[D + "06:00", 70.0], [D + "08:00", 64.0]], "label": "64%", "rates": [[D + "07:00:00", 3.0]],
         **NO_ESTIMATE},
    "an unknown level to the second after the last known level in its minute":
        {"chart": [[D + "09:00", 70.0]], "label": "70%", **NO_ESTIMATE},
    "a low level, then an unknown level to the second: no warning": {"label": "20%", **NO_ESTIMATE},
    "the same low level without the later row: Charge soon": {"label": "20%", "estimate": None, "warn": True},
    "only an unknown level in the window: no chart point, and the stored samples are not used":
        {"chart": [], "label": "unknown", **NO_ESTIMATE},
    "a sync reading without a level after one with a level": {"chart": [[D + "08:00", 64.0]], "label": "64%", **NO_ESTIMATE},
    "an unknown level to the second between two known ones: no rate across it": {"label": "80%", "rates": [], **NO_ESTIMATE},
    "the same two known levels without the row between them: a rate":
        {"label": "80%", "rates": [[D + "07:30:00", 3.33]], "estimate": (3.33, 24.0), "warn": False},
    "a pair one second apart: 3600% an hour at its first second":
        {"chart": [[D + "09:00", 79.0], [D + "11:00", 70.0]], "rates": [[D + "09:00:00", 3600.0], [D + "10:00:01", 4.5]],
         **NO_ESTIMATE},
    "a midpoint on a half second drops it": {"rates": [[D + "09:30:07", 4.98]], **NO_ESTIMATE},
    "a midpoint half a second before a new minute stays in the old one":
        {"chart": [[D + "09:00", 90.0], [D + "09:59", 85.0]], "rates": [[D + "09:29:59", 5.0]]},
    "29 min 59 s after a charging reading with an unknown level: no rate":
        {"chart": [[D + "06:30", 99.0], [D + "09:30", 90.0]], "rates": [], **NO_ESTIMATE},
    "30 min 0 s after a charging reading with an unknown level: a rate":
        {"rates": [[D + "08:00:05", 3.0]], **NO_ESTIMATE},
    "a reading one second before the window is no chart point, and its drain still counts":
        {"chart": [["2026-04-11T06:00", 84.0]], "label": "84%", "rates": [["2026-04-11T02:59:59", 1.0]], "nights": []},
    "a reading on the window's first second, written to the second, is a chart point":
        {"chart": [["2026-04-11T00:00", 90.0], ["2026-04-11T06:00", 84.0]], "rates": [["2026-04-11T03:00:00", 1.0]],
         "nights": [(90, 84, 1.0, None)]},
    "a drain midpoint half a second before the window is left out": {"rates": [["2026-04-11T01:00:00", 4.5]]},
    "a drain midpoint on the window's first second is in": {"rates": [["2026-04-11T00:00:00", 60.0]]},
    "a drain midpoint one second before the window is left out": {"rates": []},
    "a drain midpoint exactly 48 hours before now counts for the estimate":
        {"rates": [["2026-04-12T12:00:00", 4.96], ["2026-04-13T07:30:15", 0.81], [D + "06:00:00", 0.62]],
         "estimate": (0.96, 46.9)},
    "a drain midpoint 48 hours and 1 second before now does not":
        {"rates": [["2026-04-12T11:59:59", 4.96], ["2026-04-13T07:30:14", 0.81], [D + "06:00:00", 0.62]],
         "estimate": (0.78, 57.7)},
    "a night whose start is 29 min 30 s after a charging reading: no rate":
        {"nights": [(99, 90, None, "after-charge")], "rates": []},
    "a night whose start is 30 min 0 s after a charging reading, both on second 30: a rate":
        {"nights": [(99, 59, 4.45, None)], "rates": [["2026-04-13T02:30:15", 4.45]], "estimate": (4.45, 13.3), "warn": False},
    "a night of 2 h 59 min 30 s: short": {"nights": [(90, 89, None, "short")]},
    "a night of exactly 3 hours, both readings on second 30: a rate": {"nights": [(90, 87, 1.0, None)]},
    "the later second of the evening's last minute is the night's start, though it is stored first":
        {"nights": [(91, 80, 1.22, None)], "chart": [["2026-04-12T22:00", 91.0], ["2026-04-13T07:00", 80.0]]},
    # the night ends with the first reading of the morning (80%); the chart's point of that minute is its last (81%)
    "the earlier second of the morning's first minute is the night's end, though it is stored last":
        {"nights": [(90, 80, 1.11, None)], "chart": [["2026-04-12T22:00", 90.0], ["2026-04-13T07:00", 81.0]], "label": "81%"},
    "a charging reading with an unknown level 20 s after the night's start: charging":
        {"nights": [(90, 81, None, "charging")]},
    "a night whose start is 30 s before the window is not listed": {"nights": [], "chart": [["2026-04-11T07:00", 82.0]]},
    "a night whose start is 30 s into the window is listed": {"nights": [(90, 82, 1.14, None)]},
    "a morning reading 30 s into now's minute: the night has no end yet":
        {"nights": [], "chart": [["2026-04-13T22:00", 90.0]], "label": "90%"},
    "the same log a minute later: the night is listed": {"nights": [(90, 82, 0.89, None)], "label": "82%"},
    "no battery log: the stored samples from the window's first minute to now are the chart":
        {"chart": [["2026-04-11T00:00", 74.0], ["2026-04-13T08:00", 71.0], [D + "12:00", 64.0]], "label": "unknown"},
    "a battery log only before the window: the stored samples are the chart":
        {"chart": [[D + "08:00", 64.0]], "label": "unknown"},
    "only a reading 30 s into now's minute: the stored samples are the chart":
        {"chart": [[D + "08:00", 64.0]], "label": "unknown"},
    "only an ok sync run after now: unknown on both pages": {"label": "unknown"},
    "only a failed run: unknown on both pages": {"label": "unknown"},
    "the latest ok sync run has no level: unknown on both pages, whatever an earlier run had": {"label": "unknown"},
    "a known level in the window wins over a later sync run": {"label": "64%"},
    "a known level, then an unknown one to the second, then a sync run: the known level": {"label": "64%"},
    "a known level of 3% in the window: very low on both pages": {"label": "very low", "estimate": None, "warn": True},
    "a one-day window: a reading one second before it and one on its first second":
        {"chart": [["2026-04-13T00:00", 69.0]], "label": "69%", "rates": [], **NO_ESTIMATE},
    "a thirty-day window reaches a recovered row of four weeks ago":
        {"chart": [["2026-03-17T08:15", 91.0], [D + "08:00", 55.0]], "rates": [["2026-03-31T08:07:51", 0.05]], **NO_ESTIMATE},
}
# Where the window holds no known level and a sync run went well before now, the two pages differ by
# choice: (the Mac's label, the Mac's level); the phone says "unknown" and has no level.
LABEL_FROM_THE_LAST_SYNC = {
    "no battery log, an ok sync run at 62%": ("62%", 62),
    "only an unknown level to the second in the window, an ok sync run at 58%": ("58%", 58),
    "known levels only before the window, the last of them 41%, an ok sync run at 47%": ("47%", 47),
    "only a reading 30 s into now's minute, an ok sync run at 62%": ("62%", 62),
    "a failed run after the ok run: the ok run's level": ("62%", 62),
    "a failed run with a level after the ok run: still the ok run's level": ("62%", 62),
    "an ok sync run in now's minute is used": ("59%", 59),
    "an ok sync run a minute after now is not used": ("62%", 62),
    "an ok sync run at 4%: very low on the Mac's page": ("very low", 4),
    "an ok sync run at 0%": ("very low", 0),
    "stored samples and an ok sync run: the chart from the samples, the label from the run": ("62%", 62),
}


def test_battery_overview_states_each_edge_by_hand(pages):
    by_name = {p["name"]: p for p in pages}
    hand_made = [c["name"] for c in make_dashboard_golden.BATTERY_CASES]
    assert set(BATTERY_OVERVIEW_EDGES) | set(LABEL_FROM_THE_LAST_SYNC) == set(hand_made)   # none without an answer
    for name, want in BATTERY_OVERVIEW_EDGES.items():
        page = by_name[name]
        assert not page["label_from_last_sync"], name
        assert page["battery_label"] == page["phone_label"] and page["last_battery"] == page["phone_last_battery"], name
        got = {"chart": page["battery"], "label": page["battery_label"], "warn": page["battery_proj"]["warn"],
               "rates": page["battery_rates_s"],
               "estimate": None if page["battery_proj"]["rate_pct_per_h"] is None
               else (page["battery_proj"]["rate_pct_per_h"], page["battery_proj"]["hours_left"]),
               "nights": [(n["start_pct"], n["end_pct"], n["rate"], n["reason"]) for n in page["nights"]]}
        for key, value in want.items():
            assert got[key] == value, (name, key)
        assert page["battery_rates"] == [[t[:16], r] for t, r in page["battery_rates_s"]], name   # the page drops the seconds


def test_a_label_from_the_last_sync_run_is_the_macs_alone(pages):
    """The window holds no known level and a sync run went well at or before now: the Mac's page shows
    that run's level, the phone says "unknown" and has no level. Both sides, stated by hand."""
    by_name = {p["name"]: p for p in pages}
    for name, (mac_label, mac_level) in LABEL_FROM_THE_LAST_SYNC.items():
        page = by_name[name]
        assert (page["battery_label"], page["last_battery"]) == (mac_label, mac_level), name          # the Mac's page
        assert (page["phone_label"], page["phone_last_battery"]) == ("unknown", None), name            # the phone
        assert page["label_from_last_sync"] is True, name
    # the same rule over every case, worked out here from the rows alone
    from_sync = 0
    for page in pages:
        known = [percent for _ts, percent, _c, _s in _rows_in_window(page) if percent is not None]
        ok_runs = sorted(r for r in page["sync_runs"] if r[1] == "ok" and r[0] <= page["now"])
        run_level = ok_runs[-1][2] if ok_runs else None
        want_mac, want_phone = (known[-1], known[-1]) if known else (run_level, None)
        assert (page["last_battery"], page["phone_last_battery"]) == (want_mac, want_phone), page["name"]
        assert page["label_from_last_sync"] is (not known and run_level is not None), page["name"]
        from_sync += page["label_from_last_sync"]
    assert from_sync == 26 and len(pages) == 182


def _page_by_the_minute(page):
    """The battery section of the same rows with every stamp cut to its minute: what a reader shows that
    drops the seconds. The rows keep their order inside a minute (the source column carries it)."""
    import store
    db = store.connect(":memory:")
    for k, (ts, percent, charging, _source) in enumerate(sorted(page["battery_log"], key=lambda r: (r[0], r[3]))):
        db.execute("INSERT INTO battery_log VALUES (?,?,?,?)",
                   (ts[:16], percent, None if charging is None else int(charging), f"row {k:03d}"))
    for ts, status, level in page["sync_runs"]:
        db.execute("INSERT INTO sync_runs (synced_at, battery, notes, status) VALUES (?,?,?,?)", (ts, level, "{}", status))
    db.executemany("INSERT INTO samples VALUES ('battery',?,?)", page["samples"])
    db.commit()
    try:
        return make_dashboard_golden.battery_section(db, datetime.fromisoformat(page["now"]), page["days_count"])
    finally:
        db.close()


@OLD_PYTHON
def test_battery_overview_cases_with_seconds_show_another_page_by_the_minute():
    """The cases whose rows carry seconds are there to catch a reader that drops them. Every hand-made one
    must show another page once its stamps are cut to the minute, except those named in
    BATTERY_SAME_BY_THE_MINUTE; of the seeded ones, a good part must."""
    hand_made = {c["name"] for c in make_dashboard_golden.BATTERY_CASES}
    same, other, seeded_other = set(), set(), 0
    for page in _stored_pages():
        if not _carries_seconds(page):
            continue
        by_minute = _page_by_the_minute(page)
        differs = any(by_minute[key] != page[key] for key in by_minute)
        if page["name"] in hand_made:
            (other if differs else same).add(page["name"])
        else:
            seeded_other += differs
    assert same == make_dashboard_golden.BATTERY_SAME_BY_THE_MINUTE
    assert len(other) >= 27 and seeded_other >= 40, (len(other), seeded_other)


def test_battery_overview_golden_covers_what_the_e2e_database_cannot():
    stored = _stored_pages()
    rows = [r for p in stored for r in p["battery_log"]]
    # rows to the second, rows without a level, and recovered rows that are both (they reach a phone in a backup)
    assert sum(len(ts) == 19 for ts, _, _, _ in rows) >= 400
    assert sum(percent is None for _, percent, _, _ in rows) >= 90
    assert sum(len(ts) == 19 and percent is None and source == "log-backfill" for ts, percent, _, source in rows) >= 70
    assert {source for _, _, _, source in rows} == {"log-backfill", "sync", "sync-start", "sync-end"}
    assert all(len(ts) == 16 for ts, _, _, source in rows if source != "log-backfill")   # only recovered rows keep seconds
    # each kind of answer is there more than once
    assert sum(bool(p["battery_rates_s"]) for p in stored) >= 50
    assert sum(any(t[17:] != "00" for t, _ in p["battery_rates_s"]) for p in stored) >= 40
    assert sum(p["battery_proj"]["rate_pct_per_h"] is not None for p in stored) >= 35
    assert sum(p["battery_proj"]["warn"] for p in stored) >= 30
    assert {n["reason"] for p in stored for n in p["nights"]} == {None, "charging", "rose", "after-charge", "low", "short"}
    assert sum(bool(p["battery"]) and not _rows_in_window(p) for p in stored) >= 10      # the chart from stored samples
    assert sum(bool(p["samples"]) and bool(_rows_in_window(p)) for p in stored) >= 30     # samples that are not used
    assert {p["phone_label"] for p in stored} >= {"unknown", "very low", "64%"}
    # the e2e database, by contrast: whole minutes and known levels only
    e2e = json.loads(make_dashboard_golden.make_e2e_golden.OUT.read_text(encoding="utf-8"))
    assert all(len(ts) == 16 and percent is not None for ts, percent, _, _ in e2e["battery_log"])
