"""Write the synthetic golden files for the phone's dashboard: what the Mac's dashboard shows.

    .venv/bin/python tools/make_dashboard_golden.py            # writes the files
    .venv/bin/python tools/make_dashboard_golden.py --check    # exit 1 if a file would change

Synthetic data only. Two files: dashboard.json (three pages of one database) and
battery_overview.json (the battery section of many small databases, see further down).

dashboard.json: the database is the one tools/make_e2e_golden.py builds (a made-up fortnight
of morning syncs, stored and decoded with store.add_raw and ingest.ingest); its reply batches and
battery readings are in Tests/RingKitTests/Golden/e2e.json, which the Swift test replays.

The expected values are build_dashboard.build_data for three pages of that database: the last day
at noon, two days after it (today has no data and must still be listed) and a day in the middle
(battery readings after "now" must be left out). For each page: the list of days, and for each day
(on the first page; today only on the others) its scores with contributors, Readiness's normal-range
status (state, method and night counts) and status lines, insights, baseline, stage totals, sleep
window and intraday series
(_intraday); and the battery section (levels, label, projection, drain rates). The Mac's link
hours are not part of it: the phone has no link logger.

The Swift test (Tests/RingKitTests/DashboardGoldenTests.swift) reads the same pages through
RingHistory.dashboardDays, intraday and batteryOverview and compares every value.

battery_overview.json: the e2e database holds one battery reading per sync, each on a whole minute
and with a known level. This file holds what that database cannot show. Each case is a small
database written with store.py's own functions: battery_log rows to the second (source
"log-backfill", store.backfill_battery_from_logs: rows recovered from early logs, which reach a phone
only inside a Mac backup), rows without a level, sync runs and stored "battery" samples. For each
case the file holds the rows as stored and build_data's battery section: battery, battery_label,
last_battery, battery_proj and battery_rates, plus three things the page does not show:

- battery_rates_s: the same drain rates with their midpoints to the second (the page drops the
  seconds; the phone keeps them);
- nights: battery_stats.nights of the readings up to "now" whose start is in the window (the phone's
  Nights list; the Mac's page has none);
- phone_label and phone_last_battery: the level label of the last known level in the window, and
  nothing else. This is the one place where the two pages differ by choice. When the window holds no
  known level, the Mac's page goes on to the level of the latest ok sync run (battery_label and
  last_battery say so), and the phone says "unknown". label_from_last_sync is true for exactly those
  cases.

The hand-made cases name the edge they hold; the rest come from a seeded generator. The Swift test
(Tests/RingKitTests/BatteryOverviewGoldenTests.swift) writes each case's rows into a phone database,
directly and by importing them from a backup file, reads RingHistory.batteryOverview and compares
every value.

Run with Python 3.12 or later (sum() of floats changed in 3.12, as for the other goldens).
"""
import argparse
import json
import random
import sys
import tempfile
from datetime import date, datetime, time, timedelta
from pathlib import Path

REPO = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(REPO / "reference"))
sys.path.insert(0, str(REPO / "tools"))

import battery_stats  # noqa: E402
import build_dashboard  # noqa: E402
import make_e2e_golden  # noqa: E402
import store  # noqa: E402

OUT = REPO / "ios" / "RingKit" / "Tests" / "RingKitTests" / "Golden" / "dashboard.json"
ABOUT = ("Synthetic data only, made by tools/make_dashboard_golden.py from the e2e.json database. "
         "Nothing here comes from a real ring or person.")
DAYS = 30
TODAY = make_e2e_golden.TODAY
PAGES = [  # (today, now)
    (TODAY, datetime.combine(TODAY, time(12))),
    (TODAY + timedelta(days=2), datetime.combine(TODAY + timedelta(days=2), time(9))),
    (TODAY - timedelta(days=6), datetime.combine(TODAY - timedelta(days=6), time(7, 45))),
]


def score(s: dict) -> dict:
    out = {"score": s["score"], "parts": [[k, v] for k, v in s["parts"].items()]}
    for k in ("calibrating", "nights"):
        if k in s:
            out[k] = s[k]
    return out


