"""Write the synthetic golden files for RingKit's RingScores module (parity test plan, part e).

    .venv/bin/python tools/make_scores_golden.py            # writes the files
    .venv/bin/python tools/make_scores_golden.py --check    # exit 1 if a file would change

Four scenarios and two tables, all synthetic (nothing comes from a real ring or person):

- demo.json: demo_data.build(seed=7) for a fixed day.
- handmade.json: a hand-written month with the edge cases (missing, partial, short, long and
  unclear nights, an unknown sleep stage, a day without heart-rate or HRV readings, zero steps,
  a body-signals night) plus hand-made battery readings and link samples.
- long_nights.json: 27 nights whose last nine lie around 9 hours asleep, most with a low REM share:
  one minute under, exactly on and over 9 hours, a long night with a late bedtime, a restless one,
  one without any REM and two with enough of it. The Sleep line never ends with "Aim for an earlier
  bedtime tonight." after a night over 9 hours; the morning note of each of these days is in the
  file too.
- range.json: 80 made-up nights for Readiness's normal range (docs/SCORES.md): a steady stretch,
  a week with HRV down and resting heart rate up, missing nights, a week with only 2 nights, a
  night with HRV but no heart rate, a night whose HRV readings are all 0, and a last week with
  HRV above the range.
- normal_range.json: scores.normal_range and scores.range_text alone, on hand-made lists of
  nightly values (thresholds, window edges, floors, edges of the band, the clamp).
- battery_nights.json: battery_stats.nights alone, on hand-made battery logs (the window edges,
  each reason and their order, the 30 minutes after a charge, 3 hours, readings in the same minute,
  month and year ends, rates that round awkwardly, and readings that carry seconds, as rows
  recovered from early logs do, with the edges of each rule a second to either side). Its
  "drain_cases" do the same for battery_stats.drain_rates and battery_stats.projection on readings
  with seconds: a pair one second apart, "now" inside the minute of a reading, and an unknown level
  as the latest reading.

Each file holds the inputs (samples, the sleep record per wake day, battery readings, link
samples) and what the Mac's own code makes of them: store.day_metrics, scores.daily,
scores.insights, build_dashboard.day_baseline, note_facts (bundle and plain note) and
battery_stats. The Swift tests read the inputs, run RingScores and compare every value.

The expected numbers come from the Python running this script. Python 3.12 and later add floats
in sum() with compensated summation; RingScores does the same. Run this with Python 3.12 or later.
"""
import argparse
import json
import math
import sys
import tempfile
from datetime import date, datetime, time, timedelta
from pathlib import Path

REPO = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(REPO / "reference"))

import battery_stats  # noqa: E402
import build_dashboard  # noqa: E402
import demo_data  # noqa: E402
import note_facts  # noqa: E402
import scores  # noqa: E402
import store  # noqa: E402

OUT = REPO / "ios" / "RingKit" / "Tests" / "RingScoresTests" / "Golden"
KINDS = ("hr", "hrv", "temp", "spo2", "stress", "steps", "calories", "distance")
DEMO_TODAY = date(2026, 6, 15)
HANDMADE_TODAY = date(2026, 3, 29)
RANGE_TODAY = date(2026, 9, 30)
LONG_NIGHTS_TODAY = date(2026, 10, 18)
ABOUT = ("Synthetic data only, made by tools/make_scores_golden.py. Nothing here comes from a real "
         "ring or person.")


def iso_m(t: datetime) -> str:
    return t.isoformat(timespec="minutes")


def iso_s(t: datetime) -> str:
    """A battery reading's time as battery_log holds it: to the minute, or to the second for a row
    that carries seconds (rows recovered from early logs)."""
    return t.isoformat(timespec="seconds") if t.second else iso_m(t)


# ---------------------------------------------------------------- the hand-made month

