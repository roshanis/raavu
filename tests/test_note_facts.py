"""Morning note: facts, the plain note and the morning_notes table.
All data here is made up."""
import itertools
import json
import re
import sqlite3
from datetime import date, datetime, time, timedelta

import pytest

import demo_data
import note_facts as nf
import store

# Health words. The plain note must never contain one.
MEDICAL = re.compile(
    r"(?<![A-Za-z])(?:diagnos\w*|diseases?|disorders?|illness\w*|ill|sick\w*|infect\w*|fevers?|feverish|covid|flu|"
    r"influenza|cold|virus\w*|viral|apnea|apnoea|insomnia|hypertens\w*|hypotens\w*|arrhythm\w*|afib|atrial|"
    r"tachycard\w*|bradycard\w*|hypox\w*|oxygen|spo2|saturation|heart|cardi\w*|pulse|hrv|variability|blood|"
    r"pressure|temperature|temp|thermo\w*|symptoms?|conditions?|medic\w*|drugs?|pills?|doses?|dosage|"
    r"supplements?|melatonin|caffeine|coffee|alcohol|drinks?|drinking|doctors?|physicians?|gp|clinic\w*|"
    r"hospital\w*|emergenc\w*|treat\w*|therap\w*|cure\w*|prescri\w*|depress\w*|anxi\w*|mental|stress\w*|"
    r"strain\w*|recover\w*|deep|rem|light sleep|stages?|weight|diet\w*|risks?|risky|danger\w*|warning\w*|"
    r"concern\w*|worr\w*|alarm\w*|serious|urgent\w*|consult\w*|health\w*|immune|inflamm\w*|body|bodies)"
    r"(?![A-Za-z])", re.IGNORECASE)

T6 = ("Your ring's overnight readings were a little different from your usual. "
      "If you feel like it, take today a bit easier.")


# ---------------------------------------------------------------- helpers

def _db(tmp_path, name="ring-test.db"):
    return store.connect(str(tmp_path / name))


def add_night(db, wake: date, bed: str, minutes: int):
    """A sleep record that starts at `bed` (the evening before `wake` if bed is
    12:00 or later) and lasts `minutes`. Returns the start."""
    h, m = map(int, bed.split(":"))
    day = wake - timedelta(days=1) if h >= 12 else wake
    start = datetime.combine(day, time(h, m))
    end = start + timedelta(minutes=minutes)
    assert end.date() == wake
    store.upsert_sleep(db, [{"start": start, "end": end, "stages": []}])
    return start


def add_steps(db, d: date, n: int):
    store.upsert_steps(db, [(datetime.combine(d, time(12)), n, 0, 0)])


def add_body(db, start: datetime, rhr: float, temp: float):
    t = start + timedelta(minutes=30)
    store.upsert_series(db, "hr", [(t, rhr)])
    store.upsert_series(db, "temp", [(t, temp)])


def add_prior(db, today: date, n: int, bed="23:00", minutes=435, body=None):
    """n valid prior nights on wake days today-1 ... today-n."""
    for i in range(1, n + 1):
        s = add_night(db, today - timedelta(days=i), bed, minutes)
        if body:
            add_body(db, s, *body)


DAY_A = date(2026, 11, 15)
DAY_B = date(2026, 12, 4)


def db_a(tmp_path):
    db = _db(tmp_path, "a.db")
    add_night(db, DAY_A, "23:52", 415)
    add_steps(db, DAY_A - timedelta(days=1), 6912)
    return db


def db_b(tmp_path):
    db = _db(tmp_path, "b.db")
    # The baseline is the newest 14 of the 19 nights: offsets -6 ... 6 and one more 0, so both
    # medians fall exactly on offset 0. The five older nights are far off and must not count.
    newest = [3, -6, 0, 5, -2, 1, -4, 6, 0, -1, 2, -5, 4, -3]
    older = [40, -40, 50, -50, 60]
    for i, k in enumerate(newest + older, start=1):
        bed_k = (newest + older)[(i * 5) % 14] if i <= 14 else -k
        bed = (datetime.combine(DAY_B, time(23, 35)) + timedelta(minutes=bed_k)).strftime("%H:%M")
        add_night(db, DAY_B - timedelta(days=i), bed, 435 + 3 * k)
    for i in range(2, 16):
        add_steps(db, DAY_B - timedelta(days=i), 8000)
    add_steps(db, DAY_B - timedelta(days=1), 7940)
    add_night(db, DAY_B, "01:55", 290)
    return db