RANGE_KINDS = ("hrv", "resting_hr")
RANGE_FIELDS = ("state", "method", "recent_nights", "baseline_nights")


def ranges(r: dict) -> dict:
    """Readiness's normal-range status per kind: the state, method and night counts. The numbers are
    left out (this fortnight never reaches a range; they are compared in RingScores' goldens), and
    the status line, which shows them, is in range_text."""
    return {k: {f: r["ranges"][k][f] for f in RANGE_FIELDS} for k in RANGE_KINDS}


def day(d: dict) -> dict:
    i = d["intraday"]
    return {
        "date": d["date"],
        "sleep": score(d["sleep"]), "readiness": {**score(d["readiness"]), "ranges": ranges(d["readiness"])},
        "activity": score(d["activity"]),
        "range_text": {k: d["range_text"][k] for k in RANGE_KINDS},
        "insights": {k: d["insights"][k] for k in ("sleep", "readiness", "activity")},
        "baseline": {k: d["baseline"][k] for k in build_dashboard.BASELINE_KEYS},
        "stage_totals": [[k, v] for k, v in d["stage_totals"].items()],
        "sleep_window": d["sleep_window"],
        "intraday": {k: i[k] for k in ("hr", "hrv", "spo2", "stress", "temp", "steps_hourly", "kcal")},
    }


def page(db, today, now, full: bool) -> dict:
    """One page. Every day in full on the first page; on the others the dates, and today in full."""
    data = build_dashboard.build_data(db, today, days=DAYS, link_csv=False, now=now)
    days = data["days"]
    return {
        "today": today.isoformat(), "now": now.isoformat(timespec="minutes"), "days_count": DAYS,
        "dates": [d["date"] for d in days],
        "days": [day(d) for d in (days if full else days[-1:])],
        "battery": data["battery"], "battery_label": data["battery_label"],
        "last_battery": data["last_battery"], "battery_proj": data["battery_proj"],
        "battery_rates": data["battery_rates"],
    }


def make() -> str:
    with tempfile.TemporaryDirectory() as tmp:
        db, _batches, _battery, _syncs = make_e2e_golden.build(Path(tmp) / "e2e.db")
        pages = [page(db, today, now, full=k == 0) for k, (today, now) in enumerate(PAGES)]
        db.close()
    return json.dumps({"about": ABOUT, "pages": pages}, separators=(",", ":"), default=str) + "\n"


# ---------------------------------------------------------------- battery_overview.json

BATTERY_OUT = OUT.with_name("battery_overview.json")
BATTERY_ABOUT = ("Synthetic data only, made by tools/make_dashboard_golden.py from made-up battery logs. "
                 "Nothing here comes from a real ring or person.")
LOG = "log-backfill"   # store.backfill_battery_from_logs: the only rows that keep their seconds
BATTERY_SEED = 20261121
BATTERY_SEEDED_CASES = 120


def battery_case(name, now, rows=(), runs=(), samples=(), days=3) -> dict:
    """One small database and its page. `rows` are battery_log rows (time as stored, level or None,
    charging or None, source) in the order they are written; `runs` are sync runs (minute, status,
    level or None); `samples` are stored "battery" samples (minute, level), as databases from before
    the battery log hold them. The page is the one for the day of `now`, `days` days back."""
    return {"name": name, "now": now, "days": days, "rows": list(rows), "runs": list(runs), "samples": list(samples)}


