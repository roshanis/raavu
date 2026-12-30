"""Write sample data for screenshots of the iPhone app (the screenshots job in ci.yml).

    python tools/make_screenshot_data.py --day 2026-11-16 --out /tmp/today.json [--db /tmp/ring-sample.db]

--out writes a sample today.json (the Mac's summary). --db also writes a sample phone database
(the Mac's schema, which the phone uses too): 30 days of demo_data.py with a finer overnight heart
rate and a battery log every 3 hours, so every card of the phone's dashboard has data. Today ends at
the sample sync (07:42, as in RingSyncModel's sample mode), so the screenshots, taken at 08:15, never
show readings from later in the day; yesterday is a whole day.

--night-end HH:MM moves the sample day's night as a whole (its start, end and stages, and the heart
rate from its start on) so that it ends at that time, for screenshots of the night charts' time axis.
The night keeps its length and stages. It must end by the sample sync (07:42). Without it the night
stays where demo_data.py puts it.

--nights N writes a database with only the last N nights, as for a person who began that many mornings ago
(the count of nights learned on Today). --off-night makes the sample day's night one where everything was off, a short
one with a higher heart rate and a lower HRV, under a Readiness that is still high (what held it up).

Synthetic demo data only (demo_data.py and a seeded random generator), never a real ring. The
morning note is a made-up example built from those demo numbers, so the screenshot shows what a
note card looks like.
"""
import argparse
import json
import random
import re
import sys
import tempfile
from datetime import date, datetime, time, timedelta
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "reference"))

import build_dashboard as B  # noqa: E402
import demo_data  # noqa: E402
import store  # noqa: E402


def sample(day: date, night_end: time | None = None) -> dict:
    with tempfile.TemporaryDirectory() as d:
        demo_data.build(Path(d) / "demo.db", today=day)
        db = store.connect(str(Path(d) / "demo.db"))
        if night_end is not None:
            move_night(db, day, night_end)
        data = B.build_data(db, day, link_csv=False, now=datetime.combine(day, time(8, 2)))
        db.close()
    p = B.today_payload(data)
    p["generated_at"] = f"{day.isoformat()}T08:02"
    last = p["days"][-1] if p["days"] else {}
    asleep = hm(last.get("asleep_minutes"))
    parts = []
    if asleep:
        parts.append(f"Your ring recorded {asleep} of sleep last night.")
    if last.get("readiness") is not None:
        parts.append(f"Readiness is {last['readiness']} this morning.")
    parts.append("A steady day looks fine. A short walk after lunch would help you reach your step goal.")
    p["note"] = {"day": day.isoformat(), "text": " ".join(parts), "author": "claude", "newer_data": False}
    return p


PHONE_DAYS = 30
# The sample sync time, the same as RingSyncModel.loadDemo: nothing on the sample day is later.
SYNC_TIME = time(7, 42)
# The sample sync's battery level, the same as RingSyncModel.loadDemo, and the last two days' drain
# in % an hour.
LATEST_BATTERY = 100
FAST_DRAIN = 4.7