BUNDLE_A = {
    "day": "2026-11-15",
    "facts": {"data_stage": "learning", "last_night": "recorded", "short_night": False,
              "night_length_vs_usual": None, "bedtime_vs_usual": None,
              "steps_yesterday": "recorded", "steps_yesterday_vs_usual": None,
              "body_signals": False, "suggestion": "none"},
    "values": {"bedtime": "23:52", "wake_time": "06:47", "night_length": "6h 55m", "steps_yesterday": "6,912 steps"},
    "local": {"baseline_nights": 0, "nights_recorded": 1, "nights_recorded_text": "1 night from the last four weeks, counting last night",
              "body_inputs": None},
}
FACTS_B = {"data_stage": "settled", "last_night": "recorded", "short_night": True,
           "night_length_vs_usual": "shorter", "bedtime_vs_usual": "later",
           "steps_yesterday": "recorded", "steps_yesterday_vs_usual": "about the same",
           "body_signals": False, "suggestion": "earlier_night"}
VALUES_B = {"bedtime": "01:55", "wake_time": "06:45", "night_length": "4h 50m", "usual_night_length": "7h 15m",
            "usual_bedtime": "23:35", "steps_yesterday": "7,940 steps"}
PLAIN_A = "Your ring's sleep record last night was 6h 55m, from 23:52 to 06:47. Yesterday the ring counted 6,912 steps."
FIXED_A = ("The ring is still learning your normal: it has 1 night from the last four weeks, counting last night. "
           "Comparisons with your usual start once there are 7 nights before last night, and settle at 14.")
PLAIN_B = ("Your ring's sleep record last night was 4h 50m, from 01:55 to 06:45. That is a short night, and shorter "
           "than your usual 7h 15m. You went to sleep later than your usual 23:35. Yesterday the ring counted "
           "7,940 steps, about your usual. An earlier night tonight may help.")
# Recorded once from this implementation (demo_data.build with today=2026-03-14). Guards determinism.
DEMO_PLAIN = ("Your ring's sleep record last night was 6h 36m, from 22:59 to 05:35. That is shorter than your usual "
              "7h 26m. Yesterday the ring counted 11,860 steps, about your usual. An earlier night tonight may help.")


# ---------------------------------------------------------------- tests 1 to 3: examples and demo

def test_fmt_length():
    assert nf.fmt_length(415) == "6h 55m"
    assert nf.fmt_length(0) == "0h 00m"
    assert nf.fmt_length(605) == "10h 05m"


def test_example_a_bundle(tmp_path):                       # 1
    b = nf.compute(db_a(tmp_path), DAY_A)
    assert b == BUNDLE_A


def test_example_b_facts_and_values(tmp_path):             # 2
    b = nf.compute(db_b(tmp_path), DAY_B)
    assert b["facts"] == FACTS_B
    assert b["values"] == VALUES_B
    assert b["day"] == "2026-12-04"
    assert b["local"]["baseline_nights"] == 19
    assert b["local"]["nights_recorded"] == 20
    assert b["local"]["nights_recorded_text"] == "20 nights from the last four weeks, counting last night"


def test_demo_golden(tmp_path):                            # 3
    today = date(2026, 3, 14)
    db = demo_data.build(tmp_path / "demo.db", today=today)
    b = nf.compute(db, today)
    assert b["facts"]["data_stage"] == "settled"
    assert b["facts"]["last_night"] == "recorded"
    assert nf.plain_text(b) == DEMO_PLAIN
    assert nf.fixed_sentence(b) == ""
    db2 = demo_data.build(tmp_path / "demo2.db", today=today)
    assert nf.compute(db2, today) == b


def test_compute_reads_the_same_values_as_day_metrics(tmp_path):
    today = date(2026, 3, 14)
    db = demo_data.build(tmp_path / "demo.db", today=today)
    for i in range(0, 22):
        d = today - timedelta(days=i)
        dm = store.day_metrics(db, d)
        assert nf._steps(db, d) == dm["steps"]
        n = nf._night(db, d)
        if n:
            rhr, temp = nf._night_body(db, n)
            assert rhr == dm["resting_hr"]
            assert temp == dm["temp_night"]


def test_compute_has_no_side_effects(tmp_path):
    db = db_b(tmp_path)
    before = db.total_changes
    nf.compute(db, DAY_B)
    assert db.total_changes == before


# ---------------------------------------------------------------- test 4: stage gates

@pytest.mark.parametrize("n,stage", [(0, "learning"), (6, "learning"), (7, "early"), (13, "early"),
                                     (14, "settled"), (20, "settled")])
def test_stage_gates(tmp_path, n, stage):
    db = _db(tmp_path)
    today = DAY_B
    add_prior(db, today, n)
    add_night(db, today, "23:00", 300)           # short, so every comparison would exist outside learning
    for i in range(1, 16):
        add_steps(db, today - timedelta(days=i), 8000)
    b = nf.compute(db, today)
    f = b["facts"]
    assert f["data_stage"] == stage
    assert b["local"]["baseline_nights"] == n
    if stage == "learning":
        assert f["night_length_vs_usual"] is None
        assert f["bedtime_vs_usual"] is None
        assert f["steps_yesterday_vs_usual"] is None
        assert "usual_night_length" not in b["values"] and "usual_bedtime" not in b["values"]
        assert "usual" not in nf.plain_sentences(b)
    else:
        assert f["night_length_vs_usual"] == "shorter"
        assert f["bedtime_vs_usual"] == "about the same"
        assert f["steps_yesterday_vs_usual"] == "about the same"