N = "2026-04-14T12:00"   # "now" of most cases: with 3 days the window starts at 2026-04-11T00:00
BATTERY_CASES = [
    # "Not after now" goes by the second: a reading later in now's own minute has not happened yet.
    battery_case("a reading 30 s into now's minute is left out", N,
                 [("2026-04-14T09:00", 80, False, "sync-start"), ("2026-04-14T12:00:30", 20, False, LOG)]),
    battery_case("the first second of now's minute is kept", N,
                 [("2026-04-14T09:00", 80, False, "sync-start"), ("2026-04-14T12:00:00", 20, False, LOG)]),
    battery_case("the same log a minute later: the reading at 12:00:30 counts", "2026-04-14T12:01",
                 [("2026-04-14T09:00", 80, False, "sync-start"), ("2026-04-14T12:00:30", 20, False, LOG)]),
    battery_case("a low reading 30 s into now's minute alone: nothing to show yet", N,
                 [("2026-04-14T12:00:30", 9, False, LOG)]),
    # One chart point per minute: the last reading of the minute in (time as stored, source) order.
    battery_case("two readings in one minute: the later second is the chart's point, though it is stored first", N,
                 [("2026-04-14T09:00:50", 78, False, LOG), ("2026-04-14T09:00:10", 80, False, LOG)]),
    battery_case("a sync reading and a later second in its minute: the later one is the chart's point", N,
                 [("2026-04-14T09:00", 80, False, "sync-start"), ("2026-04-14T09:00:40", 77, False, LOG)]),
    battery_case("the same instant written to the minute and to the second", N,
                 [("2026-04-14T06:00", 90, False, "sync-end"), ("2026-04-14T09:00:00", 79, False, LOG),
                  ("2026-04-14T09:00", 80, False, "sync-start")]),
    battery_case("two sources in one minute: the later source name is the chart's point", N,
                 [("2026-04-14T09:00", 80, False, "sync-start"), ("2026-04-14T09:00", 79, False, "sync-end")]),
    battery_case("a recovered row and a sync reading written to the same minute", N,
                 [("2026-04-14T09:00", 81, False, "sync-start"), ("2026-04-14T09:00", 80, False, LOG)]),
    # Unknown levels: the label keeps the last known level; the estimate reads the latest reading.
    battery_case("the last reading in the window has an unknown level: the label keeps the last known level", N,
                 [("2026-04-14T06:00", 70, False, "sync-start"), ("2026-04-14T08:00", 64, False, "sync-end"),
                  ("2026-04-14T10:00:30", None, False, LOG)]),
    battery_case("an unknown level to the second after the last known level in its minute", N,
                 [("2026-04-14T09:00", 70, False, "sync-start"), ("2026-04-14T09:00:45", None, None, LOG)]),
    battery_case("a low level, then an unknown level to the second: no warning", N,
                 [("2026-04-14T08:00", 20, False, "sync-start"), ("2026-04-14T10:00:30", None, False, LOG)]),
    battery_case("the same low level without the later row: Charge soon", N,
                 [("2026-04-14T08:00", 20, False, "sync-start")]),
    battery_case("only an unknown level in the window: no chart point, and the stored samples are not used", N,
                 [("2026-04-14T09:00:15", None, False, LOG)], samples=[("2026-04-14T08:00", 66.0)]),
    battery_case("a sync reading without a level after one with a level", N,
                 [("2026-04-14T08:00", 64, False, "sync-start"), ("2026-04-14T10:00", None, None, "sync-end")]),
    battery_case("an unknown level to the second between two known ones: no rate across it", N,
                 [("2026-04-14T06:00", 90, False, "sync-start"), ("2026-04-14T07:30:30", None, False, LOG),
                  ("2026-04-14T09:00", 80, False, "sync-end")]),
    battery_case("the same two known levels without the row between them: a rate", N,
                 [("2026-04-14T06:00", 90, False, "sync-start"), ("2026-04-14T09:00", 80, False, "sync-end")]),
    # Drain rates: lengths and midpoints to the second, the 30 minutes after a charge to the second.
    battery_case("a pair one second apart: 3600% an hour at its first second", N,
                 [("2026-04-14T09:00:00", 80, False, LOG), ("2026-04-14T09:00:01", 79, False, LOG),
                  ("2026-04-14T11:00:01", 70, False, LOG)]),
    battery_case("a midpoint on a half second drops it", N,
                 [("2026-04-14T09:00", 90, False, "sync-start"), ("2026-04-14T10:00:15", 85, False, LOG)]),
    battery_case("a midpoint half a second before a new minute stays in the old one", N,
                 [("2026-04-14T09:00", 90, False, "sync-start"), ("2026-04-14T09:59:59", 85, False, LOG)]),
    battery_case("29 min 59 s after a charging reading with an unknown level: no rate", N,
                 [("2026-04-14T06:00:10", None, True, LOG), ("2026-04-14T06:30:09", 99, False, LOG),
                  ("2026-04-14T09:30", 90, False, "sync-start")]),
    battery_case("30 min 0 s after a charging reading with an unknown level: a rate", N,
                 [("2026-04-14T06:00:10", None, True, LOG), ("2026-04-14T06:30:10", 99, False, LOG),
                  ("2026-04-14T09:30", 90, False, "sync-start")]),
    # The window starts with its first second, for chart points and for drain midpoints.
    battery_case("a reading one second before the window is no chart point, and its drain still counts", N,
                 [("2026-04-10T23:59:59", 90, False, LOG), ("2026-04-11T06:00", 84, False, "sync-start")]),
    battery_case("a reading on the window's first second, written to the second, is a chart point", N,
                 [("2026-04-11T00:00:00", 90, False, LOG), ("2026-04-11T06:00", 84, False, "sync-start")]),
    battery_case("a drain midpoint half a second before the window is left out", N,
                 [("2026-04-10T23:59:59", 80, False, LOG), ("2026-04-11T00:00:00", 79, False, LOG),
                  ("2026-04-11T02:00:00", 70, False, LOG)]),
    battery_case("a drain midpoint on the window's first second is in", N,
                 [("2026-04-10T23:59:30", 80, False, LOG), ("2026-04-11T00:00:30", 79, False, LOG)]),
    battery_case("a drain midpoint one second before the window is left out", N,
                 [("2026-04-10T23:59:29", 80, False, LOG), ("2026-04-11T00:00:29", 79, False, LOG)]),
    # The 48 hours of the estimate reach back from now to the second.
    battery_case("a drain midpoint exactly 48 hours before now counts for the estimate", N,
                 [("2026-04-12T10:59:30", 90, False, LOG), ("2026-04-12T13:00:30", 80, False, LOG),
                  ("2026-04-14T02:00", 50, False, "sync-start"), ("2026-04-14T10:00", 45, False, "sync-end")]),
    battery_case("a drain midpoint 48 hours and 1 second before now does not", N,
                 [("2026-04-12T10:59:30", 90, False, LOG), ("2026-04-12T13:00:28", 80, False, LOG),
                  ("2026-04-14T02:00", 50, False, "sync-start"), ("2026-04-14T10:00", 45, False, "sync-end")]),
    # Nights (the phone's list): lengths and order to the second, the side and the window by the minute.
    battery_case("a night whose start is 29 min 30 s after a charging reading: no rate", N,
                 [("2026-04-12T21:30:30", 100, True, LOG), ("2026-04-12T22:00", 99, False, "sync-end"),
                  ("2026-04-13T07:00", 90, False, "sync-start")]),
    battery_case("a night whose start is 30 min 0 s after a charging reading, both on second 30: a rate", N,
                 [("2026-04-12T21:30:30", 100, True, LOG), ("2026-04-12T22:00:30", 99, False, LOG),
                  ("2026-04-13T07:00", 59, False, "sync-start")]),
    battery_case("a night of 2 h 59 min 30 s: short", N,
                 [("2026-04-13T01:00:30", 90, False, LOG), ("2026-04-13T04:00", 89, False, "sync-start")]),
    battery_case("a night of exactly 3 hours, both readings on second 30: a rate", N,
                 [("2026-04-13T01:00:30", 90, False, LOG), ("2026-04-13T04:00:30", 87, False, LOG)]),
    battery_case("the later second of the evening's last minute is the night's start, though it is stored first", N,
                 [("2026-04-12T22:00:40", 91, False, LOG), ("2026-04-12T22:00:10", 90, False, LOG),
                  ("2026-04-13T07:00", 80, False, "sync-start")]),
    battery_case("the earlier second of the morning's first minute is the night's end, though it is stored last", N,
                 [("2026-04-12T22:00", 90, False, "sync-end"), ("2026-04-13T07:00:50", 81, False, LOG),
                  ("2026-04-13T07:00:20", 80, False, LOG)]),
    battery_case("a charging reading with an unknown level 20 s after the night's start: charging", N,
                 [("2026-04-12T22:00", 90, False, "sync-end"), ("2026-04-12T22:00:20", None, True, LOG),
                  ("2026-04-13T07:00", 81, False, "sync-start")]),
    battery_case("a night whose start is 30 s before the window is not listed", N,
                 [("2026-04-10T23:59:30", 90, False, LOG), ("2026-04-11T07:00", 82, False, "sync-start")]),
    battery_case("a night whose start is 30 s into the window is listed", N,
                 [("2026-04-11T00:00:30", 90, False, LOG), ("2026-04-11T07:00", 82, False, "sync-start")]),
    battery_case("a morning reading 30 s into now's minute: the night has no end yet", "2026-04-14T07:00",
                 [("2026-04-13T22:00", 90, False, "sync-end"), ("2026-04-14T07:00:30", 82, False, LOG)]),
    battery_case("the same log a minute later: the night is listed", "2026-04-14T07:01",
                 [("2026-04-13T22:00", 90, False, "sync-end"), ("2026-04-14T07:00:30", 82, False, LOG)]),
    # Databases from before the battery log: the stored samples are the chart when no reading is in the window.
    battery_case("no battery log: the stored samples from the window's first minute to now are the chart", N,
                 samples=[("2026-04-10T23:59", 75.0), ("2026-04-11T00:00", 74.0), ("2026-04-13T08:00", 71.0),
                          ("2026-04-14T12:00", 64.0), ("2026-04-14T12:01", 63.0)]),
    battery_case("a battery log only before the window: the stored samples are the chart", N,
                 [("2026-04-10T23:59:59", 88, False, LOG)], samples=[("2026-04-14T08:00", 64.0)]),
    battery_case("only a reading 30 s into now's minute: the stored samples are the chart", N,
                 [("2026-04-14T12:00:30", 50, False, LOG)], samples=[("2026-04-14T08:00", 64.0)]),
    # The label when the window holds no known level. The Mac's page goes on to the latest ok sync run
    # at or before now; the phone says "unknown" (see the docstring).
    battery_case("no battery log, an ok sync run at 62%", N, runs=[("2026-04-14T08:00", "ok", 62)]),
    battery_case("only an unknown level to the second in the window, an ok sync run at 58%", N,
                 [("2026-04-14T09:00:15", None, False, LOG)], runs=[("2026-04-14T08:00", "ok", 58)]),
    battery_case("known levels only before the window, the last of them 41%, an ok sync run at 47%", N,
                 [("2026-04-09T08:00", 47, False, "sync-start"), ("2026-04-10T20:00:30", 41, False, LOG)],
                 runs=[("2026-04-09T08:00", "ok", 47)]),
    battery_case("only a reading 30 s into now's minute, an ok sync run at 62%", N,
                 [("2026-04-14T12:00:30", 20, False, LOG)], runs=[("2026-04-14T11:00", "ok", 62)]),
    battery_case("a failed run after the ok run: the ok run's level", N,
                 runs=[("2026-04-14T08:00", "ok", 62), ("2026-04-14T09:00", "failed", None)]),
    battery_case("a failed run with a level after the ok run: still the ok run's level", N,
                 runs=[("2026-04-14T08:00", "ok", 62), ("2026-04-14T09:00", "failed", 30)]),
    battery_case("an ok sync run in now's minute is used", N,
                 runs=[("2026-04-14T08:00", "ok", 62), ("2026-04-14T12:00", "ok", 59)]),
    battery_case("an ok sync run a minute after now is not used", N,
                 runs=[("2026-04-14T08:00", "ok", 62), ("2026-04-14T12:01", "ok", 55)]),
    battery_case("an ok sync run at 4%: very low on the Mac's page", N, runs=[("2026-04-14T08:00", "ok", 4)]),
    battery_case("an ok sync run at 0%", N, runs=[("2026-04-14T08:00", "ok", 0)]),
    battery_case("stored samples and an ok sync run: the chart from the samples, the label from the run", N,
                 runs=[("2026-04-14T08:00", "ok", 62)], samples=[("2026-04-14T08:00", 64.0)]),
    # ... and where both pages say the same.
    battery_case("only an ok sync run after now: unknown on both pages", N, runs=[("2026-04-14T12:01", "ok", 55)]),
    battery_case("only a failed run: unknown on both pages", N, runs=[("2026-04-14T08:00", "failed", 62)]),
    battery_case("the latest ok sync run has no level: unknown on both pages, whatever an earlier run had", N,
                 runs=[("2026-04-14T07:00", "ok", 70), ("2026-04-14T08:00", "ok", None)]),
    battery_case("a known level in the window wins over a later sync run", N,
                 [("2026-04-14T09:00", 64, False, "sync-start")], runs=[("2026-04-14T10:00", "ok", 61)]),
    battery_case("a known level, then an unknown one to the second, then a sync run: the known level", N,
                 [("2026-04-14T09:00", 64, False, "sync-start"), ("2026-04-14T09:30:30", None, False, LOG)],
                 runs=[("2026-04-14T10:00", "ok", 61)]),
    battery_case("a known level of 3% in the window: very low on both pages", N,
                 [("2026-04-14T09:00:30", 3, False, LOG)], runs=[("2026-04-14T08:00", "ok", 62)]),
    # Other window lengths.
    battery_case("a one-day window: a reading one second before it and one on its first second", N,
                 [("2026-04-12T23:59:59", 70, False, LOG), ("2026-04-13T00:00:00", 69, False, LOG)], days=1),
    battery_case("a thirty-day window reaches a recovered row of four weeks ago", N,
                 [("2026-03-17T08:15:42", 91, False, LOG), ("2026-04-14T08:00", 55, False, "sync-start")], days=30),
]