def phone_db(day: date, path: Path, seed: int = 11, night_end: time | None = None,
             sync: time | None = None, nights: int = PHONE_DAYS, off_night: bool = False) -> None:
    """A synthetic phone database for the dashboard screenshots. Nothing comes from a real ring.

    demo_data.build deletes whatever is at `path` first, so only a sample's own name is accepted
    ("sample-<name>.db"): never ring.db, a Mac backup (ring-YYYY-MM-DD.db) or any other database.
    With `night_end`, the sample day's night is moved to end then (`move_night`) before the finer
    overnight heart rate is made for it. With `sync`, today's readings run to that time and not to
    07:42 (the afternoon and evening pictures of Today's four moments, RingSyncModel.loadDemo); the
    battery log stays as it is. `nights` and `off_night` as in the tool's own help.
    """
    path = Path(path)
    if not (path.name.startswith("sample-") and path.suffix == ".db"):
        raise SystemExit(f"refusing to write sample data to {path.name}: the name must be sample-<name>.db")
    if night_end is not None:
        check_night_end(night_end)
    db = demo_data.build(path, days=nights, today=day)
    if night_end is not None:
        move_night(db, day, night_end)
    rnd = random.Random(seed)
    for i in range(nights):
        sl = store.sleep_for_day(db, day - timedelta(days=i))
        if not sl:
            continue
        # A heart rate every 10 minutes through the night, dipping in the middle of the night.
        span = int((sl["end"] - sl["start"]).total_seconds() // 60)
        base = rnd.randint(55, 59)
        rows = []
        for k in range(0, span, 10):
            x = k / max(span, 1)
            rows.append((sl["start"] + timedelta(minutes=k), base - round(7 * (1 - abs(2 * x - 1))) + rnd.randint(-1, 2)))
        store.upsert_series(db, "hr", rows)
    if off_night:
        make_off_night(db, day)
    else:
        off_the_average(db, day)
    # An evening walk yesterday: the Activity card's picture shows a day well past its step target (issue 168).
    walk = datetime.combine(day - timedelta(days=1), time(18, 0))
    store.upsert_steps(db, [(walk + timedelta(minutes=15 * q), 900, 18000, 640) for q in range(6)])
    # Its heart rate every 10 minutes, from 17:50 on, for the same card's line about a raised heart rate.
    store.upsert_series(db, "hr", [(walk + timedelta(minutes=10 * k), bpm) for k, bpm in
                                   enumerate((78, 88, 116, 121, 124, 138, 141, 137, 122, 118, 114, 84), start=-1)])
    # Today so far: demo_data writes the whole day, but the sample sync was at 07:42.
    if sync is not None:
        # demo_data ends today's steps at 15:00: carry them on to a later sample sync, a quarter hour at
        # a time, with the same made-up range as every other day.
        t = datetime.combine(day, time(15, 0))
        late = []
        while t <= datetime.combine(day, sync):
            late.append((t, rnd.randint(0, 420), rnd.randint(2000, 9000), rnd.randint(0, 300)))
            t += timedelta(minutes=15)
        if late:
            store.upsert_steps(db, late)
    cutoff = datetime.combine(day, sync or SYNC_TIME).isoformat(timespec="minutes")
    db.execute("DELETE FROM samples WHERE ts > ?", (cutoff,))   # this sample file only
    # A battery log every 3 hours, built backwards from this morning's sync. The latest reading is 100%
    # off the charger (the level the sample sync reports), right after an overnight charge, and the last
    # two days drained fast (about 4.7% an hour), so the Ring tab
    # shows a 3-digit level next to a high drain and about 21 hours left: the screenshots catch a level
    # that wraps or a "Charge soon" on a full ring. Before that, about 1% an hour, charged when it got low.
    db.execute("DELETE FROM battery_log")   # this sample file only: demo_data's daily readings
    start = datetime.combine(day - timedelta(days=nights), SYNC_TIME)
    t = datetime.combine(day, SYNC_TIME)
    store.add_battery(db, t, LATEST_BATTERY, False, "sync")
    t -= timedelta(hours=3)
    store.add_battery(db, t, 100, True, "sync")
    t -= timedelta(hours=3)
    fast_until = datetime.combine(day, SYNC_TIME) - timedelta(hours=48)
    level = 20.0
    while t >= start:
        if level >= 99:
            store.add_battery(db, t, 100, True, "sync")
            level = 20 + rnd.random() * 6
        else:
            store.add_battery(db, t, int(round(level)), False, "sync")
        t -= timedelta(hours=3)
        level += 3 * FAST_DRAIN if t >= fast_until else 3 * (0.9 + rnd.random() * 0.4)
    # No reading for whole days about three weeks back, with one lone reading in between: the level chart
    # breaks its line twice and draws the lone reading as a dot.
    lone = datetime.combine(day - timedelta(days=18), time(12, 0))
    gap = (datetime.combine(day - timedelta(days=20), time(0)), datetime.combine(day - timedelta(days=16), time(0)))
    db.execute("DELETE FROM battery_log WHERE ts >= ? AND ts < ?", tuple(g.isoformat(timespec="minutes") for g in gap))
    if lone > start:
        store.add_battery(db, lone, 64, False, "sync")
    db.commit()
    db.close()


# Last night's resting heart rate and HRV on the sample day, moved away from the 14-day average by a
# few points, so the Vitals card's comparison lines are whole sentences ("5 bpm above your 14-day
# average 49", "6 ms above your 14-day average 42") as on a real phone, not "Same as your 14-day
# average". Small enough that the 7-night averages stay inside the normal range (Readiness unchanged).
RHR_SHIFT = 4
HRV_SHIFT = 6


def off_the_average(db, day: date) -> None:
    """Raise every heart rate and HRV reading in the sample day's sleep window (this sample file only)."""
    sl = store.sleep_for_day(db, day)
    if not sl:
        return
    for kind, shift in (("hr", RHR_SHIFT), ("hrv", HRV_SHIFT)):
        rows = store.series(db, kind, sl["start"], sl["end"])
        store.upsert_series(db, kind, [(t, v + shift) for t, v in rows])


# The off night: about this much shorter, and last night's heart rate and HRV this far from the average. Small enough that
# the 7-night averages stay inside the normal range.
OFF_NIGHT_MINUTES = 60
OFF_NIGHT_SHIFTS = (("hr", 6), ("hrv", -4))


def make_off_night(db, day: date) -> None:
    """Make the sample day's night start later, by its first stages, with a higher heart rate and a lower HRV in it (this
    sample file only)."""
    sl = store.sleep_for_day(db, day)
    if not sl:
        return
    cut = sl["start"] + timedelta(minutes=OFF_NIGHT_MINUTES)
    stages = [s for s in sl["stages"] if s[0] >= cut]
    old = sl["start"].isoformat(timespec="minutes")
    with db:
        db.execute("DELETE FROM sleep_stages WHERE session = ?", (old,))
        db.execute("DELETE FROM sleep_sessions WHERE start = ?", (old,))
    store.upsert_sleep(db, [{"start": stages[0][0], "end": sl["end"], "stages": stages}])
    for kind, shift in OFF_NIGHT_SHIFTS:
        store.upsert_series(db, kind, [(t, v + shift) for t, v in store.series(db, kind, sl["start"], sl["end"])])


def check_night_end(end: time) -> time:
    """A night on the sample day can end at the sample sync (07:42) at the latest: the sample has no
    readings after it, and the screenshots are taken at 08:15."""
    if end > SYNC_TIME:
        raise SystemExit(f"--night-end {end:%H:%M}: the sample's sync is at {SYNC_TIME:%H:%M} (the screenshots "
                         f"are taken at 08:15), so its night must end at {SYNC_TIME:%H:%M} or earlier")
    return end


def night_end_arg(text: str) -> time:
    """--night-end HH:MM, 24-hour, at the sample sync (07:42) or earlier."""
    m = re.fullmatch(r"([01]\d|2[0-3]):([0-5]\d)", text)
    if not m:
        raise argparse.ArgumentTypeError(f"{text!r} is not a time: use HH:MM, for example 06:30")
    try:
        return check_night_end(time(int(m.group(1)), int(m.group(2))))
    except SystemExit as e:
        raise argparse.ArgumentTypeError(str(e)) from None


def move_night(db, day: date, end: time) -> None:
    """Move the sample day's night as a whole so that it ends at `end` on `day`: its start, end and
    every stage by the same amount, and every heart-rate reading from its start on (demo_data's
    readings for that night), so they keep their place in it. This sample file only."""
    check_night_end(end)
    sl = store.sleep_for_day(db, day)
    if not sl:
        raise SystemExit(f"no night on {day} to move")
    shift = datetime.combine(day, end) - sl["end"]
    start, stop = sl["start"] + shift, sl["end"] + shift
    old = sl["start"].isoformat(timespec="minutes")
    others = db.execute("SELECT start FROM sleep_sessions WHERE start != ? AND start < ? AND end > ?",
                        (old, stop.isoformat(timespec="minutes"), start.isoformat(timespec="minutes"))).fetchall()
    if others:
        raise SystemExit(f"--night-end {end:%H:%M}: the moved night would overlap the night before")
    hr = db.execute("SELECT ts, value FROM samples WHERE kind = 'hr' AND ts >= ?", (old,)).fetchall()
    with db:
        db.execute("DELETE FROM samples WHERE kind = 'hr' AND ts >= ?", (old,))   # this sample file only
        db.execute("DELETE FROM sleep_stages WHERE session = ?", (old,))
        db.execute("DELETE FROM sleep_sessions WHERE start = ?", (old,))
    store.upsert_sleep(db, [{"start": start, "end": stop,
                             "stages": [(t + shift, stage, m) for t, stage, m in sl["stages"]]}])
    store.upsert_series(db, "hr", [(datetime.fromisoformat(t) + shift, v) for t, v in hr])


def hm(minutes):
    if minutes is None:
        return None
    return f"{minutes // 60}h {minutes % 60:02d}m"


if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    ap.add_argument("--day", type=date.fromisoformat, default=date.today())
    ap.add_argument("--out", required=True)
    ap.add_argument("--db", default=None, help="also write a sample phone database here (named sample-<name>.db)")
    ap.add_argument("--night-end", type=night_end_arg, default=None, metavar="HH:MM",
                    help="move the sample day's night so that it ends at this time (07:42 at the latest)")
    ap.add_argument("--sync", type=time.fromisoformat, default=None, metavar="HH:MM",
                    help="today's readings in the database run to this time (07:42 without it)")
    ap.add_argument("--nights", type=int, default=PHONE_DAYS, choices=range(2, PHONE_DAYS + 1), metavar="N",
                    help=f"the database holds only the last N nights (2 to {PHONE_DAYS})")
    ap.add_argument("--off-night", action="store_true",
                    help="last night in the database was short, with a higher heart rate and a lower HRV")
    a = ap.parse_args()
    Path(a.out).write_text(json.dumps(sample(a.day, a.night_end), indent=1, default=str) + "\n")
    print(f"wrote {a.out}")
    if a.db:
        phone_db(a.day, Path(a.db), night_end=a.night_end, sync=a.sync, nights=a.nights, off_night=a.off_night)
        print(f"wrote {a.db}")