def test_baseline_uses_newest_fourteen(tmp_path):
    db = _db(tmp_path)
    today = DAY_B
    for i in range(1, 15):
        add_night(db, today - timedelta(days=i), "23:00", 420)
    for i in range(15, 29):
        add_night(db, today - timedelta(days=i), "21:00", 600)
    add_night(db, today - timedelta(days=29), "21:00", 600)   # outside the window
    add_night(db, today, "23:00", 420)
    b = nf.compute(db, today)
    assert b["local"]["baseline_nights"] == 28
    assert b["values"]["usual_night_length"] == "7h 00m"
    assert b["values"]["usual_bedtime"] == "23:00"


# ---------------------------------------------------------------- test 5: boundaries

@pytest.mark.parametrize("minutes,word", [(391, "about the same"), (390, "shorter"), (479, "about the same"),
                                          (480, "longer")])
def test_length_boundaries(tmp_path, minutes, word):
    db = _db(tmp_path)
    add_prior(db, DAY_B, 7, minutes=435)
    add_night(db, DAY_B, "23:00", minutes)
    assert nf.compute(db, DAY_B)["facts"]["night_length_vs_usual"] == word


@pytest.mark.parametrize("usual,tonight,word", [("23:50", "00:20", "about the same"), ("23:30", "00:15", "later"),
                                                ("23:30", "00:14", "about the same"), ("00:30", "23:45", "earlier"),
                                                ("00:30", "23:46", "about the same")])
def test_bedtime_across_midnight(tmp_path, usual, tonight, word):
    db = _db(tmp_path)
    add_prior(db, DAY_B, 7, bed=usual, minutes=420)
    add_night(db, DAY_B, tonight, 420)
    b = nf.compute(db, DAY_B)
    assert b["facts"]["bedtime_vs_usual"] == word
    assert b["values"]["usual_bedtime"] == usual


def test_usual_bedtime_median_across_midnight(tmp_path):
    db = _db(tmp_path)
    beds = ["23:40", "23:50", "00:00", "00:10", "00:20", "23:30", "00:30"]   # median 00:00
    for i, bed in enumerate(beds, start=1):
        add_night(db, DAY_B - timedelta(days=i), bed, 420)
    add_night(db, DAY_B, "00:00", 420)
    assert nf.compute(db, DAY_B)["values"]["usual_bedtime"] == "00:00"


def test_usual_length_median_even_count_rounds(tmp_path):
    db = _db(tmp_path)
    for i, m in enumerate([400, 401, 410, 411, 420, 421, 430, 431], start=1):   # median 415.5
        add_night(db, DAY_B - timedelta(days=i), "23:00", m)
    add_night(db, DAY_B, "23:00", 420)
    # Python's round() rounds half to even: 415.5 -> 416
    assert nf.compute(db, DAY_B)["values"]["usual_night_length"] == nf.fmt_length(round(415.5))


# ---------------------------------------------------------------- test 6: last_night

@pytest.mark.parametrize("minutes,state", [(None, "missing"), (179, "partial"), (180, "recorded"),
                                           (960, "recorded"), (961, "unclear")])
def test_last_night_states(tmp_path, minutes, state):
    db = _db(tmp_path)
    if minutes is not None:
        add_night(db, DAY_B, "01:00", minutes)
    b = nf.compute(db, DAY_B)
    assert b["facts"]["last_night"] == state
    if state in ("recorded", "partial"):
        assert b["values"]["bedtime"] == "01:00"
    else:
        assert "bedtime" not in b["values"]
    assert ("night_length" in b["values"]) == (state == "recorded")
    assert (b["facts"]["short_night"] is None) == (state != "recorded")


def test_partial_and_unclear_nights_are_not_baseline(tmp_path):
    db = _db(tmp_path)
    add_prior(db, DAY_B, 6)
    add_night(db, DAY_B - timedelta(days=7), "02:00", 179)
    add_night(db, DAY_B - timedelta(days=8), "20:00", 961)
    add_night(db, DAY_B, "23:00", 435)
    b = nf.compute(db, DAY_B)
    assert b["local"]["baseline_nights"] == 6
    assert b["facts"]["data_stage"] == "learning"


# ---------------------------------------------------------------- test 7: steps

def test_missing_steps_and_an_explicit_zero_are_distinct(tmp_path):
    db = _db(tmp_path)
    add_night(db, DAY_B, "23:00", 435)
    assert nf.compute(db, DAY_B)["facts"]["steps_yesterday"] == "not recorded"
    add_steps(db, DAY_B - timedelta(days=1), 0)
    b = nf.compute(db, DAY_B)
    assert b["facts"]["steps_yesterday"] == "recorded"
    assert b["values"]["steps_yesterday"] == "0 steps"
    assert "Yesterday the ring counted 0 steps." in nf.plain_text(b)