# The hand-made cases above whose rows carry seconds and whose page stays the same when every stamp is
# cut to its minute (the order of the rows kept): each holds an edge from its far side, a row without
# a level, or an order that the database fixes anyway. Every other hand-made case with seconds must
# change then (tests/test_ringkit_dashboard_golden.py), so it fails for a reader that drops the seconds.
BATTERY_SAME_BY_THE_MINUTE = {
    "a one-day window: a reading one second before it and one on its first second",
    "the first second of now's minute is kept",
    "the same instant written to the minute and to the second",
    "the last reading in the window has an unknown level: the label keeps the last known level",
    "an unknown level to the second after the last known level in its minute",
    "a low level, then an unknown level to the second: no warning",
    "only an unknown level in the window: no chart point, and the stored samples are not used",
    "an unknown level to the second between two known ones: no rate across it",
    "a reading on the window's first second, written to the second, is a chart point",
    "a drain midpoint half a second before the window is left out",
    "a drain midpoint one second before the window is left out",
    "a charging reading with an unknown level 20 s after the night's start: charging",
    "a battery log only before the window: the stored samples are the chart",
    "only an unknown level to the second in the window, an ok sync run at 58%",
    "known levels only before the window, the last of them 41%, an ok sync run at 47%",
    "a known level, then an unknown one to the second, then a sync run: the known level",
    "a known level of 3% in the window: very low on both pages",
}