def build_handmade(path: Path, today: date, days: int = 30):
    """A month of made-up nights and days with the edge cases the demo data never reaches."""
    if path.exists():
        path.unlink()
    db = store.connect(str(path))
    for i in range(days):                      # i = days back from today; the night ends on day d
        d = datetime.combine(today - timedelta(days=i), time())
        if i == 4:
            continue                           # no record at all for this wake day
        start = d - timedelta(minutes=60 + (i * 7) % 40)          # 22:20 ... 22:59
        length = 400 + (i * 13) % 90                             # 400 ... 489 minutes
        if i == 0:
            start, length = d + timedelta(minutes=95), 325        # today: late and short
        elif i == 6:
            length = 150                                          # partial (under 3 hours)
        elif i == 9:
            start, length = d - timedelta(hours=4, minutes=40), 1000   # unclear (over 16 hours)
        elif i == 11:
            start, length = d - timedelta(hours=2, minutes=30), 660    # long, early bedtime
        elif i == 13:
            start, length = d + timedelta(hours=1), 440           # late bedtime, not a short night
        stages, t, left, k = [], start, length, 0
        pattern = (("light", 50), ("deep", 18 + i % 5), ("rem", 20 + i % 7), ("awake", 4 + i % 4))
        while left > 0:
            s, m = pattern[k % 4]
            if i == 17 and k == 2:
                s = "stage_9"                                     # a code the decoder does not know
            m = min(m, left)
            stages.append((t, s, m))
            t += timedelta(minutes=m)
            left -= m
            k += 1
        end = start + timedelta(minutes=length)
        store.upsert_sleep(db, [{"start": start, "end": end, "stages": stages}])
        hr_shift = 9 if i == 2 else 0                             # a body-signals night (with temp)
        temp_shift = 0.7 if i == 2 else 0.0
        if i not in (7,):                                         # night 7: no hr, no hrv recorded
            store.upsert_series(db, "hr", [(start + timedelta(minutes=30 * k), 52 + hr_shift + (i + 3 * k) % 9)
                                           for k in range(max(1, length // 30))])
            store.upsert_series(db, "hrv", [(start + timedelta(minutes=30 * k), 30 + (i * 5 + k * 3) % 21)
                                            for k in range(max(1, length // 30))])
        store.upsert_series(db, "temp", [(start + timedelta(minutes=30 * k),
                                          round(36.1 + temp_shift + ((i * 3 + k) % 7) * 0.1, 1))
                                         for k in range(max(1, length // 30))])
        store.upsert_series(db, "spo2", [(start + timedelta(hours=h), 94 + (i + h) % 5) for h in range(6)])
        if i % 3 != 1:
            store.upsert_series(db, "stress", [(d + timedelta(minutes=30 * k), 20 + (i * 11 + k * 7) % 50)
                                               for k in range(18, 42)])
        if i == 5:
            rows = [(d + timedelta(hours=10), 0, 0, 0)]           # the ring sent 0 steps all day
        elif i == 8:
            rows = []                                             # no activity data at all
        else:
            rows = [(d + timedelta(minutes=15 * q), (q * 37 + i * 101) % (480 if i % 4 else 260) * (3 if i == 15 else 1),
                     (q * 131 + i) % 9000 + 1000, (q * 17 + i) % 300) for q in range(28, 88)]
        if rows:
            store.upsert_steps(db, rows)
    return db


def handmade_battery(today: date):
    """Readings in a deliberately mixed order: charging, unknown levels, low levels, a level that
    went up, two readings one minute apart and two at the same time."""
    t = datetime.combine(today, time())
    rows = [
        (t - timedelta(days=3, hours=2), 100, True), (t - timedelta(days=3, hours=1, minutes=50), 99, False),
        (t - timedelta(days=3, hours=1), 97, False), (t - timedelta(days=3), 93, None),
        (t - timedelta(days=2, hours=20), 80, False), (t - timedelta(days=2, hours=19, minutes=59), 79, False),
        (t - timedelta(days=2, hours=12), 66, False), (t - timedelta(days=2, hours=12), 65, False),
        (t - timedelta(days=2, hours=3), None, False), (t - timedelta(days=2), 52, False),
        (t - timedelta(days=1, hours=18), 41, False), (t - timedelta(days=1, hours=9), 12, False),
        (t - timedelta(days=1, hours=7), 9, False), (t - timedelta(days=1, hours=6), 30, True),
        (t - timedelta(days=1, hours=5, minutes=45), 55, False), (t - timedelta(days=1, hours=4), 88, False),
        (t - timedelta(days=1, hours=3, minutes=7), 86, False), (t - timedelta(hours=20), 71, False),
        (t - timedelta(hours=9), 58, False), (t + timedelta(hours=6, minutes=1), 47, False),
        (t + timedelta(hours=7), 44, False), (t + timedelta(hours=8, minutes=33), 39, False),
        (t + timedelta(days=1, hours=8), 10, False),
    ]
    order = [5, 0, 12, 3, 19, 7, 6, 1, 14, 9, 21, 2, 17, 10, 4, 16, 8, 22, 11, 15, 20, 13, 18]
    return [rows[k] for k in order]


def handmade_link(today: date):
    t = datetime.combine(today, time())
    out = []
    for k in range(3 * 288 + 7):                   # five-minute samples over three days and a bit
        ts = t - timedelta(days=2) + timedelta(minutes=5 * k)
        linked = None if k % 41 == 0 else (1 if (k // 7) % 3 else 0)
        out.append((ts, linked))
    return out


# ---------------------------------------------------------------- the month of long nights

# The last nights of long_nights.json: days back from today -> (start in minutes from the midnight that
# begins the wake day, minutes of light, deep and REM sleep, minutes awake at the end). REM counts as a
# share of the time asleep, so 95 minutes of 10 h 05 m is low.
LONG_NIGHTS = {
    8: (-180, 380, 130, 95, 10),     # 10 h 05 m: too long, and a low REM share
    7: (-120, 371, 120, 50, 10),     # 9 h 01 m: one minute over, low REM
    6: (-120, 370, 120, 50, 10),     # 9 h 00 m exactly, low REM
    5: (90, 400, 120, 40, 10),       # 9 h 20 m from 01:30: low REM and a late bedtime
    4: (-150, 420, 100, 45, 120),    # 9 h 25 m with two hours awake: low REM and a restless night
    3: (-150, 330, 140, 130, 10),    # 10 h 00 m with enough REM: too long, nothing else
    2: (-120, 369, 120, 50, 10),     # 8 h 59 m: one minute under, low REM
    1: (-170, 450, 120, 0, 10),      # 9 h 30 m without any REM
    0: (-60, 300, 100, 141, 10),     # 9 h 01 m with enough REM: nothing holds it back
}


def build_long_nights(path: Path, today: date, days: int = 27):
    """Ordinary nights of about 7 h 40 m, then the nights of LONG_NIGHTS."""
    if path.exists():
        path.unlink()
    db = store.connect(str(path))
    for i in range(days):                      # i = days back from today; the night ends on day d
        d = datetime.combine(today - timedelta(days=i), time())
        if i in LONG_NIGHTS:
            offset, light, deep, rem, awake = LONG_NIGHTS[i]
            start = d + timedelta(minutes=offset)
            stages, t = [], start
            for s, m in (("light", light), ("deep", deep), ("rem", rem), ("awake", awake)):
                if m:
                    stages.append((t, s, m))
                    t += timedelta(minutes=m)
            length = light + deep + rem + awake
        else:
            start = d - timedelta(minutes=70 + (i * 7) % 30)      # 22:21 ... 22:50
            length = 440 + (i * 11) % 40                         # 440 ... 479 minutes
            stages, t, left, k = [], start, length, 0
            pattern = (("light", 52), ("deep", 20 + i % 4), ("rem", 24 + i % 5), ("awake", 3 + i % 3))
            while left > 0:
                s, m = pattern[k % 4]
                m = min(m, left)
                stages.append((t, s, m))
                t += timedelta(minutes=m)
                left -= m
                k += 1
        store.upsert_sleep(db, [{"start": start, "end": start + timedelta(minutes=length), "stages": stages}])
        n = max(1, length // 30)
        store.upsert_series(db, "hr", [(start + timedelta(minutes=30 * k), 50 + (i + 3 * k) % 9) for k in range(n)])
        store.upsert_series(db, "hrv", [(start + timedelta(minutes=30 * k), 34 + (i * 5 + k * 3) % 17) for k in range(n)])
        store.upsert_series(db, "temp", [(start + timedelta(minutes=30 * k), round(36.2 + ((i * 3 + k) % 5) * 0.1, 1))
                                         for k in range(n)])
        store.upsert_series(db, "spo2", [(start + timedelta(hours=h), 95 + (i + h) % 4) for h in range(6)])
        store.upsert_series(db, "stress", [(d + timedelta(hours=h), 25 + (i * 11 + h * 7) % 40) for h in range(9, 21)])
        store.upsert_steps(db, [(d + timedelta(hours=h), 300 + (h * 137 + i * 101) % 900, 20000 + (h * 131 + i) % 9000,
                                 200 + (h * 17 + i) % 300) for h in range(8, 20)])
    return db


def long_nights_scenario() -> dict:
    """long_nights.json: the twelve days from ten days before LONG_NIGHTS_TODAY to the day after it, in
    the layout of the other scenarios (no battery readings; one "now" for the projection, which has
    nothing to say)."""
    with tempfile.TemporaryDirectory() as tmp:
        db = build_long_nights(Path(tmp) / "long_nights.db", LONG_NIGHTS_TODAY)
        t0 = datetime.combine(LONG_NIGHTS_TODAY, time())
        data = scenario(db, LONG_NIGHTS_TODAY, LONG_NIGHTS_TODAY - timedelta(days=10),
                        LONG_NIGHTS_TODAY + timedelta(days=1), [], [], [t0 + timedelta(hours=8)], with_ranges=True)
        db.close()
    return data


# ---------------------------------------------------------------- expected values

def check_baseline_portable(metrics_for, d: date) -> None:
    """day_baseline must use only + - * / and sqrt (never ** or pow()), which IEEE 754 rounds correctly,
    so its means and SDs are the same on every platform: the C library's pow() may be off in the last
    bit (Apple's is: pow(x, 2) != x * x for some x), which once made these files differ between Linux
    and a Mac. Refuse a day_baseline that differs from that computation. Run on one machine this only
    catches a change to day_baseline's formula; the real guard is tests/test_scores_golden.py, which
    checks that no ** or pow() is in the scoring path at all."""
    got = build_dashboard.day_baseline(metrics_for, d)
    hist = [metrics_for(d - timedelta(days=i)) for i in range(1, build_dashboard.BASELINE_DAYS + 1)]
    for k in build_dashboard.BASELINE_KEYS:
        xs = [h[k] for h in hist if h.get(k) is not None]
        if k in ("resting_hr", "hrv_night", "temp_night"):
            xs = [x for x in xs if math.isfinite(x) and x > 0]
        if got[k] is None:
            continue
        m = sum(xs) / len(xs)
        sd = math.sqrt(sum((x - m) * (x - m) for x in xs) / len(xs))
        if got[k]["m"] != m or got[k]["sd"] != sd:
            raise SystemExit(f"{d} {k}: day_baseline is not the portable mean and SD; use * and math.sqrt")


# ---------------------------------------------------------------- Readiness's normal range

def build_range(path: Path, today: date, days: int = 80):
    """Made-up nights for the normal range. i = days back from today; the night ends on day i."""
    if path.exists():
        path.unlink()
    db = store.connect(str(path))
    for i in range(days):
        d = datetime.combine(today - timedelta(days=i), time())
        if i in (18, 19, 20):
            continue                                   # three missing nights in a row
        if 9 <= i <= 15 and i not in (9, 12):
            continue                                   # a week with only 2 nights
        start = d - timedelta(minutes=70 + (i * 11) % 50)
        length = 420 + (i * 17) % 80
        stages, t, left, k = [], start, length, 0
        pattern = (("light", 55), ("deep", 20 + i % 6), ("rem", 22 + i % 5), ("awake", 5 + i % 3))
        while left > 0:
            s, m = pattern[k % 4]
            m = min(m, left)
            stages.append((t, s, m))
            t += timedelta(minutes=m)
            left -= m
            k += 1
        store.upsert_sleep(db, [{"start": start, "end": start + timedelta(minutes=length), "stages": stages}])
        n = length // 30
        rhr = 52 + (i * 7) % 5                         # 52 ... 56 bpm, steady
        hrv = 39 + (i * 5) % 13                        # 39 ... 51 ms, steady
        if 29 <= i <= 35:
            rhr, hrv = rhr + 4, hrv - 7                # a week: HRV about 15 % down, resting HR 4 bpm up
        elif 22 <= i <= 28:
            rhr, hrv = rhr + 1, hrv - 2                # the week after: most of the way back
        elif i <= 6:
            hrv = hrv + 12                             # the last week: HRV above the range
        if i == 6:
            rhr += 7                                   # night 6: the morning note's body rule fires
        if i != 25:                                    # night 25: HRV but no heart rate
            store.upsert_series(db, "hr", [(start + timedelta(minutes=30 * k), rhr + (k * 5 + i) % 11)
                                           for k in range(n)])
        if i == 5:                                     # night 5: every HRV reading is 0
            store.upsert_series(db, "hrv", [(start + timedelta(minutes=30 * k), 0) for k in range(n)])
        else:
            store.upsert_series(db, "hrv", [(start + timedelta(minutes=30 * k), hrv + (k * 3 + i) % 7 - 3)
                                            for k in range(n)])
        store.upsert_series(db, "temp", [(start + timedelta(minutes=30 * k),
                                          36.0 + ((i + k) % 4) * 0.25 + (0.75 if i == 6 else 0.0))
                                         for k in range(n)])
        if i % 2 == 0:
            store.upsert_steps(db, [(d + timedelta(hours=9 + q), 300 + (q * 97 + i * 13) % 900,
                                     (q * 131 + i) % 9000 + 1000, (q * 17 + i) % 300) for q in range(10)])
    return db


def check_range_margins(r: dict) -> None:
    """HRV goes through log and exp, which the C libraries of Linux (where these files are made)
    and Apple (the phone) may round differently in the last bit. Refuse synthetic data where such a
    difference could change an exact output: the state, a contributor's rounding, the Readiness
    rounding or a one-decimal number in the status line (rounded to the nearest, or down and up when
    scores.range_text prints the average and its edge apart). Resting HR uses only + - * / and sqrt,
    which are correctly rounded everywhere, so its values are compared exactly and not checked."""
    st = r.get("ranges", {}).get("hrv")
    if st is None:
        return
    if st["state"] in scores.ESTABLISHED:
        lo, hi = st["mean"] - st["half"], st["mean"] + st["half"]
        if abs(st["m7"] - lo) < 1e-9 or abs(st["m7"] - hi) < 1e-9:
            raise SystemExit(f"HRV 7-night average on an edge of the range ({st}); change the synthetic data")
        if abs(st["points"] - math.floor(st["points"]) - 0.5) < 1e-9:
            raise SystemExit(f"HRV points next to a half ({st['points']}); change the synthetic data")
        for k in ("avg7", "low", "high"):
            x = st[k] * 10
            if abs(x - math.floor(x) - 0.5) < 1e-6:
                raise SystemExit(f"HRV {k} {st[k]} next to a half at one decimal; change the synthetic data")
        edge = {"below": "low", "above": "high"}.get(st["state"])
        if edge and f"{st['avg7']:.1f}" == f"{st[edge]:.1f}":   # printed apart: rounded down and up
            for k in ("avg7", edge):
                x = st[k] * 10
                if abs(x - round(x)) < 1e-6:
                    raise SystemExit(f"HRV {k} {st[k]} next to a one-decimal number; change the synthetic data")
    w = r.get("weighted_mean")   # only "below" gives HRV points other than exactly 100.0
    if w is not None and st["state"] == "below" and abs(w - math.floor(w) - 0.5) < 1e-9:
        raise SystemExit(f"Readiness weighted mean {w} next to a half; change the synthetic data")


def readiness_with_mean(metrics_for, d: date) -> dict:
    """scores.daily(...)["readiness"] and the unrounded weighted mean behind its score."""
    seen = []
    combine = scores._combine

    def recording(parts):
        avail = [(v, w) for v, w in parts.values() if v is not None]
        tw = sum(w for _, w in avail)
        seen.append(sum(v * w for v, w in avail) / tw if avail else None)
        return combine(parts)

    scores._combine = recording
    try:
        r = scores.daily(metrics_for, d)
    finally:
        scores._combine = combine
    return r, seen[-1]    # sleep, activity, then readiness


# the hand-made lists for normal_range.json: (name, kind, nights, method passed to range_text)
def _rows(today, recent, base):
    return [today] + list(recent) + list(base)


RHR_STEADY = [52, 56, 53, 55, 54, 51, 57] * 4
HRV_STEADY = [40, 50, 43.5, 47, 45, 38, 52.25] * 4
NORMAL_RANGE_CASES = [
    ("resting HR above (worked example)", "resting_hr", _rows(57, [56, 58, 57, 56, 58, 57], [52, 56] * 14), "normal_range"),
    ("HRV below (worked example)", "hrv", _rows(36, [35, 38, 37, 34, 36, 35], [40, 50] * 14), "normal_range"),
    ("resting HR within", "resting_hr", _rows(54, [53, 55, 54, 52, 56, 54], RHR_STEADY), "normal_range"),
    ("HRV within", "hrv", _rows(45, [44, 46, 47, 43, 45, 46], HRV_STEADY), "normal_range"),
    ("HRV above: not penalised", "hrv", _rows(61, [58, 60, 63, 59, 62, 57], HRV_STEADY), "normal_range"),
    ("resting HR below: not penalised", "resting_hr", _rows(47, [48, 46, 47, 49, 46, 48], RHR_STEADY), "normal_range"),
    ("HRV slightly below", "hrv", _rows(42, [43, 41, 44, 42, 43, 41], HRV_STEADY), "normal_range"),
    ("resting HR slightly above", "resting_hr", _rows(56, [55, 56, 57, 55, 56, 56], RHR_STEADY), "normal_range"),
    ("HRV far below: clamped at 0", "hrv", _rows(12, [11, 13, 12, 10, 14, 12], HRV_STEADY), "normal_range"),
    ("resting HR far above: clamped at 0", "resting_hr", _rows(70, [71, 69, 70, 72, 68, 70], RHR_STEADY), "normal_range"),
    ("resting HR 20 baseline nights: learning", "resting_hr", _rows(54, [54] * 6, RHR_STEADY[:20] + [None] * 8), "14_day"),
    ("resting HR 21 baseline nights", "resting_hr", _rows(54, [54] * 6, RHR_STEADY[:21] + [None] * 7), "normal_range"),
    ("HRV 20 baseline nights: learning, no 14-day part", "hrv", _rows(45, [45] * 6, [None] * 8 + HRV_STEADY[:20]), None),
    ("HRV 21 baseline nights", "hrv", _rows(45.5, [45.5] * 6, [None] * 7 + HRV_STEADY[:21]), "normal_range"),
    ("resting HR today + 1: learning (recent short)", "resting_hr", _rows(55, [None, None, 55, None, None, None], RHR_STEADY), "14_day"),
    ("resting HR today + 2", "resting_hr", _rows(55, [None, None, 55, None, None, 56], RHR_STEADY), "normal_range"),
    ("HRV today + 1: learning (recent short), no 14-day part", "hrv", _rows(44, [None] * 5 + [44], HRV_STEADY), None),
    ("HRV both short: the baseline wording", "hrv", _rows(44, [44] + [None] * 5, HRV_STEADY[:5] + [None] * 23), "14_day"),
    ("HRV no history at all", "hrv", _rows(44, [None] * 6, [None] * 28), "14_day"),
    ("resting HR missing today (null)", "resting_hr", _rows(None, [54] * 6, RHR_STEADY), None),
    ("resting HR missing today (0)", "resting_hr", _rows(0, [54] * 6, RHR_STEADY), None),
    ("HRV missing today (0.0)", "hrv", _rows(0.0, [45] * 6, HRV_STEADY), None),
    ("HRV missing today (negative)", "hrv", _rows(-5, [45] * 6, HRV_STEADY), None),
    ("HRV zeros and negatives inside the windows", "hrv",
     _rows(46, [0, 45, -3, 44, 0.0, 47], HRV_STEADY[:10] + [0, -1] + HRV_STEADY[12:]), "normal_range"),
    ("resting HR zeros inside the windows", "resting_hr",
     _rows(55, [0, 54, 0, 56, 55, 0], RHR_STEADY[:3] + [0, 0, 0] + RHR_STEADY[6:]), "normal_range"),
    ("resting HR sentinel on day 6 (recent)", "resting_hr", _rows(54, [54] * 5 + [90], RHR_STEADY), "normal_range"),
    ("resting HR sentinel on day 7 (baseline)", "resting_hr", _rows(54, [54] * 6, [90] + RHR_STEADY[1:]), "normal_range"),
    ("resting HR sentinel on day 34 (baseline)", "resting_hr", _rows(54, [54] * 6, RHR_STEADY[:27] + [90]), "normal_range"),
    ("resting HR sentinel on day 35 (ignored)", "resting_hr", _rows(54, [54] * 6, RHR_STEADY) + [90, 1, 2], "normal_range"),
    ("resting HR short list (days 30 to 34 missing)", "resting_hr", _rows(54, [54] * 6, RHR_STEADY)[:30], "normal_range"),
    ("resting HR SD 0: floor 1 bpm", "resting_hr", _rows(56, [56] * 6, [54] * 28), "normal_range"),
    ("HRV SD 0: floor 0.03", "hrv", _rows(43.3, [43.3] * 6, [45] * 28), "normal_range"),
    ("resting HR exactly on the top edge", "resting_hr", _rows(55, [55] * 6, [54] * 28), "normal_range"),
    ("resting HR exactly on the bottom edge", "resting_hr", _rows(53, [53] * 6, [54] * 28), "normal_range"),
    ("resting HR one half-width above", "resting_hr", _rows(56, [56] * 6, [54] * 28), "normal_range"),
    ("resting HR four half-widths above", "resting_hr", _rows(59, [59] * 6, [54] * 28), "normal_range"),
    ("resting HR beyond five half-widths", "resting_hr", _rows(61, [61] * 6, [54] * 28), "normal_range"),
    ("HRV very large values", "hrv", _rows(250, [240, 260, 245, 255, 250, 248], [200, 300, 260, 230] * 7), "normal_range"),
    ("resting HR very large values", "resting_hr", _rows(180, [181, 179, 180, 182, 178, 180], [150, 200, 170, 160] * 7), "normal_range"),
    ("HRV with a huge night in the baseline", "hrv", _rows(45, [45] * 6, HRV_STEADY[:27] + [1e6]), "normal_range"),
    ("resting HR learning, 3 of 21", "resting_hr", _rows(60, [58, 59, 61, 60, 59, 58], [55, 54, 56] + [None] * 25), "14_day"),
    # the average and the edge it is outside would print alike: they are rounded apart (scores._tenth)
    ("resting HR just above: printed apart", "resting_hr", _rows(55.14, [55] * 6, [54] * 28), "normal_range"),
    ("HRV just below: printed apart", "hrv", _rows(42.47, [42.47] * 6, HRV_STEADY), "normal_range"),
]


def normal_range_table() -> dict:
    cases = []
    for name, kind, nights, method in NORMAL_RANGE_CASES:
        st = scores.normal_range(kind, nights)
        if st["state"] in scores.ESTABLISHED:
            assert method == "normal_range", name
        elif st["state"] == "missing":
            assert method is None, name
        status = {**st, "method": method}
        if kind == "hrv":
            check_range_margins({"ranges": {"hrv": status}})
        cases.append({"name": name, "kind": kind, "nights": nights, "method": method, "expected": st,
                      "text": scores.range_text(kind, status)})
    states = {(c["kind"], c["expected"]["state"]) for c in cases}
    assert {(k, s) for k in ("hrv", "resting_hr") for s in ("below", "within", "above", "learning", "missing")} <= states
    return {"about": ABOUT, "cases": cases}


# the hand-made logs for battery_nights.json: (name, [(time, percent, charging)])
def _bn(y, mo, d, h, mi):
    return datetime(y, mo, d, h, mi)


_E, _M = _bn(2026, 4, 13, 22, 0), _bn(2026, 4, 14, 7, 0)   # a plain evening and morning (9 hours)
_S30 = timedelta(seconds=30)
BATTERY_NIGHTS_CASES = [
    ("empty log", []),
    ("clean night: last evening reading to first morning reading",
     [(_bn(2026, 4, 13, 19, 5), 99, False), (_bn(2026, 4, 13, 22, 41), 92, False),
      (_bn(2026, 4, 14, 7, 35), 55, False), (_bn(2026, 4, 14, 9, 0), 52, False),
      (_bn(2026, 4, 14, 15, 0), 40, False)]),
    ("17:59 belongs to no night", [(_bn(2026, 4, 13, 17, 59), 90, False), (_bn(2026, 4, 14, 6, 0), 80, False)]),
    ("18:00 is the evening side", [(_bn(2026, 4, 13, 18, 0), 90, False), (_bn(2026, 4, 14, 6, 0), 80, False)]),
    ("03:59 is the evening side", [(_bn(2026, 4, 13, 22, 0), 90, False), (_bn(2026, 4, 14, 3, 59), 85, False)]),
    ("04:00 is the morning side", [(_bn(2026, 4, 13, 22, 0), 90, False), (_bn(2026, 4, 14, 4, 0), 84, False)]),
    ("12:00 is the morning side", [(_bn(2026, 4, 13, 23, 0), 90, False), (_bn(2026, 4, 14, 12, 0), 77, False)]),
    ("12:01 belongs to no night", [(_bn(2026, 4, 13, 23, 0), 90, False), (_bn(2026, 4, 14, 12, 1), 77, False)]),
    ("evening only", [(_E, 90, False)]),
    ("morning only", [(_M, 60, False)]),
    ("unknown levels on both sides", [(_E, None, False), (_M, None, False)]),
    ("charging at the start", [(_E, 90, True), (_M, 80, False)]),
    ("charging at the end", [(_E, 90, False), (_M, 100, True)]),
    ("charging with an unknown level in between",
     [(_E, 90, False), (_bn(2026, 4, 14, 2, 0), None, True), (_M, 80, False)]),
    ("charging with an unknown level before the start and after the end",
     [(_bn(2026, 4, 13, 21, 0), None, True), (_E, 90, False), (_M, 81, False), (_bn(2026, 4, 14, 8, 0), None, True)]),
    ("a later evening reading moves the start past a charge",
     [(_E, 90, False), (_bn(2026, 4, 13, 23, 0), None, True), (_bn(2026, 4, 14, 0, 0), 99, False), (_M, 92, False)]),
    ("level rose", [(_E, 40, False), (_M, 80, False)]),
    ("10 minutes after a charging reading", [(_E - timedelta(minutes=10), 100, True), (_E, 99, False), (_M, 80, False)]),
    ("29 minutes after a charging reading", [(_E - timedelta(minutes=29), 100, True), (_E, 99, False), (_M, 90, False)]),
    ("30 minutes after a charging reading", [(_E - timedelta(minutes=30), 100, True), (_E, 99, False), (_M, 90, False)]),
    ("29 minutes after a charging reading with an unknown level",
     [(_E - timedelta(minutes=29), None, True), (_E, 99, False), (_M, 90, False)]),
    ("a charging reading at 17:45, 20 minutes before an 18:05 start",
     [(_bn(2026, 4, 13, 17, 45), 100, True), (_bn(2026, 4, 13, 18, 5), 99, False), (_M, 90, False)]),
    ("charging in the start's minute, before it", [(_E, None, True), (_E, 90, False), (_M, 81, False)]),
    ("charging in the start's minute, after it", [(_E, 90, False), (_E, None, True), (_M, 81, False)]),
    ("an unknown level off the charger in between",
     [(_E, 90, False), (_bn(2026, 4, 14, 2, 0), None, False), (_M, 81, False)]),
    ("charging with an unknown level on the morning side before the end",
     [(_E, 90, False), (_bn(2026, 4, 14, 5, 0), None, True), (_M, 81, False)]),
    ("0% is a known level", [(_E, 20, False), (_M, 0, False)]),
    ("end under 10%", [(_E, 30, False), (_M, 9, False)]),
    ("both at 9%", [(_E, 9, False), (_M, 9, False)]),
    ("both at 10%", [(_E, 10, False), (_M, 10, False)]),
    ("2 h 59 min", [(_bn(2026, 4, 14, 1, 1), 90, False), (_bn(2026, 4, 14, 4, 0), 89, False)]),
    ("exactly 3 hours", [(_bn(2026, 4, 14, 1, 0), 90, False), (_bn(2026, 4, 14, 4, 0), 87, False)]),
    ("charging and rose: charging", [(_bn(2026, 4, 14, 2, 0), 5, True), (_bn(2026, 4, 14, 4, 0), 8, False)]),
    ("rose and after-charge: rose",
     [(_bn(2026, 4, 13, 21, 40), 100, True), (_bn(2026, 4, 13, 21, 50), 60, False), (_M, 70, False)]),
    ("rose, low and short: rose", [(_bn(2026, 4, 14, 2, 0), 5, False), (_bn(2026, 4, 14, 4, 0), 8, False)]),
    ("after-charge, low and short: after-charge",
     [(_bn(2026, 4, 14, 1, 55), 8, True), (_bn(2026, 4, 14, 2, 0), 8, False), (_bn(2026, 4, 14, 4, 0), 7, False)]),
    ("low and short: low", [(_bn(2026, 4, 14, 2, 0), 8, False), (_bn(2026, 4, 14, 4, 0), 7, False)]),
    ("equal levels", [(_E, 80, False), (_M, 80, False)]),
    ("charging unknown counts as not charging",
     [(_E - timedelta(minutes=5), 90, None), (_E, 80, None), (_M, 71, None)]),
    ("unsorted input",
     [(_bn(2026, 4, 14, 9, 0), 50, False), (_bn(2026, 4, 14, 7, 30), 55, False), (_bn(2026, 4, 13, 22, 42), 92, False),
      (_bn(2026, 4, 13, 19, 0), 99, False), (_bn(2026, 4, 13, 22, 30), 95, False)]),
    ("same minute on each side, in one order", [(_E, 90, False), (_E, 91, False), (_M, 81, False), (_M, 80, False)]),
    ("same minute on each side, in the other order", [(_E, 91, False), (_E, 90, False), (_M, 80, False), (_M, 81, False)]),
    ("several nights across a month end and a year end",
     [(_bn(2026, 1, 30, 23, 0), 90, False), (_bn(2026, 1, 31, 7, 0), 82, False),
      (_bn(2026, 1, 31, 23, 0), 80, False), (_bn(2026, 2, 1, 7, 0), 72, False),
      (_bn(2026, 12, 31, 20, 0), 90, False), (_bn(2027, 1, 1, 8, 0), 78, False)]),
    ("leap day", [(_bn(2028, 2, 28, 23, 0), 90, False), (_bn(2028, 2, 29, 7, 0), 82, False),
                  (_bn(2028, 2, 29, 23, 0), 80, False), (_bn(2028, 3, 1, 7, 0), 72, False)]),
    ("1% over 8 hours", [(_bn(2026, 4, 13, 23, 0), 50, False), (_M, 49, False)]),
    ("3% over 8 hours", [(_bn(2026, 4, 13, 23, 0), 50, False), (_M, 47, False)]),
    ("1% over 3 hours", [(_bn(2026, 4, 14, 1, 0), 50, False), (_bn(2026, 4, 14, 4, 0), 49, False)]),
    ("7% over 9 h 30 min", [(_bn(2026, 4, 13, 21, 30), 60, False), (_M, 53, False)]),
    ("37% over 8 h 54 min", [(_bn(2026, 4, 13, 22, 41), 92, False), (_bn(2026, 4, 14, 7, 35), 55, False)]),
    ("a week of nights with the charger in the morning",
     [x for k in range(7) for x in (
         (_bn(2026, 5, 1, 22, 10 + k) + timedelta(days=k), 90 - k, False),
         (_bn(2026, 5, 2, 7, 20 + 2 * k) + timedelta(days=k), 52 + k, k == 6),
         (_bn(2026, 5, 2, 9, 0) + timedelta(days=k), 100, True))]),
    # Rows recovered from early logs carry seconds. Lengths of time, the order of readings and the
    # 30 minutes after a charge go by the second; the side of the night and the listed start and end
    # go by the minute. Five of these seven give another answer when the seconds are dropped first; the
    # two that show the side of the night (12:00:30, 17:59:30) read the same then, and catch a reader
    # that takes the side by the second or rounds to the nearest minute.
    ("seconds: 29 min 30 s after a charging reading",
     [(_E - timedelta(minutes=29, seconds=30), 100, True), (_E, 99, False), (_M, 90, False)]),
    ("seconds: 2 h 59 min 30 s", [(_bn(2026, 4, 14, 1, 0) + _S30, 90, False), (_bn(2026, 4, 14, 4, 0), 89, False)]),
    ("seconds: 10% over 3 h 0 min 30 s", [(_bn(2026, 4, 14, 1, 0), 90, False), (_bn(2026, 4, 14, 4, 0) + _S30, 80, False)]),
    ("seconds: two readings in a minute on each side, later one first",
     [(_E + _S30, 91, False), (_E, 90, False), (_M + _S30, 80, False), (_M, 81, False)]),
    ("seconds: charging with an unknown level 20 s after the start, listed before it",
     [(_E + timedelta(seconds=20), None, True), (_E, 90, False), (_M, 81, False)]),
    ("seconds: 12:00:30 is still the morning side",
     [(_bn(2026, 4, 13, 23, 0), 90, False), (_bn(2026, 4, 14, 12, 0) + _S30, 77, False)]),
    ("seconds: 17:59:30 belongs to no night", [(_bn(2026, 4, 13, 17, 59) + _S30, 90, False), (_M, 80, False)]),
    # The edges of the same rules, one second to either side, and each side of a night alone.
    # BATTERY_SAME_WITHOUT_SECONDS names the cases that read the same with the seconds dropped.
    ("seconds: 29 min 59 s after a charging reading",
     [(_E - timedelta(minutes=29, seconds=59), 100, True), (_E, 99, False), (_M, 90, False)]),
    ("seconds: 30 min 0 s after a charging reading, both on second 30",
     [(_E - timedelta(minutes=30) + _S30, 100, True), (_E + _S30, 99, False), (_M, 59, False)]),
    ("seconds: 30 min 1 s after a charging reading",
     [(_E - timedelta(minutes=30, seconds=1), 100, True), (_E, 99, False), (_M, 90, False)]),
    ("seconds: 2 h 59 min 59 s",
     [(_bn(2026, 4, 14, 1, 0) + timedelta(seconds=1), 90, False), (_bn(2026, 4, 14, 4, 0), 87, False)]),
    ("seconds: exactly 3 hours, both on second 30",
     [(_bn(2026, 4, 14, 1, 0) + _S30, 90, False), (_bn(2026, 4, 14, 4, 0) + _S30, 87, False)]),
    ("seconds: the evening side alone, the later second given first",
     [(_E + timedelta(seconds=40), 91, False), (_E + timedelta(seconds=10), 90, False), (_M, 80, False)]),
    ("seconds: the morning side alone, the earlier second given last",
     [(_E, 90, False), (_M + timedelta(seconds=50), 81, False), (_M + timedelta(seconds=20), 80, False)]),
    ("seconds: charging with an unknown level 30 s before the start, listed last",
     [(_E + timedelta(seconds=40), 90, False), (_M, 81, False), (_E + timedelta(seconds=10), None, True)]),
    ("seconds: 03:59:59 is still the evening side",
     [(_E, 90, False), (_bn(2026, 4, 14, 3, 59) + timedelta(seconds=59), 85, False), (_M, 80, False)]),
    ("seconds: two readings in the same second keep the given order",
     [(_E + _S30, 90, False), (_E + _S30, 91, False), (_M, 81, False)]),
]

# the hand-made logs for the "drain_cases" of battery_nights.json: (name, now, [(time, percent, charging)])
_D = _bn(2026, 4, 14, 10, 0)
BATTERY_DRAIN_CASES = [
    ("minutes only", _D + timedelta(hours=4), [(_D, 90, False), (_D + timedelta(hours=3), 80, False)]),
    ("seconds in the length: 10% over 3 h 0 min 30 s",
     _D + timedelta(hours=4), [(_D, 90, False), (_D + timedelta(hours=3) + _S30, 80, False)]),
    ("2 h 59 min 59 s of readings: a rate, no estimate",
     _D + timedelta(hours=4), [(_D + timedelta(seconds=1), 90, False), (_D + timedelta(hours=3), 80, False)]),
    ("an odd number of seconds: the midpoint drops the half second",
     _D + timedelta(hours=2), [(_D, 90, False), (_D + timedelta(hours=1, seconds=15), 85, False)]),
    ("29 min 30 s after a charging reading: no rate",
     _D + timedelta(hours=3),
     [(_D - timedelta(minutes=29, seconds=30), 100, True), (_D, 99, False), (_D + timedelta(hours=2), 90, False)]),
    ("30 min 0 s after a charging reading with seconds: a rate",
     _D + timedelta(hours=3),
     [(_D - timedelta(minutes=30) + _S30, 100, True), (_D + _S30, 99, False), (_D + timedelta(hours=2), 90, False)]),
    ("a reading 30 s after now is left out",
     _D + timedelta(hours=3), [(_D, 90, False), (_D + timedelta(hours=3) + _S30, 20, False)]),
    ("a reading at now is kept",
     _D + timedelta(hours=3), [(_D, 90, False), (_D + timedelta(hours=3), 20, False)]),
    ("the latest reading and the order go by the second",
     _D + timedelta(hours=4),
     [(_D + timedelta(hours=3) + _S30, 50, False), (_D + timedelta(hours=3), 60, False), (_D, 90, False)]),
    # now is 11:00 two days later, so the 48 hours reach back to 11:00:00 (that second included)
    ("a midpoint 47 h 59 min 40 s back is used (11:00:20)",
     _D + timedelta(hours=49),
     [(_D - timedelta(seconds=10), 90, False), (_D + timedelta(hours=2, seconds=50), 80, False),
      (_D + timedelta(hours=40), 50, False), (_D + timedelta(hours=48), 45, False)]),
    ("a midpoint exactly 48 hours back is used (11:00:00)",
     _D + timedelta(hours=49),
     [(_D - _S30, 90, False), (_D + timedelta(hours=2) + _S30, 80, False),
      (_D + timedelta(hours=40), 50, False), (_D + timedelta(hours=48), 45, False)]),
    ("a midpoint 48 hours and 1 second back is not (10:59:59)",
     _D + timedelta(hours=49),
     [(_D - _S30, 90, False), (_D + timedelta(hours=2, seconds=28), 80, False),
      (_D + timedelta(hours=40), 50, False), (_D + timedelta(hours=48), 45, False)]),
    ("a pair one second apart: 3600% an hour, at its first second",
     _D + timedelta(hours=3),
     [(_D, 80, False), (_D + timedelta(seconds=1), 79, False), (_D + timedelta(hours=2, seconds=1), 70, False)]),
    ("two readings in the same second keep the given order",
     _D + timedelta(hours=3),
     [(_D + timedelta(seconds=7), 80, False), (_D + timedelta(seconds=7), 79, False),
      (_D + timedelta(hours=2, seconds=7), 70, False)]),
    ("29 min 59 s after a charging reading: no rate",
     _D + timedelta(hours=3),
     [(_D - timedelta(minutes=29, seconds=59), 100, True), (_D, 99, False), (_D + timedelta(hours=2), 90, False)]),
    ("30 min 1 s after a charging reading: a rate",
     _D + timedelta(hours=3),
     [(_D - timedelta(minutes=30, seconds=1), 100, True), (_D, 99, False), (_D + timedelta(hours=2), 90, False)]),
    # now is 13:01, one minute on from "a reading 30 s after now is left out": the same reading counts
    ("a reading 30 s before now is kept",
     _D + timedelta(hours=3, minutes=1), [(_D, 90, False), (_D + timedelta(hours=3) + _S30, 20, False)]),
    ("the latest reading is the later second of its minute",
     _D + timedelta(hours=3, minutes=1),
     [(_D, 90, False), (_D + timedelta(hours=3, seconds=5), 60, False), (_D + timedelta(hours=3, seconds=55), 26, False)]),
    ("a low latest reading in the later second of its minute, with no rate: Charge soon",
     _D + timedelta(hours=3, minutes=1),
     [(_D + timedelta(hours=3, seconds=5), 26, True), (_D + timedelta(hours=3, seconds=55), 25, False)]),
    ("the latest reading has an unknown level: no estimate",
     _D + timedelta(hours=3, minutes=1),
     [(_D, 90, False), (_D + timedelta(hours=3, seconds=5), 60, False), (_D + timedelta(hours=3, seconds=55), None, False)]),
    ("the same log with now in the minute of its two later readings: both are left out",
     _D + timedelta(hours=3),
     [(_D, 90, False), (_D + timedelta(hours=3, seconds=5), 60, False), (_D + timedelta(hours=3, seconds=55), None, False)]),
]

# The cases of both tables whose readings carry seconds and whose answers stay the same when the
# seconds are dropped first: each holds an edge from its far side (30 minutes and a second, exactly 3
# hours), shows that the side of the night goes by the minute, or holds only the order of equal times.
# Every other case with seconds must change (tests/test_scores_golden.py), so it fails for a reader
# that goes by the minute.
BATTERY_SAME_WITHOUT_SECONDS = {
    "seconds: 12:00:30 is still the morning side",
    "seconds: 17:59:30 belongs to no night",
    "seconds: 30 min 1 s after a charging reading",
    "seconds: exactly 3 hours, both on second 30",
    "seconds: two readings in the same second keep the given order",
    "30 min 1 s after a charging reading: a rate",
}


def battery_nights_answer(readings) -> list:
    """battery_stats.nights of one log, as a case of battery_nights.json holds it under "expected"."""
    return [{"day": n["day"].isoformat(), "start": iso_m(n["start"]), "start_pct": n["start_pct"],
             "end": iso_m(n["end"]), "end_pct": n["end_pct"], "rate": n["rate"], "reason": n["reason"]}
            for n in battery_stats.nights(readings)]


def battery_drain_answer(readings, now: datetime) -> dict:
    """battery_stats.drain_rates (midpoints to the second) and battery_stats.projection of one log,
    as a drain case of battery_nights.json holds them."""
    return {"drain_rates": [[t.isoformat(timespec="seconds"), r] for t, r in battery_stats.drain_rates(readings)],
            "projection": battery_stats.projection(readings, now)}


def battery_nights_table() -> dict:
    cases = []
    for name, readings in BATTERY_NIGHTS_CASES:
        cases.append({"name": name, "readings": [[iso_s(t), p, c] for t, p, c in readings],
                      "expected": battery_nights_answer(readings)})
    seen = {n["reason"] for c in cases for n in c["expected"]}
    assert {None, "charging", "rose", "after-charge", "low", "short"} <= seen, seen
    drains = []
    for name, now, readings in BATTERY_DRAIN_CASES:
        drains.append({"name": name, "now": iso_m(now), "readings": [[iso_s(t), p, c] for t, p, c in readings],
                       **battery_drain_answer(readings, now)})
    assert any(len(t) == 19 for c in cases + drains for t, _, _ in c["readings"]), "no reading with seconds"
    names = [c["name"] for c in cases + drains]
    assert len(set(names)) == len(names), "two cases share a name"
    assert BATTERY_SAME_WITHOUT_SECONDS <= set(names), BATTERY_SAME_WITHOUT_SECONDS - set(names)
    return {"about": ABOUT, "cases": cases, "drain_cases": drains}


def score_json(s: dict) -> dict:
    return {"score": s["score"], "parts": [[k, v] for k, v in s["parts"].items()]}


def baseline_checked(metrics_for, d: date, check=check_baseline_portable) -> dict:
    check(metrics_for, d)
    return build_dashboard.day_baseline(metrics_for, d)


def scenario(db, today: date, first: date, last: date, battery_rows, link_rows, nows,
             baseline_check=check_baseline_portable, samples_from: date | None = None,
             with_ranges: bool = False) -> dict:
    """The inputs and expected values for the days first..last. with_ranges adds Readiness's
    normal-range status per day ("ranges" and "range_text"); tools/make_e2e_golden.py leaves it
    out, since its fortnight of data never reaches a range. (tools/make_dashboard_golden.py checks
    the state, method, counts and status line of that fortnight through the phone's database path.)"""
    metrics_for = lambda x: store.day_metrics(db, x)  # noqa: E731
    lo = samples_from or today - timedelta(days=60)
    hi = datetime.combine(today + timedelta(days=3), time())
    samples = {k: [[iso_m(t), v] for t, v in store.series(db, k, datetime.combine(lo, time()), hi)] for k in KINDS}
    sleep = {}
    d = lo
    while d <= today + timedelta(days=2):
        sl = store.sleep_for_day(db, d)
        if sl:
            sleep[d.isoformat()] = {"start": iso_m(sl["start"]), "end": iso_m(sl["end"]),
                                    "stages": [[iso_m(t), s, m] for t, s, m in sl["stages"]]}
        d += timedelta(days=1)

    days = []
    d = first
    while d <= last:
        r, weighted = readiness_with_mean(metrics_for, d)
        check_range_margins({**r["readiness"], "weighted_mean": weighted})
        sl = store.sleep_for_day(db, d)
        bundle = note_facts.compute(db, d)
        ins = scores.insights({**r, "sleep_raw": sl}, body_signals=bundle["facts"]["body_signals"])
        rg = r["readiness"]["ranges"]
        ranges = {"ranges": {k: dict(rg[k]) for k in ("hrv", "resting_hr")}} if with_ranges else {}
        days.append({
            "date": r["date"],
            "metrics": r["metrics"],
            "sleep": score_json(r["sleep"]),
            "activity": score_json(r["activity"]),
            "readiness": {**score_json(r["readiness"]), "calibrating": r["readiness"]["calibrating"],
                          "nights": r["readiness"]["nights"], **ranges},
            **({"range_text": {k: scores.range_text(k, rg[k]) for k in ("hrv", "resting_hr")}} if with_ranges else {}),
            "hypnogram": [list(x) for x in r["hypnogram"]],
            "insights": ins,
            "day_baseline": baseline_checked(metrics_for, d, baseline_check),
            "note": {"bundle": bundle,
                     "plain_sentences": note_facts.plain_sentences(bundle),
                     "body_sentence": note_facts.body_sentence(bundle),
                     "plain_text": note_facts.plain_text(bundle),
                     "fixed_sentence": note_facts.fixed_sentence(bundle)},
        })
        d += timedelta(days=1)

    readings = [(t, p, c) for t, p, c in battery_rows]
    kc = [v for _, v in store.series(db, "calories", datetime.combine(today, time()),
                                     datetime.combine(today + timedelta(days=1), time()))]
    return {
        "about": ABOUT,
        "today": today.isoformat(),
        "inputs": {
            "samples": samples,
            "sleep": sleep,
            "battery": [[iso_m(t), p, c] for t, p, c in readings],
            "link": [[iso_m(t), x] for t, x in link_rows],
        },
        "days": days,
        "battery": {
            "drain_rates": [[t.isoformat(timespec="seconds"), r] for t, r in battery_stats.drain_rates(readings)],
            "projections": [{"now": iso_m(now), **battery_stats.projection(readings, now)} for now in nows],
            "level_labels": [[p, battery_stats.level_label(p)] for p in (None, 0, 1, 5, 6, 10, 55, 100)],
            "link_hours": [[x.isoformat(), h] for x, h in sorted(battery_stats.link_hours_per_day(link_rows).items())],
        },
        "kcal_today": {"small_calories": sum(kc) if kc else None, "kcal": scores.kcal(sum(kc)) if kc else None},
    }


def make_all() -> dict[str, str]:
    out = {}
    with tempfile.TemporaryDirectory() as tmp:
        db = demo_data.build(Path(tmp) / "demo.db", days=21, today=DEMO_TODAY, seed=7)
        rows = [(t, p, c) for t, p, c, _src in store.battery_history(db)]
        t0 = datetime.combine(DEMO_TODAY, time())
        nows = [t0 + timedelta(hours=8)] + [t0 - timedelta(days=k, hours=-20) for k in range(0, 21, 2)]
        data = scenario(db, DEMO_TODAY, DEMO_TODAY - timedelta(days=21), DEMO_TODAY + timedelta(days=1),
                        rows, [], nows, with_ranges=True)
        db.close()
        out["demo.json"] = json.dumps(data, separators=(",", ":")) + "\n"

        db = build_handmade(Path(tmp) / "handmade.db", HANDMADE_TODAY)
        t0 = datetime.combine(HANDMADE_TODAY, time())
        nows = [t0 + timedelta(hours=h) for h in (-80, -70, -50, -47, -30, -26, -20, -1, 0, 6, 7, 8, 9, 30, 40)]
        nows += [t0 + timedelta(hours=8, minutes=33), t0 - timedelta(days=1, hours=5, minutes=46)]
        # "Charge soon" at the 12% and 9% readings (low and under 12 hours; the 30% after them is charging)
        nows += [t0 - timedelta(days=1, hours=9), t0 - timedelta(days=1, hours=7)]
        data = scenario(db, HANDMADE_TODAY, HANDMADE_TODAY - timedelta(days=31), HANDMADE_TODAY + timedelta(days=1),
                        handmade_battery(HANDMADE_TODAY), handmade_link(HANDMADE_TODAY), nows, with_ranges=True)
        db.close()
        out["handmade.json"] = json.dumps(data, separators=(",", ":")) + "\n"
        out["long_nights.json"] = json.dumps(long_nights_scenario(), separators=(",", ":")) + "\n"

        db = build_range(Path(tmp) / "range.db", RANGE_TODAY)
        t0 = datetime.combine(RANGE_TODAY, time())
        first = RANGE_TODAY - timedelta(days=45)
        data = scenario(db, RANGE_TODAY, first, RANGE_TODAY + timedelta(days=1), [], [], [t0 + timedelta(hours=8)],
                        samples_from=first - timedelta(days=40), with_ranges=True)
        db.close()
        check_range_scenario(data)
        out["range.json"] = json.dumps(data, separators=(",", ":")) + "\n"
    out["normal_range.json"] = json.dumps(normal_range_table(), separators=(",", ":")) + "\n"
    out["battery_nights.json"] = json.dumps(battery_nights_table(), separators=(",", ":")) + "\n"
    return out


# The HRV numbers of the normal range come from math.log and math.exp. glibc (where these files
# are made) rounds them correctly, but another C library (Apple's, on a Mac running pytest) may
# round one in the last bit, which changes their repr in the JSON. check_range_margins keeps every
# exact output (states, points' rounding, scores, display text) safe from that; `matches` lets the
# raw HRV numbers differ by the same 1e-12 relative tolerance the Swift golden tests use, so the
# staleness check gives the same answer on every platform.
LIBM_FIELDS = ("m7", "mean", "sd", "half", "avg7", "low", "high", "points")
LIBM_TOLERANCE = 1e-12


def _hrv_ranges(name: str, data: dict) -> list[dict]:
    """The dicts in one golden file that hold log/exp results: each day's HRV status, or each
    HRV case's expected status in normal_range.json."""
    if name == "normal_range.json":
        return [c["expected"] for c in data["cases"] if c["kind"] == "hrv"]
    return [d["readiness"]["ranges"]["hrv"] for d in data.get("days", [])
            if "ranges" in d.get("readiness", {})]


def matches(name: str, have: str, want: str) -> bool:
    """True when the golden file text `have` equals the freshly made `want`, except that the
    normal range's HRV numbers (LIBM_FIELDS) may differ by LIBM_TOLERANCE (relative, and absolute
    near 0, as NormalRangeGoldenTests). Everything else must be identical."""
    if have == want:
        return True
    try:
        a, b = json.loads(have), json.loads(want)
    except ValueError:
        return False
    ra, rb = _hrv_ranges(name, a), _hrv_ranges(name, b)
    if len(ra) != len(rb):
        return False
    for x, y in zip(ra, rb):
        for k in LIBM_FIELDS:
            u, v = x.get(k), y.get(k)
            if isinstance(u, float) and isinstance(v, float) and u != v:
                if abs(u - v) > LIBM_TOLERANCE * max(abs(u), abs(v), 1.0):
                    return False
                x[k] = v                      # equal within the tolerance: compare the rest exactly
    return a == b


def check_range_scenario(data: dict) -> None:
    """range.json must reach what it is for: every state and both learning wordings."""
    seen = {(k, d["readiness"]["ranges"][k]["state"]) for d in data["days"] for k in ("hrv", "resting_hr")}
    want = {("hrv", s) for s in ("below", "within", "above", "learning", "missing")}
    want |= {("resting_hr", s) for s in ("above", "within", "learning", "missing")}
    if not want <= seen:
        raise SystemExit(f"range.json misses {sorted(want - seen)}; change the synthetic data")
    texts = " ".join(t or "" for d in data["days"] for t in d["range_text"].values())
    for part in ("Learning your usual range", "Needs 3 of the last 7 nights", "Until then"):
        if part not in texts:
            raise SystemExit(f"range.json never says {part!r}; change the synthetic data")


def main(argv=None) -> int:
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--check", action="store_true", help="only report whether the files are up to date")
    a = ap.parse_args(argv)
    if sys.version_info < (3, 12):
        print("needs Python 3.12 or later (sum() of floats changed in 3.12)", file=sys.stderr)
        return 2
    files = make_all()
    stale = [name for name, text in files.items()
             if not (OUT / name).exists() or not matches(name, (OUT / name).read_text(encoding="utf-8"), text)]
    if a.check:
        for name in stale:
            print(f"out of date: {OUT / name}")
        return 1 if stale else 0
    OUT.mkdir(parents=True, exist_ok=True)
    for name in stale:                        # an up-to-date file is left as it is (see `matches`)
        (OUT / name).write_text(files[name], encoding="utf-8")
        print(f"wrote {OUT / name}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