def test_six_step_days_give_no_comparison(tmp_path):
    db = _db(tmp_path)
    add_prior(db, DAY_B, 7)
    add_night(db, DAY_B, "23:00", 435)
    for i in range(2, 8):
        add_steps(db, DAY_B - timedelta(days=i), 8000)
    add_steps(db, DAY_B - timedelta(days=16), 8000)          # outside today-2 ... today-15
    add_steps(db, DAY_B - timedelta(days=1), 2000)
    f = nf.compute(db, DAY_B)["facts"]
    assert f["steps_yesterday"] == "recorded"
    assert f["steps_yesterday_vs_usual"] is None
    add_steps(db, DAY_B - timedelta(days=9), 0)
    assert nf.compute(db, DAY_B)["facts"]["steps_yesterday_vs_usual"] == "fewer"
    for i in range(2, 16):
        add_steps(db, DAY_B - timedelta(days=i), 0)
    assert nf.compute(db, DAY_B)["facts"]["steps_yesterday_vs_usual"] is None


@pytest.mark.parametrize("steps,word", [(5920, "fewer"), (6000, "about the same"), (10000, "about the same"),
                                        (10080, "more")])
def test_steps_ratio_boundaries(tmp_path, steps, word):
    db = _db(tmp_path)
    add_prior(db, DAY_B, 7)
    add_night(db, DAY_B, "23:00", 435)
    for i in range(2, 9):
        add_steps(db, DAY_B - timedelta(days=i), 8000)
    add_steps(db, DAY_B - timedelta(days=1), steps)
    b = nf.compute(db, DAY_B)
    assert b["facts"]["steps_yesterday_vs_usual"] == word
    assert b["values"]["steps_yesterday"] == f"{steps:,} steps"


def test_steps_comparison_needs_a_baseline_stage(tmp_path):
    db = _db(tmp_path)
    add_prior(db, DAY_B, 6)
    add_night(db, DAY_B, "23:00", 435)
    for i in range(1, 16):
        add_steps(db, DAY_B - timedelta(days=i), 8000)
    assert nf.compute(db, DAY_B)["facts"]["steps_yesterday_vs_usual"] is None


# ---------------------------------------------------------------- test 8: body signals

def _body_db(tmp_path, qualifying, rhr, temp, minutes=435, extra_plain=0):
    db = _db(tmp_path)
    add_prior(db, DAY_B, qualifying, body=(50, 36.0))
    for i in range(qualifying + 1, qualifying + 1 + extra_plain):
        add_night(db, DAY_B - timedelta(days=i), "23:00", 435)    # valid nights with no body values
    s = add_night(db, DAY_B, "23:00", minutes)
    add_body(db, s, rhr, temp)
    return db


def test_body_signals_need_fourteen_nights(tmp_path):
    b = nf.compute(_body_db(tmp_path, 13, 80, 38.0, extra_plain=5), DAY_B)
    assert b["facts"]["data_stage"] == "settled"
    assert b["facts"]["body_signals"] is False
    assert b["local"]["body_inputs"] is None


@pytest.mark.parametrize("rhr,temp,expected", [(55, 36.5, True), (60, 37.2, True), (54, 36.5, False),
                                               (55, 36.4, False), (80, 36.0, False), (50, 38.0, False)])
def test_body_signals_both_must_hold(tmp_path, rhr, temp, expected):
    b = nf.compute(_body_db(tmp_path, 14, rhr, temp), DAY_B)
    assert b["facts"]["body_signals"] is expected
    assert b["local"]["body_inputs"] == {"resting_hr": rhr, "resting_hr_usual": 50,
                                         "temp_night": temp, "temp_night_usual": 36.0}


@pytest.mark.parametrize("usual_temp,tonight", [(34.52, (35.0, 35.04)), (34.6, (35.01, 35.19)),
                                                (34.63, (35.04, 35.22))])
def test_body_signals_count_a_rise_exactly_on_the_limit(tmp_path, usual_temp, tonight):
    """Antigravity's review of PR 90: a rise of exactly 0.5 C can come out a hair short in binary (the
    night is an average of its samples), so it did not count. It does now, as in the nudge (N8)."""
    db = _db(tmp_path)
    add_prior(db, DAY_B, 14, body=(50, usual_temp))
    s = add_night(db, DAY_B, "23:00", 435)
    add_body(db, s, 55, tonight[0])
    store.upsert_series(db, "temp", [(s + timedelta(minutes=90), tonight[1])])
    assert nf.compute(db, DAY_B)["facts"]["body_signals"] is True


