"""RingKit's RingScores golden files (ios/RingKit/Tests/RingScoresTests/Golden) match what the
Mac's own scores, note and battery code computes today. Regenerate with
tools/make_scores_golden.py after a deliberate change to scores.py, note_facts.py,
battery_stats.py, store.day_metrics or demo_data.py."""
import sys

import pytest

sys.path.insert(0, str(__import__("pathlib").Path(__file__).resolve().parent.parent / "tools"))

import make_scores_golden  # noqa: E402


@pytest.mark.skipif(sys.version_info < (3, 12), reason="sum() of floats changed in Python 3.12")
def test_scores_golden_files_are_up_to_date():
    for name, text in make_scores_golden.make_all().items():
        path = make_scores_golden.OUT / name
        assert path.exists(), f"missing {path}: run tools/make_scores_golden.py"
        assert make_scores_golden.matches(name, path.read_text(encoding="utf-8"), text), \
            f"{name} is out of date: run tools/make_scores_golden.py"


def test_scores_golden_files_hold_no_identifiers():
    import re
    for path in sorted(make_scores_golden.OUT.glob("*.json")):
        text = path.read_text(encoding="utf-8")
        assert not re.search(r"(?i)\b[0-9a-f]{2}(:[0-9a-f]{2}){5}\b", text), path   # MAC address
        assert not re.search(r"R0\d_[0-9A-Fa-f]{4}", text), path                        # ring name
        assert "/Users/" not in text and "@" not in text, path


def test_golden_staleness_check_does_not_depend_on_the_c_library():
    """A last-bit difference in math.log or math.exp (another platform's C library) changes only
    the normal range's raw HRV numbers; that must not make a golden file look out of date. Any
    other change, or a bigger one, still must."""
    import json
    import math
    files = make_scores_golden.make_all()
    for name in ("range.json", "handmade.json", "normal_range.json"):
        text = files[name]
        data = json.loads(text)
        hrv = [st for st in make_scores_golden._hrv_ranges(name, data) if st.get("m7") is not None]
        assert hrv, name
        for st in hrv:                                       # one ulp off, as another libm might be
            for k in make_scores_golden.LIBM_FIELDS:
                if isinstance(st[k], float) and st[k] != 100.0:
                    st[k] = math.nextafter(st[k], math.inf)
        nudged = json.dumps(data, separators=(",", ":")) + "\n"
        assert nudged != text and make_scores_golden.matches(name, nudged, text), name
        hrv[0]["avg7"] *= 1 + 1e-9                           # beyond the tolerance
        assert not make_scores_golden.matches(name, json.dumps(data, separators=(",", ":")) + "\n", text), name
    data = json.loads(files["range.json"])                   # anything else is still compared exactly
    rhr = next(d["readiness"]["ranges"]["resting_hr"] for d in data["days"]
               if d["readiness"]["ranges"]["resting_hr"]["avg7"] is not None)
    rhr["avg7"] += 1e-13
    assert not make_scores_golden.matches("range.json", json.dumps(data, separators=(",", ":")) + "\n",
                                          files["range.json"])
    data = json.loads(files["range.json"])
    data["days"][-3]["insights"]["readiness"] += " "
    assert not make_scores_golden.matches("range.json", json.dumps(data, separators=(",", ":")) + "\n",
                                          files["range.json"])


# The golden files are made on Linux and checked on a Mac too (pytest) and on the phone (Swift). Only
# + - * / and sqrt are correctly rounded on every platform; the C library's pow(), log() and exp() may
# be off in the last bit, and Apple's are (pow(x, 2) != x * x for some x). So the scoring path never
# uses ** or pow(), and the only log and exp are the normal range's, whose numbers `matches` compares
# within LIBM_TOLERANCE and whose exact outputs check_range_margins keeps clear of a last-bit change.
SCORING_PATH = ["reference/scores.py", "reference/build_dashboard.py", "reference/note_facts.py", "reference/store.py", "reference/battery_stats.py",
                "reference/demo_data.py", "reference/parsers.py", "reference/ingest.py", "tools/make_today_fixture.py",
                "tools/make_screenshot_data.py"]