def seeded_battery_cases(seed: int = BATTERY_SEED, count: int = BATTERY_SEEDED_CASES) -> list:
    """`count` made-up logs: rows within a minute and a half of each edge (now, the start of the window,
    48 hours back, the sides of a night), rows 30 minutes or 3 hours after another give or take 2 s,
    rows in the minute of another, levels and charging flags that are unknown, sync runs and samples."""
    rng = random.Random(seed)

    def pick(xs):
        return xs[rng.randrange(len(xs))]

    cases = []
    for k in range(count):
        day = date(2026, 5, 4) + timedelta(days=rng.randrange(0, 240))
        now = datetime.combine(day, time(rng.randrange(0, 24), rng.randrange(0, 60)))
        days = 1 + rng.randrange(0, 3)
        since = datetime.combine(day - timedelta(days=days), time())
        edges = [now, now, since, now - timedelta(hours=48)]
        edges += [datetime.combine(day - timedelta(days=d), time(h)) for d in range(days + 1) for h in (4, 12, 18)]
        span = int((now - since).total_seconds()) + 14 * 3600
        rows, keys = [], set()
        for _ in range(pick([0, 0, 1, 1, 2, 3, 5, 7, 9, 12])):
            kind = rng.randrange(10)
            if kind < 4:                 # within 90 s of an edge
                t = pick(edges) + timedelta(seconds=rng.randrange(-90, 91))
            elif kind < 6 and rows:      # tied to an earlier row
                base = datetime.fromisoformat(pick(rows)[0])
                tied = rng.randrange(3)
                if tied == 0:
                    t = base + timedelta(seconds=1800 + rng.randrange(-2, 3))
                elif tied == 1:
                    t = base + timedelta(seconds=10800 + rng.randrange(-2, 3))
                else:
                    t = base.replace(second=rng.randrange(60))
            else:                        # anywhere from 12 hours before the window to 2 hours after now
                t = since - timedelta(hours=12) + timedelta(seconds=rng.randrange(span))
            percent = None if rng.randrange(6) == 0 else rng.randrange(101)
            charging = pick([True, False, False, False, None])
            if rng.randrange(4) == 0:    # a reading taken at a sync: on the minute
                ts, source = t.isoformat(timespec="minutes"), pick(["sync-start", "sync-end", "sync"])
            elif t.second == 0 and rng.randrange(2) == 0:
                ts, source = t.isoformat(timespec="minutes"), LOG
            else:
                ts, source = t.isoformat(timespec="seconds"), LOG
            if (ts, source) not in keys:
                keys.add((ts, source))
                rows.append((ts, percent, charging, source))
        runs, minutes = [], set()
        for _ in range(pick([0, 0, 1, 1, 2, 3])):
            offset = pick([0, -1, 1, -rng.randrange(2, 6000), -rng.randrange(2, 600), rng.randrange(2, 90)])
            ts = (now + timedelta(minutes=offset)).isoformat(timespec="minutes")
            status = pick(["ok", "ok", "ok", "failed"])
            level = None if rng.randrange(5) == 0 else rng.randrange(101)
            if ts not in minutes:
                minutes.add(ts)
                runs.append((ts, status, level))
        samples, minutes = [], set()
        for _ in range(pick([0, 0, 0, 1, 2, 3])):
            t = pick([since, since - timedelta(minutes=1), now, now + timedelta(minutes=1),
                      since + timedelta(minutes=rng.randrange(days * 1440 + 2000))])
            ts = t.isoformat(timespec="minutes")
            level = float(rng.randrange(101))
            if ts not in minutes:
                minutes.add(ts)
                samples.append((ts, level))
        cases.append(battery_case(f"seeded log {k + 1}", now.isoformat(timespec="minutes"), rows, runs, samples, days))
    return cases