def test_body_signals_day(tmp_path):
    b = nf.compute(_body_db(tmp_path, 14, 56, 36.6, minutes=300), DAY_B)   # short night as well
    assert b["facts"]["body_signals"] is True
    assert b["facts"]["short_night"] is True
    assert b["facts"]["suggestion"] == "none"
    assert nf.body_sentence(b) == T6
    assert nf.plain_text(b).endswith(T6)
    assert T6 not in nf.plain_sentences(b)


def test_body_baseline_uses_newest_fourteen_with_values(tmp_path):
    db = _db(tmp_path)
    for i in range(1, 15):
        add_body(db, add_night(db, DAY_B - timedelta(days=i), "23:00", 435), 50, 36.0)
    for i in range(15, 29):
        add_body(db, add_night(db, DAY_B - timedelta(days=i), "23:00", 435), 70, 37.5)
    add_body(db, add_night(db, DAY_B, "23:00", 435), 55, 36.5)
    assert nf.compute(db, DAY_B)["facts"]["body_signals"] is True


# ---------------------------------------------------------------- test 9: suggestion

def test_suggestion_short_first_night(tmp_path):
    db = _db(tmp_path)
    add_night(db, DAY_B, "23:00", 300)
    f = nf.compute(db, DAY_B)["facts"]
    assert f["data_stage"] == "learning" and f["short_night"] is True
    assert f["suggestion"] == "earlier_night"


def test_suggestion_shorter_than_usual(tmp_path):
    db = _db(tmp_path)
    add_prior(db, DAY_B, 7, minutes=480)
    add_night(db, DAY_B, "23:00", 400)
    f = nf.compute(db, DAY_B)["facts"]
    assert f["short_night"] is False and f["night_length_vs_usual"] == "shorter"
    assert f["suggestion"] == "earlier_night"


def test_suggestion_later_bedtime(tmp_path):
    db = _db(tmp_path)
    add_prior(db, DAY_B, 7, bed="23:00", minutes=420)
    add_night(db, DAY_B, "00:00", 420)
    f = nf.compute(db, DAY_B)["facts"]
    assert f["bedtime_vs_usual"] == "later" and f["night_length_vs_usual"] == "about the same"
    assert f["suggestion"] == "usual_bedtime"


@pytest.mark.parametrize("bed,minutes", [("23:00", 435), ("22:00", 520), ("22:00", 435)])
def test_suggestion_none(tmp_path, bed, minutes):
    db = _db(tmp_path)
    add_prior(db, DAY_B, 7, bed="23:00", minutes=435)
    add_night(db, DAY_B, bed, minutes)
    assert nf.compute(db, DAY_B)["facts"]["suggestion"] == "none"


def test_suggestion_none_without_a_night(tmp_path):
    db = _db(tmp_path)
    add_prior(db, DAY_B, 7)
    add_night(db, DAY_B, "02:00", 150)
    assert nf.compute(db, DAY_B)["facts"]["suggestion"] == "none"


# ---------------------------------------------------------------- tests 10 and 11: untrusted inputs

# Made-up identifying text, put together at run time so that no file holds a name-shaped,
# path-shaped or address-shaped string.
NAME = "Pat" + "Example"
DEVICE = "R09_" + "WXYZ"
HOME = "/" + "Users" + "/" + "someone"
ADDRESS = "someone" + "@" + "example.invalid"
ODD = f"{NAME} {DEVICE} {HOME} {ADDRESS}"


def _add_noise(db, today):
    times = [(k, datetime.combine(today - timedelta(days=i), time()) + timedelta(hours=k / 2))
             for i in range(0, 20) for k in range(-12, 24)]
    store.upsert_series(db, "spo2", [(t, 3.0 if k % 2 else 1e9) for k, t in times])
    store.upsert_series(db, "hrv", [(t, -500.0 if k % 2 else 9e9) for k, t in times])
    store.upsert_series(db, "stress", [(t, 1e6) for _, t in times])
    store.upsert_series(db, "calories", [(t, 1e7) for _, t in times])
    store.upsert_series(db, "distance", [(t, 1e8) for _, t in times])
    for (start,) in db.execute("SELECT start FROM sleep_sessions").fetchall():
        s = datetime.fromisoformat(start)
        rows = [(start, store._iso(s + timedelta(minutes=j)), stage, mins) for j, (stage, mins) in
                enumerate([("deep", 99999), ("zz9", -40), ("rem", 0), (ODD, 7), ("light", 12)])]
        db.executemany("INSERT OR REPLACE INTO sleep_stages VALUES (?,?,?,?)", rows)
    db.execute("INSERT INTO sync_runs (synced_at, battery, notes, status) VALUES (?,?,?,?)",
               ("2026-12-04T08:00", 12, ODD, "ok"))
    store.add_raw(db, datetime(2026, 12, 4, 8), ODD, [b"\x01\x02\x03", b"\xff" * 16])
    db.commit()