PORTABLE_MATH = {"sqrt", "isfinite", "isnan", "isinf", "floor", "ceil", "inf", "nan", "nextafter", "fsum"}


def _scoring_path_files():
    import pathlib
    repo = pathlib.Path(__file__).resolve().parent.parent
    files = [repo / f for f in SCORING_PATH] + sorted((repo / "tools").glob("make_*golden*.py"))
    assert all(f.exists() for f in files)
    return repo, files


def test_no_pow_or_other_c_library_maths_in_the_scoring_path():
    import ast
    repo, files = _scoring_path_files()
    found = []
    for f in files:
        for n in ast.walk(ast.parse(f.read_text(encoding="utf-8"))):
            where = f"{f.relative_to(repo)}:{getattr(n, 'lineno', '?')}"
            if isinstance(n, (ast.BinOp, ast.AugAssign)) and isinstance(n.op, ast.Pow):
                found.append(f"{where} ** (use x * x and math.sqrt)")
            elif isinstance(n, ast.Name) and n.id == "pow":
                found.append(f"{where} pow()")
            elif (isinstance(n, ast.Attribute) and isinstance(n.value, ast.Name) and n.value.id in ("math", "cmath")
                  and n.attr not in PORTABLE_MATH
                  and not (f.name == "scores.py" and n.attr in ("log", "exp"))):
                found.append(f"{where} {n.value.id}.{n.attr}")
    assert not found, found
    swift = repo / "ios" / "RingKit" / "Sources" / "RingScores"
    for f in sorted(swift.glob("*.swift")):
        code = "\n".join(line.split("//")[0] for line in f.read_text(encoding="utf-8").splitlines())
        assert "pow(" not in code, f"{f.name}: pow() (use x * x and squareRoot())"


@pytest.mark.skipif(sys.version_info < (3, 12), reason="sum() of floats changed in Python 3.12")
@pytest.mark.parametrize("log_step,exp_step", [(1, 1), (-1, -1), (1, -1), (-1, 1)])
def test_golden_files_survive_another_c_librarys_log_and_exp(monkeypatch, log_step, exp_step):
    """What a Mac's pytest sees, as far as Linux can show it: every log and exp result one ulp off.
    The scores goldens must still match (`matches`), and the files compared exactly must not change."""
    import math
    import types
    import make_dashboard_golden
    import make_e2e_golden
    import scores

    def nudged(fn, step):
        return lambda x: math.nextafter(fn(x), math.inf if step > 0 else -math.inf)

    fake = types.SimpleNamespace(**{k: getattr(math, k) for k in dir(math) if not k.startswith("_")})
    fake.log, fake.exp = nudged(math.log, log_step), nudged(math.exp, exp_step)
    monkeypatch.setattr(scores, "math", fake)
    assert scores._range_value("hrv", 45.0) != math.log(45.0)      # the stand-in is in use
    for name, text in make_scores_golden.make_all().items():
        assert make_scores_golden.matches(name, (make_scores_golden.OUT / name).read_text(encoding="utf-8"),
                                          text), name
    assert make_e2e_golden.make() == make_e2e_golden.OUT.read_text(encoding="utf-8")
    assert make_dashboard_golden.make() == make_dashboard_golden.OUT.read_text(encoding="utf-8")


# ---------------------------------------------------------------- battery_drain.json, to the second
def _battery_golden():
    import json
    return json.loads((make_scores_golden.OUT / "battery_drain.json").read_text(encoding="utf-8"))


def _battery_readings(case, drop_seconds=False):
    from datetime import datetime
    return [(datetime.fromisoformat(t[:16] if drop_seconds else t), p, c) for t, p, c in case["readings"]]


