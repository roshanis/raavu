"""The screenshot sample data (tools/make_screenshot_data.py) is synthetic and fills every card of
the phone's dashboard."""
import argparse
import sqlite3
import subprocess
import sys
from datetime import date, datetime, time, timedelta
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT))
sys.path.insert(0, str(ROOT / "tools"))

import battery_stats  # noqa: E402
import build_dashboard  # noqa: E402
import make_screenshot_data as M  # noqa: E402
import store  # noqa: E402

DAY = date(2026, 11, 16)


def test_the_phone_sample_fills_every_card(tmp_path):
    path = tmp_path / "sample-ring.db"
    M.phone_db(DAY, path)
    db = store.connect(str(path))
    data = build_dashboard.build_data(db, DAY, link_csv=False, now=datetime.combine(DAY, time(9)))
    days = data["days"]
    assert len(days) == M.PHONE_DAYS
    today = days[-1]
    assert today["sleep"]["score"] is not None and today["readiness"]["score"] is not None
    assert not today["readiness"]["calibrating"]
    assert today["sleep_window"] and today["stage_totals"]
    assert len([p for p in today["intraday"]["hr"] if p[0] >= today["sleep_window"][0][:13]]) >= 20
    assert all(today["baseline"][k] for k in build_dashboard.BASELINE_KEYS)
    # The hero shot (02-today) shows the vitals strip under the score rings: all four of its values,
    # each with a usual to compare with.
    for k in ("resting_hr", "hrv_night", "temp_night", "spo2_night"):
        assert today["metrics"][k] is not None and today["baseline"][k], k
    # Yesterday is a whole day, for the Activity and Through the day screenshots.
    yesterday = days[-2]
    assert yesterday["intraday"]["steps_hourly"] and yesterday["intraday"]["kcal"]
    # Well past even a Push day's target (120% of 11,000), so its picture shows the sparkle (issue 168).
    assert yesterday["metrics"]["steps"] >= 13_200 and yesterday["readiness"]["score"] >= 70
    # Its walk has a heart rate every 10 minutes, so the same picture shows "Heart rate raised for 1 h 30 m, high for 30 m
    # of it." (RaisedHeartRate: from 40% and 60% of the way from the resting heart rate to 185 bpm).
    own = [(datetime.fromisoformat(t), v) for t, v in db.execute(
        "SELECT ts, value FROM samples WHERE kind = 'hr' AND ts LIKE ? ORDER BY ts", (f"{DAY - timedelta(days=1)}%",))]
    gaps = sorted((b - a).total_seconds() // 60 for (a, _), (b, _) in zip(own, own[1:]))
    assert gaps[(len(gaps) - 1) // 2] <= 10
    rest = yesterday["baseline"]["resting_hr"]["m"]
    walk = [(t, v) for t, v in own if time(17, 30) < t.time() < time(20)]
    assert [t for t, _ in walk] == [datetime.combine(DAY - timedelta(days=1), time(17, 50)) + timedelta(minutes=10 * k) for k in range(12)]
    # The first one follows a long break, so it earns no minutes (RaisedHeartRate) and may not count here.
    share = [(v - rest) / (185 - rest) for _, v in walk[1:]]
    assert (sum(s >= 0.4 for s in share), sum(s >= 0.6 for s in share)) == (9, 3)
    for k in ("stress", "hrv", "temp", "spo2"):
        assert [p for p in yesterday["intraday"][k] if p[0].startswith(str(yesterday["date"]))], k
    # Today ends at the sample sync (07:42): the screenshots are taken at 08:15.
    assert today["intraday"]["hrv"] and today["intraday"]["temp"]
    for k in ("hr", "stress", "hrv", "temp", "spo2"):
        assert all(p[0][:16] <= f"{DAY.isoformat()}T07:42" for p in today["intraday"][k]), k
    # The battery: a log every 3 hours, the latest not a charge, and a time-left estimate.
    assert len(data["battery"]) > 200
    # Two breaks around one lone reading, for the picture of the line stopping at missing days.
    days_read = sorted({p[0][:10] for p in data["battery"]})
    lone = (DAY - timedelta(days=18)).isoformat()
    for back, present in ((21, True), (20, False), (19, False), (17, False), (16, True)):
        assert ((DAY - timedelta(days=back)).isoformat() in days_read) is present, back
    assert sum(1 for p in data["battery"] if p[0].startswith(lone)) == 1
    assert data["battery_rates"]
    # The Ring tab's battery screenshot (09-battery) shows a 3-digit level next to a fast drain, so a
    # level that wraps ("10" over "0") or a "Charge soon" on a full ring shows in the screenshots.
    assert data["battery_label"] == f"{M.LATEST_BATTERY}%" == "100%"
    assert data["battery"][-1][1] == 100
    proj = data["battery_proj"]
    assert 4.5 <= proj["rate_pct_per_h"] <= 5.0
    assert 12 <= proj["hours_left"] < 30          # the old 30-hour rule would have said "Charge soon"
    assert proj["warn"] is False
    db.close()


def test_the_sample_vitals_are_off_their_14_day_average(tmp_path):
    # The Vitals card screenshot must show whole comparison sentences ("5 bpm above your 14-day average
    # 49"), as on a real phone, not only "Same as your 14-day average": that is how a row whose layout
    # squeezed the name on a phone looked fine in the screenshots. Readiness keeps its parts.
    path = tmp_path / "sample-ring.db"
    M.phone_db(DAY, path)
    db = store.connect(str(path))
    today = build_dashboard.build_data(db, DAY, link_csv=False, now=datetime.combine(DAY, time(9)))["days"][-1]
    for k in ("resting_hr", "hrv_night"):
        assert abs(round(today["metrics"][k]) - round(today["baseline"][k]["m"])) >= 3, k
    assert not today["readiness"]["calibrating"]
    db.close()


def test_the_sample_is_the_same_every_time(tmp_path):
    a, b, c = tmp_path / "sample-a.db", tmp_path / "sample-b.db", tmp_path / "sample-c.db"
    M.phone_db(DAY, a)
    M.phone_db(DAY, b)
    M.phone_db(DAY, c, night_end=None)   # no --night-end: the night is not moved
    dump = lambda p: list(sqlite3.connect(p).iterdump())  # noqa: E731
    assert dump(a) == dump(b) == dump(c)
    assert M.sample(DAY) == M.sample(DAY, None)
    # A moved night is the same every time too.
    d, e = tmp_path / "sample-d.db", tmp_path / "sample-e.db"
    M.phone_db(DAY, d, night_end=time(6, 30))
    M.phone_db(DAY, e, night_end=time(6, 30))
    assert dump(d) == dump(e) != dump(a)


@pytest.mark.parametrize("name", ["ring.db", "ring-2026-11-16.db", "copy.db", "sample-ring.sqlite", "notsample-x.db"])
def test_never_writes_a_database_that_is_not_a_sample(tmp_path, name):
    # demo_data.build deletes what is at the path first: a real database or a Mac backup must survive.
    path = tmp_path / name
    path.write_bytes(b"real data")
    with pytest.raises(SystemExit):
        M.phone_db(DAY, path)
    assert path.read_bytes() == b"real data"


def test_a_sample_is_written_again_in_place(tmp_path):
    path = tmp_path / "sample-ring.db"
    M.phone_db(DAY, path)
    M.phone_db(DAY, path)   # the screenshots job writes it again on every run
    assert store.connect(str(path)).execute("SELECT COUNT(*) FROM battery_log").fetchone()[0] > 0


# ---------------------------------------------------------------- --night-end

def _rows(path, sql, *args):
    db = sqlite3.connect(path)
    try:
        return db.execute(sql, args).fetchall()
    finally:
        db.close()


def _overnight_hr(path, night):
    """The heart rate the app's night chart shows: from the start of the night's first hour to its end
    (RingScores' overnightHR)."""
    hour_start = night["start"].replace(minute=0)
    return [(datetime.fromisoformat(t), v) for t, v in _rows(
        path, "SELECT ts, value FROM samples WHERE kind = 'hr' AND ts >= ? AND ts <= ? ORDER BY ts",
        hour_start.isoformat(timespec="minutes"), night["end"].isoformat(timespec="minutes"))]


@pytest.fixture(scope="module")
def default_sample(tmp_path_factory):
    path = tmp_path_factory.mktemp("default") / "sample-ring.db"
    M.phone_db(DAY, path)
    return path


@pytest.mark.parametrize("end", ["06:10", "06:30", "06:50", "07:10", "07:42", "05:00"])
def test_night_end_moves_the_night_as_a_whole(tmp_path, default_sample, end):
    path = tmp_path / "sample-ring.db"
    M.phone_db(DAY, path, night_end=M.night_end_arg(end))
    db, base_db = store.connect(str(path)), store.connect(str(default_sample))
    night, base = store.sleep_for_day(db, DAY), store.sleep_for_day(base_db, DAY)
    db.close()
    base_db.close()
    # It ends where asked, with the same length and the same stages at the same places in it.
    assert night["end"] == datetime.combine(DAY, time.fromisoformat(end))
    assert night["end"] - night["start"] == base["end"] - base["start"]
    assert [(t - night["start"], s, m) for t, s, m in night["stages"]] == \
        [(t - base["start"], s, m) for t, s, m in base["stages"]]
    # The heart rate the night chart shows lies inside the night: it starts with the night, never runs
    # past its end, and has as many readings as the unmoved night's.
    hr, base_hr = _overnight_hr(path, night), _overnight_hr(default_sample, base)
    assert hr[0][0] == night["start"] and hr[-1][0] <= night["end"]
    assert len(hr) == len(base_hr) >= 20
    # The Mac's view of the day agrees.
    data = build_dashboard.build_data(store.connect(str(path)), DAY, link_csv=False,
                                      now=datetime.combine(DAY, time(9)))
    window = data["days"][-1]["sleep_window"]
    assert window[0][:16] == night["start"].isoformat(timespec="minutes")
    assert window[1][:16] == night["end"].isoformat(timespec="minutes")


def test_night_end_leaves_the_rest_of_the_sample(tmp_path, default_sample):
    path = tmp_path / "sample-ring.db"
    M.phone_db(DAY, path, night_end=time(7, 10))
    a, b = str(default_sample), str(path)
    for table in ("battery_log", "sync_runs", "raw_packets", "link_log", "morning_notes"):
        assert _rows(a, f"SELECT * FROM {table} ORDER BY 1, 2") == _rows(b, f"SELECT * FROM {table} ORDER BY 1, 2"), table
    others = "SELECT * FROM samples WHERE kind NOT IN ('hr', 'hrv') ORDER BY kind, ts"
    assert _rows(a, others) == _rows(b, others)
    # The other nights, and every heart rate before the sample day's night (moved or not).
    nights = "SELECT * FROM sleep_sessions WHERE wake_day != ? ORDER BY start"
    assert _rows(a, nights, DAY.isoformat()) == _rows(b, nights, DAY.isoformat())
    stages = "SELECT * FROM sleep_stages WHERE session < ? ORDER BY session, ts"
    assert _rows(a, stages, "2026-11-15T12:00") == _rows(b, stages, "2026-11-15T12:00")
    before = "SELECT * FROM samples WHERE kind = 'hr' AND ts < ? ORDER BY ts"
    assert _rows(a, before, "2026-11-15T22:59") == _rows(b, before, "2026-11-15T22:59")
    # HRV: the same readings at the same times; only the ones inside the night that moved off the
    # 14-day average (off_the_average) differ, by exactly HRV_SHIFT.
    hrv = "SELECT ts, value FROM samples WHERE kind = 'hrv' ORDER BY ts"
    pa, pb = _rows(a, hrv), _rows(b, hrv)
    assert [t for t, _ in pa] == [t for t, _ in pb]
    assert {abs(va - vb) for (_, va), (_, vb) in zip(pa, pb)} <= {0, M.HRV_SHIFT}


def test_today_json_with_night_end_moves_only_the_night():
    moved, base = M.sample(DAY, time(6, 30)), M.sample(DAY)
    assert moved["days"][-1]["sleep_window"] == ["2026-11-15T23:54", "2026-11-16T06:30"]
    assert base["days"][-1]["sleep_window"] == ["2026-11-15T22:59", "2026-11-16T05:35"]
    assert moved["days"][-1]["asleep_minutes"] == base["days"][-1]["asleep_minutes"]
    assert moved["days"][:-1] == base["days"][:-1]


@pytest.mark.parametrize("text", ["07:43", "08:15", "23:00"])
def test_night_end_after_the_sample_sync_is_refused(tmp_path, text):
    with pytest.raises(argparse.ArgumentTypeError, match="must end at 07:42 or earlier"):
        M.night_end_arg(text)
    late = time.fromisoformat(text)
    with pytest.raises(SystemExit):
        M.phone_db(DAY, tmp_path / "sample-ring.db", night_end=late)
    assert not (tmp_path / "sample-ring.db").exists()
    with pytest.raises(SystemExit):
        M.sample(DAY, late)


@pytest.mark.parametrize("text", ["7:10", "06:60", "24:00", "0630", "06:30:00", ""])
def test_night_end_must_be_hh_mm(text):
    with pytest.raises(argparse.ArgumentTypeError, match="use HH:MM"):
        M.night_end_arg(text)


def test_the_tool_says_why_it_refuses_a_night_end(tmp_path):
    out = tmp_path / "today.json"
    r = subprocess.run([sys.executable, str(ROOT / "tools" / "make_screenshot_data.py"), "--day", DAY.isoformat(),
                        "--out", str(out), "--night-end", "07:50"], capture_output=True, text=True)
    assert r.returncode == 2
    assert "the sample's sync is at 07:42" in r.stderr and "07:42 or earlier" in r.stderr
    assert not out.exists()


def test_a_later_sample_sync_carries_todays_steps_to_that_time(tmp_path):
    """--sync, for the afternoon and evening pictures of Today's four moments: today's readings run to
    that time, steps included (demo_data ends them at 15:00), and nothing is later."""
    last = {}
    for name, sync in [("sample-a.db", None), ("sample-b.db", time(14, 2)), ("sample-c.db", time(20, 18))]:
        M.phone_db(DAY, tmp_path / name, sync=sync)
        db = sqlite3.connect(tmp_path / name)
        last[name] = db.execute("SELECT max(ts) FROM samples WHERE kind = 'steps'").fetchone()[0]
        latest = db.execute("SELECT max(ts) FROM samples").fetchone()[0]
        db.close()
        assert latest[11:16] <= (sync or M.SYNC_TIME).strftime("%H:%M")
    assert [v[11:16] for v in last.values()] == ["07:30", "14:00", "20:15"]


# ---------------------------------------------------------------- --nights and --off-night
def _today(path):
    db = store.connect(str(path))
    days = build_dashboard.build_data(db, DAY, link_csv=False, now=datetime.combine(DAY, time(9)))["days"]
    db.close()
    return len(days), days[-1]


def test_someone_new_has_only_their_own_nights(tmp_path):
    """For the pictures of the count of nights learned on Today (issue 240)."""
    for nights, calibrating in ((3, True), (20, False)):
        path = tmp_path / f"sample-{nights}.db"
        M.phone_db(DAY, path, nights=nights)
        days, today = _today(path)
        first = (DAY - timedelta(days=nights - 1)).isoformat()
        db = sqlite3.connect(path)
        wake_day, start = db.execute("SELECT wake_day, start FROM sleep_sessions ORDER BY start").fetchone()
        assert wake_day == first and db.execute("SELECT min(ts) FROM samples").fetchone()[0] >= start
        db.close()
        assert days == nights and today["readiness"]["score"] is not None
        assert today["readiness"]["calibrating"] is calibrating
        for kind in ("hrv", "resting_hr"):
            status = today["readiness"]["ranges"][kind]
            assert status["state"] == "learning" and status["recent_nights"] + status["baseline_nights"] == nights


def test_an_off_night_under_a_high_score(tmp_path):
    """For the picture of what held the score up (issue 241): a short night, a higher heart rate and a lower HRV, while
    the 7-night averages stay in the usual range."""
    path = tmp_path / "sample-off.db"
    M.phone_db(DAY, path, off_night=True)
    days, today = _today(path)
    M.phone_db(DAY, tmp_path / "sample-usual.db")
    asleep = {k: sum(m for stage, m in t["stage_totals"].items() if stage != "awake")
              for k, t in (("off", today), ("usual", _today(tmp_path / "sample-usual.db")[1]))}
    assert days == M.PHONE_DAYS and asleep["off"] <= asleep["usual"] - 45
    rest, hrv = today["baseline"]["resting_hr"], today["baseline"]["hrv_night"]
    assert today["metrics"]["resting_hr"] > rest["m"] + rest["sd"] and today["metrics"]["hrv_night"] < hrv["m"] - hrv["sd"]
    assert today["readiness"]["score"] >= 85
    assert {today["readiness"]["ranges"][k]["state"] for k in ("hrv", "resting_hr")} == {"within"}


def test_the_pictures_use_these_nights():
    script = (ROOT / "tools" / "ios_screenshots.sh").read_text(encoding="utf-8")
    assert 'for sample in "first-days --nights 3" "third-week --nights 20" "off-night --off-night"; do' in script
    assert 'DEMO_DB="$DATA/sample-$name.db" shot "02b-$name-$look"' in script
    assert 'DEMO_DB="$DATA/sample-third-week.db" shot "02c-third-week-largest-$look"' in script