def test_untrusted_signals_have_no_effect(tmp_path):            # 10
    db = db_b(tmp_path)
    s = nf._night(db, DAY_B)
    add_body(db, s[0], 56, 36.6)
    before = nf.compute(db, DAY_B)
    _add_noise(db, DAY_B)
    after = nf.compute(db, DAY_B)
    assert json.dumps(after["facts"]) == json.dumps(before["facts"])
    assert json.dumps(after["values"]) == json.dumps(before["values"])
    assert nf.plain_text(after) == nf.plain_text(before)
    assert after == before


def test_compute_does_not_call_day_metrics(tmp_path, monkeypatch):
    db = db_b(tmp_path)
    expected = nf.compute(db, DAY_B)

    def boom(*a, **k):
        raise AssertionError("day_metrics reads kinds this feature must not read")
    monkeypatch.setattr(store, "day_metrics", boom)
    assert nf.compute(db, DAY_B) == expected


def test_no_free_text_from_the_database(tmp_path):              # 11
    db = db_b(tmp_path)
    _add_noise(db, DAY_B)
    b = nf.compute(db, DAY_B)
    text = json.dumps(b) + nf.plain_text(b) + nf.fixed_sentence(b)
    for bad in (NAME, DEVICE, HOME, ADDRESS, "R09", "Users", "@", "zz9", "example", "ff ff"):
        assert bad not in text


FACT_GRID = list(itertools.product(
    ("learning", "early", "settled"),
    ("recorded", "partial", "missing", "unclear"),
    (True, False, None),
    ("shorter", "about the same", "longer", None),
    ("earlier", "about the same", "later", None),
    ("recorded", "not recorded"),
    ("fewer", "about the same", "more", None),
    (True, False),
    ("none", "earlier_night", "usual_bedtime"),
))
FACT_KEYS = ("data_stage", "last_night", "short_night", "night_length_vs_usual", "bedtime_vs_usual",
             "steps_yesterday", "steps_yesterday_vs_usual", "body_signals", "suggestion")
GRID_VALUES = {"bedtime": "23:52", "wake_time": "06:47", "night_length": "6h 55m", "usual_night_length": "7h 15m",
               "usual_bedtime": "23:35", "steps_yesterday": "6,912 steps"}


def _grid_bundle(combo):
    facts = dict(zip(FACT_KEYS, combo))
    local = {"baseline_nights": 9, "nights_recorded": 10, "nights_recorded_text": "10 nights from the last four weeks, counting last night", "body_inputs": None}
    return {"day": "2026-12-04", "facts": facts, "values": dict(GRID_VALUES), "local": local}


# ---------------------------------------------------------------- test 12: plain note

def test_plain_examples(tmp_path):
    a = nf.compute(db_a(tmp_path), DAY_A)
    assert nf.plain_text(a) == PLAIN_A
    assert nf.fixed_sentence(a) == FIXED_A
    b = nf.compute(db_b(tmp_path), DAY_B)
    assert nf.plain_text(b) == PLAIN_B
    assert nf.fixed_sentence(b) == ""


def test_plain_missing(tmp_path):
    db = _db(tmp_path)
    add_steps(db, DAY_B - timedelta(days=1), 6912)
    b = nf.compute(db, DAY_B)
    assert nf.plain_text(b) == ("The ring sent no sleep record for last night. If you wore it, the record may still "
                                "arrive with a later sync. Yesterday the ring counted 6,912 steps.")
    db2 = _db(tmp_path, "empty.db")
    b2 = nf.compute(db2, DAY_B)
    assert nf.plain_text(b2) == ("The ring sent no sleep record for last night. If you wore it, the record may still "
                                 "arrive with a later sync.")
    assert nf.fixed_sentence(b2) == ("The ring is still learning your normal: it has no nights from the last four weeks. "
                                     "Comparisons with your usual start once there are 7 nights before last night, and settle at 14.")
    assert not nf.compute(db, DAY_B)["local"]["nights_recorded_text"].endswith("counting last night")   # no night


def test_plain_partial(tmp_path):
    db = _db(tmp_path)
    add_night(db, DAY_B, "02:00", 150)
    b = nf.compute(db, DAY_B)
    assert nf.plain_text(b) == ("The ring's sleep record last night was only a short stretch (02:00 to 04:30), so it "
                                "may not have been worn all night. The ring has no step count for yesterday.")


def test_plain_unclear(tmp_path):
    db = _db(tmp_path)
    add_night(db, DAY_B, "19:00", 1000)
    add_steps(db, DAY_B - timedelta(days=1), 4321)
    b = nf.compute(db, DAY_B)
    assert nf.plain_text(b) == ("Last night's sleep record looks unusual, so this note leaves it out. "
                                "Yesterday the ring counted 4,321 steps.")