def write_battery_database(db, case: dict) -> None:
    """The case's rows, written the way the Mac writes them."""
    for ts, percent, charging, source in case["rows"]:
        if source == LOG:
            assert store.backfill_battery_from_logs(db, [(ts, percent, charging)]) == 1, (case["name"], ts)
        else:               # every other source is written on the minute (store.add_battery)
            assert len(ts) == 16, (case["name"], ts)
            store.add_battery(db, datetime.fromisoformat(ts), percent, charging, source)
    for ts, status, level in case["runs"]:
        store.record_run(db, datetime.fromisoformat(ts), status, level, {})
    store.upsert_series(db, "battery", [(datetime.fromisoformat(ts), level) for ts, level in case["samples"]])


def battery_section(db, now: datetime, days: int, name: str = "") -> dict:
    """What a database's page shows of the battery at `now`, `days` days back from that day:
    build_data's own values and the three additions described at the top of this file. `name` is
    the case's, for the messages of the checks in here."""
    today = now.date()
    since = datetime.combine(today - timedelta(days=days), time())
    data = build_dashboard.build_data(db, today, days=days, link_csv=False, now=now)
    readings = [(t, p, c) for t, p, c, _source in store.battery_history(db) if t <= now]
    rates = [[t.isoformat(timespec="seconds"), r] for t, r in battery_stats.drain_rates(readings) if t >= since]
    assert [[t[:16], r] for t, r in rates] == data["battery_rates"], f"{name}: the page's drain rates are not these"
    nights = [{"day": n["day"].isoformat(), "start": n["start"].isoformat(timespec="minutes"),
               "start_pct": n["start_pct"], "end": n["end"].isoformat(timespec="minutes"), "end_pct": n["end_pct"],
               "rate": n["rate"], "reason": n["reason"]}
              for n in battery_stats.nights(readings) if n["start"] >= since]
    # The phone's label: the last known level in the window, in (time as stored, source) order.
    in_window = [p for t, p, _c in readings if t >= since and p is not None]
    phone_last = in_window[-1] if in_window else None
    from_sync = not in_window and data["last_battery"] is not None
    assert from_sync or data["last_battery"] == phone_last, f"{name}: the page's level is not the window's last known"
    return {
        "battery": data["battery"], "battery_label": data["battery_label"], "last_battery": data["last_battery"],
        "battery_proj": data["battery_proj"], "battery_rates": data["battery_rates"],
        "battery_rates_s": rates, "nights": nights,
        "phone_label": battery_stats.level_label(phone_last), "phone_last_battery": phone_last,
        "label_from_last_sync": from_sync,
    }


