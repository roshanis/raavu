"""Facts for the morning note, and the plain note written from them.

Pure and deterministic: this module reads ring.db through store.py and does
nothing else. No subprocess, no network, no file writes, no clock (the day is
an argument). The facts are worked out here, in code, and nothing is sent
anywhere. REASON_TEXT explains the reason codes of notes saved in ring.db while
Claude could still word them. See docs/PRIVACY.md.
"""
import statistics
from datetime import date, datetime, time, timedelta

import store

MIN_NIGHT_MIN = 180        # valid night: sleep record length in minutes, inclusive
MAX_NIGHT_MIN = 960
WINDOW_DAYS = 28           # prior window: wake days today-1 ... today-28
BASELINE_MAX = 14          # "usual" uses the most recent 14 valid prior nights
EARLY_AT = 7               # comparisons start at 7 valid prior nights
SETTLED_AT = 14            # and are called settled at 14
SHORT_NIGHT_MIN = 360      # fixed short-night rule, allowed from night 1
LENGTH_DIFF_MIN = 45
BEDTIME_DIFF_MIN = 45
STEPS_FEWER = 0.75
STEPS_MORE = 1.25
STEPS_MIN_DAYS = 7
STEPS_WINDOW = (2, 15)     # steps "usual": days today-2 ... today-15
BODY_RHR_BPM = 5
BODY_TEMP_C = 0.5
EDGE = 1e-9  # same tolerance as body_drift.EDGE: a value exactly on a limit counts

_CHECK_NAMES = (
    ("check_layout", "layout"), ("check_charset", "characters"), ("check_length", "length"),
    ("check_placeholder", "placeholders"), ("check_phrase", "fixed words"),
    ("check_binding", "sentence order"), ("check_number", "numbers"), ("check_meta", "error text"),
    ("check_medical", "health words"), ("check_judgement", "comparisons"), ("check_advice", "advice"),
    ("check_feeling", "feelings"), ("check_words", "word list"), ("check_final", "final"),
)

REASON_TEXT = {
    "none": "Nothing was sent to Claude for this note.",
    "setting_unreadable": "The morning note setting could not be read, so nothing was sent.",
    "engine_plain": "You chose plain notes, so nothing is sent.",
    "nothing_to_send": "Last night's sleep record was missing, under 3 hours or over 16 hours, so nothing was sent.",
    "recomputed": "The data for this day changed after the morning step ran, so this note was worked out again. "
                  "Nothing was sent to Claude for it.",
    "body_signals": "Today's note uses fixed wording, so nothing was sent.",
    "internal_error": "Something went wrong in this project's note code, so the plain note is shown.",
    "not_installed": "The Claude tool was not found on this Mac, so nothing was sent.",
    "logged_out": "Claude needs you to sign in again: open Terminal, type claude, and follow the sign-in steps.",
    "login_not_readable": "Claude is signed in, but Ring Sync could not read the sign-in in the background, "
                          "so nothing was sent.",
    "login_not_readable_sent": "Claude is signed in, but Ring Sync could not read the sign-in in the background. "
                               "The phrases below were sent, but Claude did not answer them.",
    "api_key_in_use": "Claude is set up with a pay-per-use key on this Mac. The note only uses your Claude "
                      "subscription, so nothing was sent.",
    "unknown_option": "The Claude tool on this Mac does not accept an option the note needs. It may need an update.",
    "login_expired": "Claude's sign-in has expired. Sign in again in Terminal.",
    "model_unavailable": "The Claude tool did not accept the note's model setting.",
    "usage_limit": "Your Claude usage limit was reached, so the plain note is shown.",
    "service_busy": "Claude was busy, so the plain note is shown.",
    "no_network": "The Mac could not reach Claude, so the plain note is shown.",
    "timeout": "Claude took too long, so the plain note is shown.",
    "no_time_left": "There was not enough time left for Claude, so the plain note is shown.",
    "started": "The AI step was stopped because it took too long, so the plain note is shown.",
    "empty_reply": "Claude's reply was empty.",
    "odd_reply": "Claude's reply could not be read.",
    "error_reply": "Claude reported a problem.",
    "declined": "Claude did not write a note that met the rules.",
    **{code: f'Claude\'s wording did not pass the safety check "{name}", so the plain note is shown.'
       for code, name in _CHECK_NAMES},
}

def fmt_length(minutes: int) -> str:
    """415 -> "6h 55m" (same format as scores._hm and the template's hm())."""
    return f"{minutes // 60}h {minutes % 60:02d}m"


# ---------------------------------------------------------------- reading ring.db