def test_plain_early(tmp_path):
    db = _db(tmp_path)
    add_prior(db, DAY_B, 7, bed="23:00", minutes=435)
    add_night(db, DAY_B, "23:10", 440)
    b = nf.compute(db, DAY_B)
    assert nf.plain_text(b) == ("Your ring's sleep record last night was 7h 20m, from 23:10 to 06:30. That is close "
                                "to your usual 7h 15m. The ring has no step count for yesterday.")
    assert nf.fixed_sentence(b) == "Comparisons with your usual are still early: they use 7 nights and settle after 14."


def test_plain_body_signals(tmp_path):
    b = nf.compute(_body_db(tmp_path, 14, 56, 36.6), DAY_B)
    assert nf.plain_text(b) == ("Your ring's sleep record last night was 7h 15m, from 23:00 to 06:15. That is close "
                                "to your usual 7h 15m. The ring has no step count for yesterday. " + T6)
    assert nf.fixed_sentence(b) == ""


def test_plain_other_templates():
    base = _grid_bundle(("early", "recorded", True, "longer", "earlier", "recorded", "fewer", False,
                         "usual_bedtime"))
    assert nf.plain_text(base) == (
        "Your ring's sleep record last night was 6h 55m, from 23:52 to 06:47. That is a short night, though longer "
        "than your usual 7h 15m. You went to sleep earlier than your usual 23:35. Yesterday the ring counted 6,912 steps, fewer than usual. "
        "Going to bed around your usual time tonight may help.")
    base["facts"].update(short_night=True, night_length_vs_usual="about the same", bedtime_vs_usual="about the same",
                         steps_yesterday_vs_usual="more", suggestion="none")
    assert nf.plain_sentences(base) == (
        "Your ring's sleep record last night was 6h 55m, from 23:52 to 06:47. That is a short night, close to your "
        "usual 7h 15m. Yesterday the ring counted 6,912 steps, more than usual.")
    base["facts"].update(short_night=False, night_length_vs_usual="longer")
    assert "That is longer than your usual 7h 15m." in nf.plain_sentences(base)
    base["facts"].update(night_length_vs_usual="shorter")
    assert "That is shorter than your usual 7h 15m." in nf.plain_sentences(base)
    assert nf.fixed_sentence(base) == "Comparisons with your usual are still early: they use 9 nights and settle after 14."


def test_plain_grid_has_no_health_words():
    for combo in FACT_GRID:
        b = _grid_bundle(combo)
        text = nf.plain_text(b) + " " + nf.fixed_sentence(b)
        assert MEDICAL.search(text) is None, text


def test_reason_texts():
    codes = {"none", "setting_unreadable", "engine_plain", "nothing_to_send", "body_signals", "internal_error",
             "not_installed", "logged_out", "login_not_readable", "api_key_in_use", "unknown_option",
             "login_expired", "model_unavailable", "usage_limit", "service_busy", "no_network", "timeout",
             "no_time_left", "started", "recomputed", "login_not_readable_sent", "empty_reply", "odd_reply", "error_reply", "declined",
             "check_layout", "check_charset", "check_length", "check_placeholder", "check_phrase", "check_binding",
             "check_number", "check_meta", "check_medical", "check_judgement", "check_advice", "check_feeling",
             "check_words", "check_final"}
    assert set(nf.REASON_TEXT) == codes
    assert nf.REASON_TEXT["check_phrase"] == ('Claude\'s wording did not pass the safety check "fixed words", '
                                              'so the plain note is shown.')
    assert nf.REASON_TEXT["check_binding"].count('"sentence order"') == 1
    assert nf.REASON_TEXT["logged_out"] == ("Claude needs you to sign in again: open Terminal, type claude, and "
                                            "follow the sign-in steps.")
    # The one code for phrases that did leave the Mac never says they didn't.
    assert not re.search(r"(?i)nothing (was|is) sent", nf.REASON_TEXT["login_not_readable_sent"])
    for text in nf.REASON_TEXT.values():
        assert "!" not in text and "\u2014" not in text


# ---------------------------------------------------------------- store: morning_notes

def _row(day="2026-12-04", **kw):
    row = {"day": day, "created_at": "2026-12-04T08:05", "facts": FACTS_B,
           "note_values": {"values": VALUES_B, "local": {"baseline_nights": 19}},
           "plain": PLAIN_B, "fixed": "", "source": "plain", "reason": "internal_error"}
    row.update(kw)
    return row


def test_note_round_trip(tmp_path):
    db = _db(tmp_path)
    assert store.note_for_day(db, DAY_B) is None
    store.save_note(db, _row())
    got = store.note_for_day(db, DAY_B)
    assert got == {"day": "2026-12-04", "created_at": "2026-12-04T08:05", "facts": FACTS_B,
                   "note_values": {"values": VALUES_B, "local": {"baseline_nights": 19}},
                   "plain": PLAIN_B, "fixed": "", "source": "plain", "ai_text": None, "reason": "internal_error",
                   "sent": None, "sent_instructions": None, "sent_at": None}
    # committed: a second connection sees it
    other = store.connect(str(tmp_path / "ring-test.db"))
    assert store.note_for_day(other, "2026-12-04")["plain"] == PLAIN_B
    assert store.note_for_day(db, DAY_A) is None