def _carries_seconds(case):
    return any(len(t) == 19 for t, _, _ in case["readings"])


def test_battery_cases_with_seconds_give_another_answer_by_the_minute():
    """The logs of battery_drain.json that carry seconds are there to catch a reader that goes by the
    minute. Each must give another answer when its seconds are dropped first, except the few named in
    BATTERY_SAME_WITHOUT_SECONDS, which hold an edge from its far side and must stay the same."""
    from datetime import datetime
    data = _battery_golden()
    same, other = set(), set()
    for c in data["cases"]:
        if _carries_seconds(c):
            by_minute = make_scores_golden.battery_drain_answer(_battery_readings(c, drop_seconds=True),
                                                                datetime.fromisoformat(c["now"]))
            pinned = {"drain_rates": c["drain_rates"], "projection": c["projection"]}
            (same if by_minute == pinned else other).add(c["name"])
    assert same == make_scores_golden.BATTERY_SAME_WITHOUT_SECONDS
    assert len(other) >= 18, sorted(other)


# What each edge of the battery rules must read, stated by hand: (drain rates, rate of the estimate, warn).
BATTERY_DRAIN_EDGES = {
    "a pair one second apart: 3600% an hour, at its first second":
        ([["2026-04-14T10:00:00", 3600.0], ["2026-04-14T11:00:01", 4.5]], None, False),
    "an odd number of seconds: the midpoint drops the half second": ([["2026-04-14T10:30:07", 4.98]], None, False),
    "29 min 30 s after a charging reading: no rate": ([], None, False),
    "29 min 59 s after a charging reading: no rate": ([], None, False),
    "30 min 0 s after a charging reading with seconds: a rate": ([["2026-04-14T11:00:15", 4.52]], None, False),
    "30 min 1 s after a charging reading: a rate": ([["2026-04-14T11:00:00", 4.5]], None, False),
    # the estimate needs 3 hours of rates in all
    "2 h 59 min 59 s of readings: a rate, no estimate": ([["2026-04-14T11:30:00", 3.33]], None, False),
    # "now" is a whole minute: a reading later in that minute has not happened yet
    "a reading 30 s after now is left out": ([["2026-04-14T11:30:15", 23.27]], None, False),
    "a reading 30 s before now is kept": ([["2026-04-14T11:30:15", 23.27]], 23.27, True),
    "the same log with now in the minute of its two later readings: both are left out":
        ([["2026-04-14T11:30:02", 10.0]], None, False),
    # the latest reading is the one with the later second, whatever the order
    "the latest reading and the order go by the second":
        ([["2026-04-14T11:30:00", 10.0], ["2026-04-14T13:00:15", 1200.0]], 13.3, True),
    "the latest reading is the later second of its minute":
        ([["2026-04-14T11:30:02", 10.0], ["2026-04-14T13:00:30", 2448.0]], 21.23, True),
    # a dip is a fall within 20 minutes that is back within 3 hours, both to the second
    "a fall over exactly 20 minutes that comes back is a dip":
        ([["2026-04-14T11:30:15", 0.33], ["2026-04-14T15:00:00", 1.0]], 0.72, False),
    "a fall over 20 minutes and one second isn't: the rise is a charge":
        ([["2026-04-14T10:10:00", 8.99], ["2026-04-14T15:00:00", 1.0]], 1.62, False),
    "back exactly 3 hours after the dip: a recovery":
        ([["2026-04-14T11:30:15", 0.33], ["2026-04-14T15:00:15", 1.0]], 0.71, False),
    "back 3 hours and a second after the dip: a charge":
        ([["2026-04-14T10:00:15", 360.0], ["2026-04-14T15:00:15", 1.0]], 1.75, False),
    "a low latest reading in the later second of its minute, with no rate: Charge soon": ([], None, True),
    # an unknown level as the latest reading: no estimate and no warning, whatever came before
    "the latest reading has an unknown level: no estimate": ([["2026-04-14T11:30:02", 10.0]], None, False),
    # the 48 hours of the estimate reach back to the second
    "a midpoint exactly 48 hours back is used (11:00:00)":
        ([["2026-04-14T11:00:00", 4.96], ["2026-04-15T07:00:15", 0.79], ["2026-04-16T06:00:00", 0.62]], 0.94, False),
    "a midpoint 48 hours and 1 second back is not (10:59:59)":
        ([["2026-04-14T10:59:59", 4.96], ["2026-04-15T07:00:14", 0.79], ["2026-04-16T06:00:00", 0.62]], 0.76, False),
}