def _night(db, d: date):
    """(start, end, length in minutes) of the sleep record that ended on day d, or None.
    Only start and end are used; sleep stages never are."""
    win = store.sleep_window_for_day(db, d)
    if not win:
        return None
    start, end = win
    return start, end, int((end - start).total_seconds() // 60)


def _valid(night) -> bool:
    return night is not None and MIN_NIGHT_MIN <= night[2] <= MAX_NIGHT_MIN


def _steps(db, d: date):
    """Same value as store.day_metrics(db, d)["steps"], reading only the steps samples."""
    rows = store.series(db, "steps", *_day_bounds(d))
    return int(sum(v for _, v in rows)) if rows else None


def _day_bounds(d: date):
    day0 = datetime.combine(d, time())
    return day0, day0 + timedelta(days=1)


def _night_body(db, night):
    """(resting_hr, temp_night) in the record window: the same values as
    store.day_metrics()["resting_hr"] and ["temp_night"], reading only hr and temp."""
    start, end = night[0], night[1]
    hr = [v for _, v in store.series(db, "hr", start, end)]
    temp = store._body([v for _, v in store.series(db, "temp", start, end)])
    return store._robust_resting_hr(hr), (sum(temp) / len(temp) if temp else None)


def _after_noon(t) -> int:
    """Minutes after noon, so 23:50 and 00:10 are 20 minutes apart."""
    return (t.hour * 60 + t.minute - 720) % 1440


def _clock(x: float) -> str:
    m = (round(x) + 720) % 1440
    return f"{m // 60:02d}:{m % 60:02d}"


def _compare(diff, lo, hi, words):
    if diff <= lo:
        return words[0]
    if diff >= hi:
        return words[2]
    return words[1]


def compute(db, today: date, metrics_for=None) -> dict:
    """The bundle {"day", "facts", "values", "local"} for wake day `today` (spec 3.2)."""
    def get_night(d: date):
        if metrics_for is not None:
            sl = metrics_for(d)["sleep"]
            if not sl:
                return None
            start, end = sl["start"], sl["end"]
            return start, end, int((end - start).total_seconds() // 60), d
        n = _night(db, d)
        return None if n is None else (*n, d)

    def get_steps(d: date):
        return metrics_for(d)["steps"] if metrics_for is not None else _steps(db, d)

    def get_body(night):
        if metrics_for is not None:
            m = metrics_for(night[3])
            return m["resting_hr"], m["temp_night"]
        return _night_body(db, night)

    tonight = get_night(today)
    prior = []                                   # valid prior nights, newest first
    for i in range(1, WINDOW_DAYS + 1):
        n = get_night(today - timedelta(days=i))
        if _valid(n):
            prior.append(n)
    baseline = prior[:BASELINE_MAX]
    nb = len(prior)
    stage = "learning" if nb < EARLY_AT else ("early" if nb < SETTLED_AT else "settled")

    if tonight is None:
        last = "missing"
    elif tonight[2] < MIN_NIGHT_MIN:
        last = "partial"
    elif tonight[2] > MAX_NIGHT_MIN:
        last = "unclear"
    else:
        last = "recorded"

    values = {}
    if last in ("recorded", "partial"):
        values["bedtime"] = tonight[0].strftime("%H:%M")
        values["wake_time"] = tonight[1].strftime("%H:%M")

    short = length_vs = bed_vs = None
    if last == "recorded":
        length = tonight[2]
        values["night_length"] = fmt_length(length)
        short = length < SHORT_NIGHT_MIN
        if stage != "learning":
            usual_len = round(statistics.median(n[2] for n in baseline))
            length_vs = _compare(length - usual_len, -LENGTH_DIFF_MIN, LENGTH_DIFF_MIN,
                                 ("shorter", "about the same", "longer"))
            values["usual_night_length"] = fmt_length(usual_len)
            usual_bed = round(statistics.median(_after_noon(n[0]) for n in baseline))  # compare what is shown
            bed_vs = _compare(_after_noon(tonight[0]) - usual_bed, -BEDTIME_DIFF_MIN, BEDTIME_DIFF_MIN,
                              ("earlier", "about the same", "later"))
            values["usual_bedtime"] = _clock(usual_bed)

    steps = get_steps(today - timedelta(days=1))
    steps = steps if steps is not None and steps >= 0 else None
    steps_rec = "recorded" if steps is not None else "not recorded"
    steps_vs = None
    if steps is not None:
        values["steps_yesterday"] = "1 step" if steps == 1 else f"{steps:,} steps"
        if stage != "learning":
            earlier = [s for s in (get_steps(today - timedelta(days=i))
                                   for i in range(STEPS_WINDOW[0], STEPS_WINDOW[1] + 1)) if s is not None and s >= 0]
            if len(earlier) >= STEPS_MIN_DAYS and (usual := statistics.median(earlier)) > 0:
                ratio = steps / usual
                steps_vs = "fewer" if ratio < STEPS_FEWER else ("more" if ratio > STEPS_MORE else "about the same")

    body, body_inputs = False, None
    if last == "recorded":
        rhr, temp = get_body(tonight)
        if rhr is not None and temp is not None:
            both = []
            for n in prior:
                r, t = get_body(n)
                if r is not None and t is not None:
                    both.append((r, t))
                    if len(both) == BASELINE_MAX:
                        break
            if len(both) >= BASELINE_MAX:
                rhr_usual = statistics.median(r for r, _ in both)
                temp_usual = statistics.median(t for _, t in both)
                # EDGE: a value exactly on a limit counts, even when the subtraction is not exact in binary
                # (35.3 - 35.0 is 0.29999...), as in body_drift (N8).
                body = (rhr - rhr_usual >= BODY_RHR_BPM - EDGE) and (temp - temp_usual >= BODY_TEMP_C - EDGE)
                body_inputs = {"resting_hr": round(rhr, 2), "resting_hr_usual": round(rhr_usual, 2),
                               "temp_night": round(temp, 2), "temp_night_usual": round(temp_usual, 2)}

    if body:
        suggestion = "none"
    elif last == "recorded" and (short or length_vs == "shorter") and length_vs != "longer" and bed_vs != "earlier":
        suggestion = "earlier_night"
    elif bed_vs == "later":
        suggestion = "usual_bedtime"
    else:
        suggestion = "none"

    facts = {"data_stage": stage, "last_night": last, "short_night": short,
             "night_length_vs_usual": length_vs, "bedtime_vs_usual": bed_vs,
             "steps_yesterday": steps_rec, "steps_yesterday_vs_usual": steps_vs,
             "body_signals": body, "suggestion": suggestion}
    recorded = nb + (1 if last == "recorded" else 0)
    local = {"baseline_nights": nb, "nights_recorded": recorded,
             "nights_recorded_text": ("no nights" if recorded == 0 else "1 night" if recorded == 1 else
                                      f"{recorded} nights") + " from the last four weeks"
                                     + (", counting last night" if last == "recorded" else ""),
             "body_inputs": body_inputs}
    return {"day": today.isoformat(), "facts": facts, "values": values, "local": local}


# ---------------------------------------------------------------- the plain note

_T1 = {
    "recorded": "Your ring's sleep record last night was {night_length}, from {bedtime} to {wake_time}.",
    "partial": "The ring's sleep record last night was only a short stretch ({bedtime} to {wake_time}), "
               "so it may not have been worn all night.",
    "missing": "The ring sent no sleep record for last night. If you wore it, the record may still arrive "
               "with a later sync.",
    "unclear": "Last night's sleep record looks unusual, so this note leaves it out.",
}
_T2_SHORT = {
    "shorter": "That is a short night, and shorter than your usual {usual_night_length}.",
    "about the same": "That is a short night, close to your usual {usual_night_length}.",
    "longer": "That is a short night, though longer than your usual {usual_night_length}.",
}
_T2_SHORT_OTHER = "That is a short night (under 6 hours)."
_T2 = {
    "shorter": "That is shorter than your usual {usual_night_length}.",
    "longer": "That is longer than your usual {usual_night_length}.",
    "about the same": "That is close to your usual {usual_night_length}.",
}
_T3 = {
    "later": "You went to sleep later than your usual {usual_bedtime}.",
    "earlier": "You went to sleep earlier than your usual {usual_bedtime}.",
}
_T5_END = {"fewer": ", fewer than usual.", "more": ", more than usual.", "about the same": ", about your usual."}
_T5_NONE = "The ring has no step count for yesterday."
_T6 = ("Your ring's overnight readings were a little different from your usual. "
       "If you feel like it, take today a bit easier.")
_T7 = {"earlier_night": "An earlier night tonight may help.",
       "usual_bedtime": "Going to bed around your usual time tonight may help."}
_T8 = {
    "learning": "The ring is still learning your normal: it has {nights_recorded_text}. "
                "Comparisons with your usual start once there are 7 nights before last night, and settle at 14.",
    "early": "Comparisons with your usual are still early: they use {baseline_nights} nights and settle after 14.",
}


def plain_sentences(bundle: dict) -> str:
    """T1, T2, T3, T5 and T7 joined by single spaces."""
    f, v = bundle["facts"], bundle["values"]
    out = []
    t1 = _T1.get(f["last_night"])
    if t1:
        out.append(t1.format(**v))
    length_vs = f.get("night_length_vs_usual")
    if f.get("short_night") is True:
        out.append(_T2_SHORT.get(length_vs, _T2_SHORT_OTHER).format(**v))
    elif length_vs in _T2:
        out.append(_T2[length_vs].format(**v))
    if f.get("bedtime_vs_usual") in _T3:
        out.append(_T3[f["bedtime_vs_usual"]].format(**v))
    if f.get("steps_yesterday") == "recorded":
        out.append("Yesterday the ring counted " + v["steps_yesterday"]
                   + _T5_END.get(f.get("steps_yesterday_vs_usual"), "."))
    elif f["last_night"] != "missing":
        out.append(_T5_NONE)
    if f.get("suggestion") in _T7:
        out.append(_T7[f["suggestion"]])
    return " ".join(out)


def body_sentence(bundle: dict) -> str:
    """T6 or ""."""
    return _T6 if bundle["facts"].get("body_signals") is True else ""


def plain_text(bundle: dict) -> str:
    """plain_sentences + body_sentence (stored in column plain)."""
    return " ".join(s for s in (plain_sentences(bundle), body_sentence(bundle)) if s)


def fixed_sentence(bundle: dict) -> str:
    """T8 or "" (stored in column fixed, shown under either note)."""
    t8 = _T8.get(bundle["facts"]["data_stage"])
    return t8.format(**bundle["local"]) if t8 else ""