def battery_page(case: dict, path) -> dict:
    """The case as the golden file holds it: the rows as stored in the database at `path`, and the
    battery section of its page."""
    now = datetime.fromisoformat(case["now"])
    db = store.connect(str(path))
    write_battery_database(db, case)
    stored = db.execute("SELECT ts, percent, charging, source FROM battery_log ORDER BY rowid").fetchall()
    runs = db.execute("SELECT synced_at, status, battery FROM sync_runs ORDER BY rowid").fetchall()
    samples = db.execute("SELECT ts, value FROM samples WHERE kind='battery' ORDER BY ts").fetchall()
    section = battery_section(db, now, case["days"], case["name"])
    db.close()
    assert ([(ts, p, source) for ts, p, _c, source in stored]
            == [(ts, p, source) for ts, p, _c, source in case["rows"]]), f"{case['name']}: the rows were stored otherwise"
    assert len(runs) == len(case["runs"]) and len(samples) == len(case["samples"]), case["name"]
    return {
        "name": case["name"], "today": now.date().isoformat(), "now": case["now"], "days_count": case["days"],
        "battery_log": [[ts, p, None if c is None else bool(c), source] for ts, p, c, source in stored],
        "sync_runs": [list(r) for r in runs], "samples": [list(r) for r in samples],
        **section,
    }