# The same for the logs of whole minutes with a dip at each sync (issue 283).
BATTERY_DIPS = {
    # the last dip counts until the level is back
    "a dip at each sync":
        ([["2026-04-14T11:30:00", 0.33], ["2026-04-14T14:30:00", 0.33], ["2026-04-14T16:01:00", 90.0]], 0.83, False),
    "two syncs in a row, back only after both": ([["2026-04-14T11:30:00", 0.33]], 0.33, False),
    "the lowest level read twice: both times count from the first":
        ([["2026-04-14T11:30:00", 2.67], ["2026-04-14T13:30:00", 0.0]], 2.0, False),
    "the lowest level read twice, back 3 hours and a minute after the first: a charge":
        ([["2026-04-14T10:01:30", 60.0], ["2026-04-14T10:31:30", 0.0], ["2026-04-14T15:04:00", 1.0]], 1.4, False),
    "back above the level before the dip: a charge between the syncs":
        ([["2026-04-14T10:01:00", 90.0], ["2026-04-14T14:00:00", 1.5]], 2.23, False),
    "charging that a reading saw ends the dip":
        ([["2026-04-14T10:01:00", 90.0], ["2026-04-14T14:00:00", 1.0]], 1.74, False),
    "dips with two hours of readings: no estimate":
        ([["2026-04-14T11:00:00", 0.5], ["2026-04-14T12:01:00", 90.0]], None, False),
    # what the rule must not hide: a real fall, and a charge that no reading saw
    "a battery that falls at every reading: Charge soon":
        ([["2026-04-14T11:30:00", 3.0], ["2026-04-14T13:15:00", 8.0], ["2026-04-14T13:45:00", 8.0]], 4.25, True),
    "two syncs close together at the end of a fast drain: Charge soon":
        ([["2026-04-14T11:30:00", 3.0], ["2026-04-14T13:01:00", 30.0], ["2026-04-14T13:09:00", 8.57],
          ["2026-04-14T13:17:30", 20.0]], 3.92, True),
    "a small charge five hours after a sync is no recovery: Charge soon":
        ([["2026-04-14T10:01:30", 60.0], ["2026-04-14T11:31:30", 5.08], ["2026-04-14T13:01:30", 60.0],
          ["2026-04-14T18:01:30", 60.0], ["2026-04-14T19:31:30", 5.08], ["2026-04-14T21:01:30", 60.0]], 6.89, True),
    "the level stood still, then a fall within the last sync: the fall counts":
        ([["2026-04-14T11:30:00", 0.0], ["2026-04-14T13:30:00", 0.0], ["2026-04-14T14:01:30", 100.0]], 1.23, False),
}


def test_battery_golden_holds_each_edge_to_the_second():
    """The table made by today's battery_stats.py holds every edge named above, with the answer stated
    there by hand: an edge that moves by a second changes this test and the Swift replay of the file."""
    drains = {c["name"]: c for c in make_scores_golden.battery_drain_table()["cases"]}
    for name, (rates, estimate, warn) in {**BATTERY_DRAIN_EDGES, **BATTERY_DIPS}.items():
        got = drains[name]
        assert _carries_seconds(got) == (name in BATTERY_DRAIN_EDGES), name
        assert got["drain_rates"] == rates, name
        assert (got["projection"]["rate_pct_per_h"], got["projection"]["warn"]) == (estimate, warn), name
        assert (got["projection"]["hours_left"] is None) == (estimate is None), name
    # every case that carries seconds is named above, so a new one comes with its answer stated by hand
    unnamed = {name for name, c in drains.items() if _carries_seconds(c)} - set(BATTERY_DRAIN_EDGES)
    assert unnamed == {"seconds in the length: 10% over 3 h 0 min 30 s",
                       "a midpoint 47 h 59 min 40 s back is used (11:00:20)",
                       "two readings in the same second keep the given order"}, sorted(unnamed)


