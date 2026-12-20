"""Daily scores (0-100). Transparent heuristics, not the algorithm of any ring maker.

Each score is a weighted mean of component scores; components whose inputs are
missing are dropped and the remaining weights renormalised.

Version 2.1 (docs/SCORES.md): Readiness's HRV and resting heart rate contributors compare the
7-night average with the person's normal range (the mean of the 28 nights before that week,
plus or minus half a standard deviation), and compare last night with the 14-day baseline
until there is enough data. Learning HRV uses percentage change from that baseline.
"""
import math
from datetime import timedelta


def body_value(v):
    """Positive finite body reading, or missing. A step count has its own rules."""
    return v if isinstance(v, (int, float)) and not isinstance(v, bool) and math.isfinite(v) and v > 0 else None


def _clamp(x, lo=0.0, hi=100.0):
    return max(lo, min(hi, x))


def _combine(parts: dict[str, tuple[float | None, float]]) -> dict:
    avail = {k: (v, w) for k, (v, w) in parts.items() if v is not None}
    if not avail:
        return {"score": None, "parts": {}}
    tw = sum(w for _, w in avail.values())
    score = round(sum(v * w for v, w in avail.values()) / tw)
    return {"score": score, "parts": {k: round(v) for k, (v, _) in avail.items()}}


def _ramp(x, zero, full):
    """0 at `zero`, 100 at `full` (works for either direction)."""
    if full == zero:
        return 100.0
    return _clamp((x - zero) / (full - zero) * 100)


# Personal sleep timing: circular median midpoint over the 28 nights before the day (fallback: 00:00-04:00).
SLEEP_TIMING_WINDOW_DAYS = 28
SLEEP_TIMING_MIN_NIGHTS = 14
SLEEP_TIMING_MIN_LEN = 180        # 3 h (matches SleepBalance.shortestNight)
SLEEP_TIMING_MAX_LEN = 16 * 60    # 16 h (matches SleepBalance)
SLEEP_TIMING_MAX_SD_MIN = 180.0   # maximum unwrapped sample SD (3 h); above = scattered schedule -> fallback
SLEEP_TIMING_GRACE_MIN = 45.0     # full marks within +/- 45 min of usual midpoint
SLEEP_TIMING_SLOPE = 30.0         # points lost per hour past the grace window

# Personal skin temperature variability: sample SD over the 28 nights before the day (fallback: 0.20 C).
TEMP_RANGE_WINDOW_DAYS = 28
TEMP_RANGE_MIN_NIGHTS = 14
TEMP_TOL_MIN = 0.15               # smallest full-marks half-width (deg C)
TEMP_TOL_MAX = 0.50               # largest full-marks half-width (deg C; guardrail against ignoring fever)
TEMP_TOL_DEFAULT = 0.20           # fallback full-marks half-width while learning
TEMP_RAMP_SPAN = 0.80             # deg C from full-marks edge to 0 (0.20 -> 1.00 when default)


def _sleep_midpoint_minute(sl: dict) -> int:
    """Whole minute of day (0..1439) of the midpoint between sleep start and end."""
    mid = sl["start"] + (sl["end"] - sl["start"]) / 2
    return mid.hour * 60 + mid.minute