def battery_pages() -> list:
    cases = BATTERY_CASES + seeded_battery_cases()
    names = [c["name"] for c in cases]
    assert len(set(names)) == len(names), "two cases share a name"
    assert BATTERY_SAME_BY_THE_MINUTE <= {c["name"] for c in BATTERY_CASES}
    with tempfile.TemporaryDirectory() as tmp:
        return [battery_page(c, Path(tmp) / f"ring-{k}.db") for k, c in enumerate(cases)]


def make_battery(pages=None) -> str:
    """battery_overview.json: one case per line."""
    lines = [json.dumps(p, separators=(",", ":")) for p in (battery_pages() if pages is None else pages)]
    return '{"about":' + json.dumps(BATTERY_ABOUT) + ',\n"cases":[\n' + ",\n".join(lines) + "\n]}\n"


def golden_files() -> list:
    """(path, text) of each file this tool writes."""
    return [(OUT, make()), (BATTERY_OUT, make_battery())]


def stale(files) -> list:
    """The paths whose file is missing or holds another text."""
    return [path for path, text in files if not path.exists() or path.read_text(encoding="utf-8") != text]


def main(argv=None) -> int:
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--check", action="store_true", help="only report whether the files are up to date")
    a = ap.parse_args(argv)
    if sys.version_info < (3, 12):
        print("needs Python 3.12 or later (sum() of floats changed in 3.12)", file=sys.stderr)
        return 2
    files = golden_files()
    if a.check:
        old = stale(files)
        for path in old:
            print(f"out of date: {path}")
        return 1 if old else 0
    for path, text in files:
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text, encoding="utf-8")
        print(f"wrote {path}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