# ---------------------------------------------------------------- long_nights.json
# The Sleep line and the note's suggestion for each of the last nine days of long_nights.json, stated by
# hand: (minutes asleep, minutes of REM, the Sleep line, the morning note's suggestion). After a night
# over 9 hours (540 minutes) the line never ends with "Aim for an earlier bedtime tonight.", whichever
# part is low; at exactly 9 hours and under it does.
LONG_NIGHT_LINES = {
    "2026-10-10": (605, 95, "10h 05m asleep. Held back by long night (10h 05m vs 7\u20139h target) and low REM (95 min).",
                   "none"),
    "2026-10-11": (541, 50, "9h 01m asleep. Held back by low REM (50 min).", "none"),
    "2026-10-12": (540, 50, "9h 00m asleep. Held back by low REM (50 min). Aim for an earlier bedtime tonight.", "none"),
    "2026-10-13": (560, 40, "9h 20m asleep. Held back by low REM (40 min) and late or irregular bedtime.",
                   "usual_bedtime"),
    "2026-10-14": (565, 45, "9h 25m asleep. Held back by low REM (45 min) and restless night.", "none"),
    "2026-10-15": (600, 130, "10h 00m asleep. Held back by long night (10h 00m vs 7\u20139h target).", "none"),
    "2026-10-16": (539, 50, "8h 59m asleep. Held back by low REM (50 min). Aim for an earlier bedtime tonight.", "none"),
    "2026-10-17": (570, 0, "9h 30m asleep. Held back by low REM (0 min).", "none"),
    "2026-10-18": (541, 141, "9h 01m asleep. Solid on every contributor.", "usual_bedtime"),
}


def test_long_nights_golden_states_each_sleep_line_by_hand():
    """The month made by today's scores.py and note_facts.py holds each night named above with the line
    stated there: the Swift replay of the file (RingScoresGoldenTests.testLongNightsGolden) must give
    the same lines, and the same morning notes."""
    data = make_scores_golden.long_nights_scenario()
    days = {d["date"]: d for d in data["days"]}
    assert len(data["days"]) == 12 and set(LONG_NIGHT_LINES) < set(days)
    for date, (asleep, rem, line, suggestion) in LONG_NIGHT_LINES.items():
        stages = data["inputs"]["sleep"][date]["stages"]
        assert sum(m for _, s, m in stages if s in ("light", "deep", "rem")) == asleep, date
        assert sum(m for _, s, m in stages if s == "rem") == rem, date
        assert days[date]["insights"]["sleep"] == line, date
        assert days[date]["note"]["bundle"]["facts"]["suggestion"] == suggestion, date
        assert days[date]["note"]["bundle"]["facts"]["last_night"] == "recorded", date
    # five nights over 9 hours whose line names low REM: none of these lines asks for an earlier bedtime
    over = [d for d, (asleep, _, line, _) in LONG_NIGHT_LINES.items() if asleep > 540 and "low REM" in line]
    assert len(over) == 5
    assert not any("earlier bedtime" in LONG_NIGHT_LINES[d][2] for d in over)
    # the two days before them are ordinary nights, and the day after the last has no night yet
    assert days["2026-10-08"]["insights"]["sleep"] == "7h 34m asleep. Solid on every contributor."
    assert days["2026-10-19"]["insights"]["sleep"].startswith("No sleep recorded.")