def usual_sleep_midpoint(sleeps: list) -> int | None:
    """Circular median midpoint (0..1439 whole minutes) of usable nights in `sleeps` (up to 28 prior nights).
    Cuts the 24-hour clock at the middle of the largest empty gap between recorded midpoints (using only
    elementary arithmetic + sqrt, no C-library trigonometry), unwraps the midpoints onto a single linear arc,
    and returns their median when sample SD <= SLEEP_TIMING_MAX_SD_MIN. Returns None while learning (< 14
    nights) or when sleep times are scattered."""
    mids: list[int] = []
    for sl in sleeps[:SLEEP_TIMING_WINDOW_DAYS]:
        if not sl or not sl.get("stages"):
            continue
        asleep = sum(m for _, stage, m in sl["stages"] if stage in ("light", "deep", "rem") and m > 0)
        if asleep <= 0:
            continue
        length_min = (sl["end"] - sl["start"]).total_seconds() / 60
        if length_min < SLEEP_TIMING_MIN_LEN or length_min > SLEEP_TIMING_MAX_LEN:
            continue
        mids.append(_sleep_midpoint_minute(sl))
    if len(mids) < SLEEP_TIMING_MIN_NIGHTS:
        return None
    ordered = sorted(mids)
    best_gap = (1440 - ordered[-1]) + ordered[0]
    cut = (ordered[-1] + best_gap / 2.0) % 1440.0
    for i in range(len(ordered) - 1):
        gap = ordered[i + 1] - ordered[i]
        if gap > best_gap:
            best_gap = gap
            cut = ordered[i] + gap / 2.0
    unwrapped = sorted((m - cut) % 1440.0 for m in ordered)
    mean_u = sum(unwrapped) / len(unwrapped)
    sd = math.sqrt(sum((x - mean_u) * (x - mean_u) for x in unwrapped) / (len(unwrapped) - 1))
    if sd > SLEEP_TIMING_MAX_SD_MIN:
        return None
    n = len(unwrapped)
    med_u = unwrapped[n // 2] if n % 2 == 1 else (unwrapped[n // 2 - 1] + unwrapped[n // 2]) / 2.0
    return round((cut + med_u) % 1440.0) % 1440


def temp_tolerance(temps: list) -> float:
    """Personal full-marks skin-temperature half-width (deg C) from up to 28 prior nights' sample SD,
    leaving out outlier nights more than 2 SD from the median (e.g. fever or travel), clamped to
    [TEMP_TOL_MIN, TEMP_TOL_MAX]. Falls back to TEMP_TOL_DEFAULT until TEMP_RANGE_MIN_NIGHTS exist."""
    xs = [float(v) for v in temps[:TEMP_RANGE_WINDOW_DAYS]
          if body_value(v) is not None]
    if len(xs) < TEMP_RANGE_MIN_NIGHTS:
        return TEMP_TOL_DEFAULT
    mean0 = sum(xs) / len(xs)
    sd0 = math.sqrt(sum((x - mean0) * (x - mean0) for x in xs) / (len(xs) - 1))
    ordered = sorted(xs)
    n = len(ordered)
    med = ordered[n // 2] if n % 2 == 1 else (ordered[n // 2 - 1] + ordered[n // 2]) / 2.0
    trimmed = [x for x in xs if abs(x - med) <= 2.0 * sd0]
    if len(trimmed) >= TEMP_RANGE_MIN_NIGHTS:
        mean = sum(trimmed) / len(trimmed)
        sd = math.sqrt(sum((x - mean) * (x - mean) for x in trimmed) / (len(trimmed) - 1))
    else:
        sd = sd0
    return min(TEMP_TOL_MAX, max(TEMP_TOL_MIN, sd))


def sleep_score(sl: dict | None, usual_midpoint: int | None = None) -> dict:
    if not sl or not sl.get("stages"):
        return {"score": None, "parts": {}}
    mins = {}
    for _, stage, m in sl["stages"]:
        if m > 0:  # a stage length of 0 or below is left out (promise S3)
            mins[stage] = mins.get(stage, 0) + m
    asleep = sum(mins.get(k, 0) for k in ("light", "deep", "rem"))  # unknown codes not counted
    if asleep <= 0:
        return {"score": None, "parts": {}}
    in_bed = max((sl["end"] - sl["start"]).total_seconds() / 60, asleep + mins.get("awake", 0), 1)
    total = 100 if 420 <= asleep <= 540 else (_ramp(asleep, 240, 420) if asleep < 420 else _ramp(asleep, 720, 540))
    if usual_midpoint is not None:
        mid_min = _sleep_midpoint_minute(sl)
        raw_diff = abs(mid_min - usual_midpoint)
        dist_min = min(raw_diff, 1440 - raw_diff)
        timing = (100 if dist_min <= SLEEP_TIMING_GRACE_MIN
                  else _clamp(100 - ((dist_min - SLEEP_TIMING_GRACE_MIN) / 60.0) * SLEEP_TIMING_SLOPE))
    else:
        mid = sl["start"] + (sl["end"] - sl["start"]) / 2
        mid_h = (mid.hour + mid.minute / 60 + 12) % 24 - 12  # hours relative to midnight
        timing = 100 if 0 <= mid_h <= 4 else _clamp(100 - min(abs(mid_h), abs(mid_h - 4)) * 30)
    return _combine({
        "total": (total, 35),
        "efficiency": (_ramp(asleep / in_bed, 0.70, 0.90), 15),
        "deep": (_ramp(mins.get("deep", 0) / max(asleep, 1), 0.05, 0.16), 15),
        "rem": (_ramp(mins.get("rem", 0) / max(asleep, 1), 0.08, 0.20), 15),
        "restfulness": (_ramp(mins.get("awake", 0), 90, 15), 10),
        "timing": (timing, 10),
    })


def activity_score(m: dict) -> dict:
    steps, hours = m.get("steps"), m.get("active_hours")
    if steps is not None and steps < 0:  # S3: a negative count is no reading; 0 is a real count
        steps = None
    return _combine({
        "steps": (None if steps is None else _ramp(steps, 0, 10000), 60),
        "movement": (None if hours is None else _ramp(hours, 0, 10), 40),
    })


def readiness_score(today: dict, baseline: dict, sleep: int | None, prev_steps: int | None,
                    ranges: dict | None = None, temp_tol: float | None = None) -> dict:
    """`ranges` is {"hrv": normal_range("hrv", ...), "resting_hr": normal_range("resting_hr", ...)}
    or None. A kind with an established range uses its range points. A learning or absent
    range uses the 14-day comparison. `temp_tol` is the personal full-marks skin-temperature
    half-width from `temp_tolerance`, or None to use TEMP_TOL_DEFAULT."""
    temp = None
    if body_value(today.get("temp_night")) is not None and body_value(baseline.get("temp_night")) is not None:
        tol = TEMP_TOL_DEFAULT if temp_tol is None else temp_tol
        temp = _ramp(abs(today["temp_night"] - baseline["temp_night"]), tol + TEMP_RAMP_SPAN, tol)
    balance = None
    if prev_steps and prev_steps > 0 and baseline.get("steps"):  # 0 steps = ring not worn; below 0 is left out (S3)
        ratio = prev_steps / baseline["steps"]
        if 0.6 <= ratio <= 1.5:
            balance = 100
        else:
            deviation = (0.6 - ratio) if ratio < 0.6 else (ratio - 1.5)
            balance = _clamp(100 - deviation * 60)
    hr, usual_hr = body_value(today.get("resting_hr")), body_value(baseline.get("resting_hr"))
    hrv, usual_hrv = body_value(today.get("hrv_night")), body_value(baseline.get("hrv_night"))
    part = {
        "resting_hr": _clamp(85 + (usual_hr - hr) / 3 * 15) if hr and usual_hr else None,
        "hrv": _clamp(85 + (hrv / usual_hrv - 1) * 120) if hrv and usual_hrv else None,
    }
    if ranges is not None:
        for k in ("hrv", "resting_hr"):
            st = ranges[k]["state"]
            if st in ESTABLISHED:
                part[k] = ranges[k]["points"]
            elif st == "missing":       # None, 0, negative or not finite: left out, as in version 1
                part[k] = None
    has_overnight = any(v is not None for v in (part["resting_hr"], part["hrv"], temp, sleep))
    out = _combine({
        "resting_hr": (part["resting_hr"], 25),
        "hrv": (part["hrv"], 25),
        "temperature": (temp, 15),
        "sleep": (sleep, 25),
        "activity_balance": (balance, 10),
    }) if has_overnight else {"score": None, "parts": {}}
    # Calibrating = no body-signal baseline yet (fewer than MIN_BASELINE_NIGHTS nights).
    out["calibrating"] = all(body_value(baseline.get(k)) is None for k in ("resting_hr", "hrv_night", "temp_night"))
    out["nights"] = baseline.get("nights", 0)
    if ranges is not None:
        out["ranges"] = {}
        for k in ("hrv", "resting_hr"):
            st = ranges[k]["state"]
            method = ("normal_range" if st in ESTABLISHED
                      else "14_day" if st == "learning" and part[k] is not None else None)
            out["ranges"][k] = {"state": st, "method": method,
                                **{f: v for f, v in ranges[k].items() if f != "state"}}
    return out


MIN_BASELINE_NIGHTS = 3
STEPS_MIN_BASELINE_DAYS = 7   # days of steps before activity balance counts (note_facts.STEPS_MIN_DAYS)

# ---------------------------------------------------------------- the normal range (version 2)
# HRV and resting heart rate: the 7-night average against the mean +/- 0.5 SD of the 28 nights
# before that week (docs/SCORES.md "Normal range"). Swift: Scores.normalRange (RingScores).
RANGE_RECENT_DAYS = 7         # d, d-1, ..., d-6 (Plews 2012; Vesterinen 2016; Javaloyes 2019)
RANGE_BASELINE_DAYS = 28      # d-7, ..., d-34 (the trials' 28-value reference)
RANGE_MIN_RECENT = 3          # valid nights in the 7, last night one of them (Plews 2014)
RANGE_MIN_BASELINE = 21       # valid nights in the 28 (product choice: 75 %)
RANGE_LEARN_NIGHTS = RANGE_RECENT_DAYS + RANGE_MIN_BASELINE   # nights worn until the range is ready
RANGE_BAND_SD = 0.5           # half-width of the band in sample SDs (Vesterinen 2016; Nuuttila 2022)
RANGE_FLOOR = {"hrv": 0.03, "resting_hr": 1.0}   # smallest half-width: ln units / bpm (Buchheit 2014)
RANGE_SLOPE = 20.0            # points lost per half-width outside the band (product choice)
RANGE_LOW_RHR_GRACE = 2.0     # resting HR gets full 100 up to 2 half-widths below its normal range
RANGE_LOW_RHR_SLOPE = 10.0    # gentle taper per half-width beyond 2 half-widths below (unusually low / fit check)
RANGE_KEYS = {"hrv": "hrv_night", "resting_hr": "resting_hr"}
ESTABLISHED = ("below", "within", "above")


def _range_value(kind: str, v) -> float | None:
    """The daily value on the working scale, or None for a missing night."""
    if v is None or isinstance(v, bool):
        return None
    v = float(v)
    if not math.isfinite(v) or v <= 0:
        return None
    return math.log(v) if kind == "hrv" else v


def _natural(kind: str, x: float) -> float:
    """Working scale back to ms or bpm, for display."""
    return math.exp(x) if kind == "hrv" else x


def normal_range(kind: str, nights: list) -> dict:
    """nights[i] is the raw nightly value (hrv_night or resting_hr) of day d - i,
    i = 0 .. RANGE_RECENT_DAYS + RANGE_BASELINE_DAYS - 1. A shorter list counts the
    missing tail as missing nights; anything past index 34 is ignored."""
    n_total = RANGE_RECENT_DAYS + RANGE_BASELINE_DAYS
    xs = [_range_value(kind, nights[i]) if i < len(nights) else None for i in range(n_total)]
    recent = [x for x in xs[:RANGE_RECENT_DAYS] if x is not None]
    base = [x for x in xs[RANGE_RECENT_DAYS:] if x is not None]
    out = {"state": None, "recent_nights": len(recent), "baseline_nights": len(base),
           "avg7": None, "low": None, "high": None, "points": None,
           "m7": None, "mean": None, "sd": None, "half": None}
    if xs[0] is None:
        out["state"] = "missing"
        return out
    if len(recent) < RANGE_MIN_RECENT or len(base) < RANGE_MIN_BASELINE:
        out["state"] = "learning"
        return out
    m7 = sum(recent) / len(recent)
    mean = sum(base) / len(base)
    sd = math.sqrt(sum((x - mean) * (x - mean) for x in base) / (len(base) - 1))
    half = max(RANGE_BAND_SD * sd, RANGE_FLOOR[kind])
    lo, hi = mean - half, mean + half
    if m7 < lo:
        state = "below"
    elif m7 > hi:
        state = "above"
    else:
        state = "within"
    if kind == "hrv" and state == "below":
        points = _clamp(100.0 - RANGE_SLOPE * ((lo - m7) / half))
    elif kind == "resting_hr" and state == "above":
        points = _clamp(100.0 - RANGE_SLOPE * ((m7 - hi) / half))
    elif kind == "resting_hr" and state == "below":
        dist = (lo - m7) / half
        points = 100.0 if dist <= RANGE_LOW_RHR_GRACE else _clamp(100.0 - RANGE_LOW_RHR_SLOPE * (dist - RANGE_LOW_RHR_GRACE))
    else:
        points = 100.0
    out.update(state=state, points=points, m7=m7, mean=mean, sd=sd, half=half,
               avg7=_natural(kind, m7), low=_natural(kind, lo), high=_natural(kind, hi))
    return out


RANGE_UNTIL = " Until then this compares last night with your 14-day average."


def _tenth(x: float, direction: int) -> str:
    """x at one decimal, rounded down (direction -1) or up (+1) rather than to the nearest. Decided on
    the printed number, as Swift does: f"{x:.1f}", then one step if that went the wrong way."""
    s = f"{x:.1f}"
    v = float(s)
    if direction < 0 and v > x:
        return f"{v - 0.1:.1f}"
    if direction > 0 and v < x:
        return f"{v + 0.1:.1f}"
    return s


def range_text(kind: str, status: dict | None) -> str | None:
    """The status line under the HRV or resting heart rate contributor (`status` is
    readiness["ranges"][kind]); None when last night's value is missing."""
    if not status or status["state"] == "missing":
        return None
    unit = "ms" if kind == "hrv" else "bpm"
    st = status["state"]
    if st in ESTABLISHED:
        avg, low, high = (f"{status[k]:.1f}" for k in ("avg7", "low", "high"))
        # The state is decided on the unrounded values. When the average and the edge it is outside
        # would print the same number, the edge is rounded towards the range's inside instead, and if
        # that is not enough the average away from it, so a Below or Above line never shows the
        # average on its edge (or inside the range).
        if st == "below" and avg == low:
            low = _tenth(status["low"], +1)
            if low == avg:
                avg = _tenth(status["avg7"], -1)
        elif st == "above" and avg == high:
            high = _tenth(status["high"], -1)
            if high == avg:
                avg = _tenth(status["avg7"], +1)
        suffix = ""
        if kind == "resting_hr" and st != "within":
            half = status.get("half")
            if not half or half <= 0:
                half = (status["high"] - status["low"]) / 2.0
            if st == "below":
                dist = (status["low"] - status["avg7"]) / half if half > 0 else 0.0
                if dist <= RANGE_LOW_RHR_GRACE:
                    word = "Slightly below"
                else:
                    word = "Lower than"
                    suffix = ". Check ring fit if unexpected."
            else:
                dist = (status["avg7"] - status["high"]) / half if half > 0 else 0.0
                word = "Slightly above" if dist <= RANGE_LOW_RHR_GRACE else "Higher than"
        else:
            word = {"below": "Below", "within": "Within", "above": "Above"}[st]
        return (f"{word} your usual range \u00b7 7-night average {avg} {unit} "
                f"(usual {low}\u2013{high}){suffix}")
    if status["baseline_nights"] < RANGE_MIN_BASELINE:
        # Every recorded night of the 35 counts, so the number grows each morning from the first night
        # (the baseline alone would sit at 0 for the whole first week). With a night every day the range
        # is ready at RANGE_LEARN_NIGHTS; while learning the sum is always below it.
        have = status.get("recent_nights", 0) + status["baseline_nights"]
        text = (f"Learning your usual range: {min(have, RANGE_LEARN_NIGHTS - 1)} "
                f"of {RANGE_LEARN_NIGHTS} nights.")
    else:
        text = (f"Needs {RANGE_MIN_RECENT} of the last {RANGE_RECENT_DAYS} nights for a 7-night average "
                f"({status['recent_nights']} so far).")
    return text + (RANGE_UNTIL if status.get("method") == "14_day" else "")


def baseline(history: list[dict]) -> dict:
    """Mean of each metric over prior days (caller passes ~14 days). A metric has
    no baseline until it was seen on at least MIN_BASELINE_NIGHTS days, so one
    early night can't swing Readiness. Steps need STEPS_MIN_BASELINE_DAYS: a week's usual, so one or
    two quiet first days don't make a normal walk look like a big jump in activity balance."""
    out = {}
    for k in ("resting_hr", "hrv_night", "temp_night", "steps"):
        xs = [h[k] for h in history if h.get(k) is not None
              and (h[k] >= 0 if k == "steps" else body_value(h[k]) is not None)]
        need = STEPS_MIN_BASELINE_DAYS if k == "steps" else MIN_BASELINE_NIGHTS
        out[k] = sum(xs) / len(xs) if len(xs) >= need else None
    out["nights"] = max(sum(body_value(h.get(k)) is not None for h in history)
                        for k in ("resting_hr", "hrv_night", "temp_night"))
    return out


def daily(db_metrics_fn, d, lookback=14) -> dict:
    """Compute all three scores for date d using store.day_metrics-like callable. Reads d and the
    max(lookback, 34) days before it: the 14-day baseline and the normal-range windows."""
    m = db_metrics_fn(d)
    span = RANGE_RECENT_DAYS + RANGE_BASELINE_DAYS            # 35: d, d-1, ..., d-34
    older = [db_metrics_fn(d - timedelta(days=i)) for i in range(1, max(lookback, span - 1) + 1)]
    hist = older[:lookback]                                   # the 14 days before (version 1)
    nights = [m] + older[:span - 1]
    ranges = {k: normal_range(k, [n.get(RANGE_KEYS[k]) for n in nights]) for k in ("hrv", "resting_hr")}
    usual_mid = usual_sleep_midpoint([n.get("sleep") for n in older[:SLEEP_TIMING_WINDOW_DAYS]])
    t_tol = temp_tolerance([n.get("temp_night") for n in older[:TEMP_RANGE_WINDOW_DAYS]])
    sl = sleep_score(m["sleep"], usual_midpoint=usual_mid)
    prev = hist[0]["steps"] if hist else None
    return {
        "date": m["date"], "metrics": {k: v for k, v in m.items() if k != "sleep"},
        "sleep": sl, "activity": activity_score(m),
        "readiness": readiness_score(m, baseline(hist), sl["score"], prev, ranges, temp_tol=t_tol),
        "hypnogram": [(t.isoformat(timespec="minutes"), s, n) for t, s, n in (m["sleep"] or {}).get("stages", [])],
    }


def kcal(small_cal):
    """Ring reports calories in small calories (x10 protocol) -> kcal."""
    return None if small_cal is None else round(small_cal / 1000, 1)


def _hm(minutes: int) -> str:
    return f"{minutes // 60}h {minutes % 60:02d}m"


def _flagged(r: dict) -> str:
    """The readiness sentence when a 7-night average is outside its normal range in the
    direction that lowers Readiness; "" otherwise."""
    rg = r.get("ranges") or {}
    hrv_low = (rg.get("hrv") or {}).get("state") == "below"
    rhr_high = (rg.get("resting_hr") or {}).get("state") == "above"
    if hrv_low and rhr_high:
        return (" Your 7-night HRV average is below your usual range, and your resting heart rate"
                " average is above it.")
    if hrv_low:
        return " Your 7-night HRV average is below your usual range."
    if rhr_high:
        return " Your 7-night resting heart rate average is above your usual range."
    return ""


# Readiness's first sentence on a capped day with a score of 85 or more: no band word, so it never
# sits next to a different band label (docs/SCORES.md D5).
READINESS_CAPPED = "Go steady today: normal day, don't overreach."


def insights(day: dict, body_signals: bool = False) -> dict:
    """One plain-English line per score: why it is what it is, what to do. `body_signals` is the
    morning note's body rule for the same day (note_facts "body_signals"), which caps Readiness's
    first sentence like a flagged range."""
    out = {}
    sl, raw = day["sleep"], day.get("sleep_raw")
    mins = {}
    for _, s, m in (raw or {}).get("stages", []):
        if m > 0:  # as in sleep_score (S3)
            mins[s] = mins.get(s, 0) + m
    unreadable = any(s not in ("light", "deep", "rem", "awake") for s in mins)
    if sl["score"] is None or not raw:
        out["sleep"] = ("The ring recorded a session, but some stages were unreadable and no sleep could be confirmed."
                        if unreadable else "No sleep recorded. Wear the ring overnight and sync in the morning.")
    else:
        asleep = sum(mins.get(k, 0) for k in ("light", "deep", "rem"))
        weak = sorted(sl["parts"].items(), key=lambda kv: kv[1])[:2]
        total_why = (f"long night ({_hm(asleep)} vs 7\u20139h target)" if asleep > 540
                     else f"short night ({_hm(asleep)} vs 7h+ target)")
        why = {"total": total_why, "rem": f"low REM ({mins.get('rem', 0)} min)",
               "deep": f"little deep sleep ({mins.get('deep', 0)} min)",
               "efficiency": "low sleep efficiency" if unreadable else "lots of time awake in bed",
               "restfulness": "restless night", "timing": "late or irregular bedtime"}
        lows = [why[k] for k, v in weak if v < 80]
        # Never after a night over 9 hours, whichever part is low: REM counts as a share of the time asleep,
        # which a long night thins out, and more time in bed would not help.
        earlier = asleep <= 540 and any(k in ("total", "rem") for k, v in weak if v < 80)
        out["sleep"] = (f"{_hm(asleep)} asleep. " + ("Held back by " + " and ".join(lows) + "." if lows
                        else "Solid on every contributor.") +
                        (" Aim for an earlier bedtime tonight." if earlier else ""))
        if unreadable:
            out["sleep"] += " Efficiency uses the full time in bed, including unreadable minutes."
    r = day["readiness"]
    if r["score"] is None:
        out["readiness"] = "No readiness yet: needs a night of sleep data."
    else:
        have = set(r["parts"])
        flagged = _flagged(r)
        # A 7-night average outside the range in the direction that lowers Readiness is the studies'
        # signal to go easy, and the morning note's body rule (resting HR and skin temperature both up)
        # asks for an easier day: then the first sentence is never "Good to go.", whatever the score.
        capped = bool(flagged) or body_signals is True
        msg = ("Take it a bit easier today." if r["score"] < 70 else "Fair: normal day, don't overreach."
               if r["score"] < 85 else READINESS_CAPPED if capped else "Good to go.")
        if r.get("calibrating"):
            n = min(r.get("nights", 0), MIN_BASELINE_NIGHTS)
            msg += (f" Calibrating: {n} of {MIN_BASELINE_NIGHTS} nights of baseline so far; resting HR, HRV"
                    " and temperature join once it's complete.")
        elif not {"resting_hr", "hrv"} & have:
            msg += " Resting HR and HRV weren't recorded last night."
        elif flagged:
            msg += flagged
        else:
            low = min(r["parts"].items(), key=lambda kv: kv[1])
            names = {"resting_hr": "resting heart rate", "hrv": "HRV balance", "temperature": "skin temperature",
                     "sleep": "previous night's sleep", "activity_balance": "activity balance"}
            msg += f" Weakest contributor: {names.get(low[0], low[0])} ({low[1]})."
        out["readiness"] = msg
    a, steps = day["activity"], day["metrics"].get("steps")
    if a["score"] is None or steps is None:
        out["activity"] = "No activity data for this day."
    else:
        left = max(0, 10000 - steps)
        # 10,000 is the Activity score's fixed reference, not the day's target (0.5.2, issue 23).
        out["activity"] = f"{steps:,} steps" + (". The Activity score's steps part is full at 10,000." if left
                                                else ": the Activity score's steps part is full.")
    return out