def test_note_second_save_replaces_first(tmp_path):
    db = _db(tmp_path)
    store.save_note(db, _row(sent="sleep length: {night_length}\n", sent_at="2026-12-04T08:06", reason="started"))
    store.save_note(db, _row(day=DAY_B, source="ai", ai_text="Your ring recorded 4h 50m.", reason="ok",
                             facts=json.dumps(FACTS_B)))
    assert db.execute("SELECT COUNT(*) FROM morning_notes").fetchone()[0] == 1
    got = store.note_for_day(db, DAY_B)
    assert got["source"] == "ai" and got["reason"] == "ok" and got["ai_text"] == "Your ring recorded 4h 50m."
    assert got["sent"] is None and got["sent_at"] is None
    assert got["facts"] == FACTS_B


def test_note_defaults_and_checks(tmp_path):
    db = _db(tmp_path)
    row = _row()
    del row["created_at"], row["fixed"]
    store.save_note(db, row)
    got = store.note_for_day(db, DAY_B)
    assert got["fixed"] == ""
    datetime.strptime(got["created_at"], "%Y-%m-%dT%H:%M")
    with pytest.raises(sqlite3.IntegrityError):
        store.save_note(db, _row(source="other"))
    with pytest.raises(ValueError):
        store.save_note(db, _row(reply="rejected text"))
    assert store.note_for_day(db, DAY_B)["source"] == "plain"


def test_existing_database_gets_the_table(tmp_path):
    path = tmp_path / "old.db"
    old = sqlite3.connect(path)
    old.executescript(store.SCHEMA.split("CREATE TABLE IF NOT EXISTS morning_notes")[0])
    old.execute("INSERT INTO samples VALUES ('steps', '2026-12-03T12:00', 5000)")
    old.commit()
    assert old.execute("SELECT name FROM sqlite_master WHERE name='morning_notes'").fetchone() is None
    old.close()
    db = store.connect(str(path))
    assert db.execute("SELECT name FROM sqlite_master WHERE name='morning_notes'").fetchone() is not None
    store.save_note(db, _row())
    assert store.note_for_day(db, DAY_B)["reason"] == "internal_error"
    assert db.execute("SELECT value FROM samples").fetchone()[0] == 5000
    cols = [r[1] for r in db.execute("PRAGMA table_info(morning_notes)")]
    assert tuple(cols) == store.NOTE_COLUMNS


def test_saved_plain_note_from_compute(tmp_path):
    db = db_a(tmp_path)
    b = nf.compute(db, DAY_A)
    store.save_note(db, {"day": b["day"], "created_at": "2026-11-15T08:01", "facts": b["facts"],
                         "note_values": {"values": b["values"], "local": b["local"]},
                         "plain": nf.plain_text(b), "fixed": nf.fixed_sentence(b), "source": "plain",
                         "reason": "engine_plain"})
    got = store.note_for_day(db, DAY_A)
    assert got["plain"] == PLAIN_A and got["fixed"] == FIXED_A
    assert got["facts"] == BUNDLE_A["facts"]
    assert got["note_values"] == {"values": BUNDLE_A["values"], "local": BUNDLE_A["local"]}


def test_learning_sentence_around_the_seventh_night(tmp_path):
    """6 earlier nights plus last night: 7 nights counted, no comparison yet. 7 earlier nights: comparisons start."""
    db = _db(tmp_path, "six.db")
    add_prior(db, DAY_B, 6)
    add_night(db, DAY_B, "23:00", 435)
    b = nf.compute(db, DAY_B)
    assert b["facts"]["data_stage"] == "learning" and b["facts"]["night_length_vs_usual"] is None
    assert nf.fixed_sentence(b) == ("The ring is still learning your normal: it has 7 nights from the last four weeks, "
                                    "counting last night. Comparisons with your usual start once there are 7 nights "
                                    "before last night, and settle at 14.")
    db7 = _db(tmp_path, "seven.db")
    add_prior(db7, DAY_B, 7)
    add_night(db7, DAY_B, "23:00", 435)
    b7 = nf.compute(db7, DAY_B)
    assert b7["facts"]["data_stage"] == "early" and b7["facts"]["night_length_vs_usual"] == "about the same"


def test_a_partial_last_night_is_not_counted(tmp_path):
    db = _db(tmp_path, "partial.db")
    add_prior(db, DAY_B, 3)
    add_night(db, DAY_B, "02:00", 150)
    b = nf.compute(db, DAY_B)
    assert b["facts"]["last_night"] == "partial"
    assert b["local"]["nights_recorded_text"] == "3 nights from the last four weeks"
