"""Battery drain and Mac-link statistics (pure functions).

Readings are (datetime, percent, charging) tuples in time order. A drain rate
is measured between two consecutive readings only when neither is charging,
the first isn't within 30 minutes after a charging reading, and both are at
least 10% (the gauge is unreliable near empty). The "time left" projection is
time-weighted: battery used divided by hours, summed over the valid intervals,
so two readings a minute apart cannot dominate it. With under 3 hours of valid intervals in all there is
no rate and no time left: a sync reads the level twice, and one percent less a minute later is 60% an hour.

"Charge soon" (warn) is set only when the battery is actually low: the latest reading is 25% or less,
or under 12 hours are left at the recent rate. A full ring that drains fast (100% at 4.7% an hour is
21 hours) gets the plain estimate, no warning.
"""
from datetime import date, datetime, timedelta

MIN_PCT = 10
AFTER_CHARGE = timedelta(minutes=30)
WINDOW = timedelta(hours=48)
WARN_PCT = 25     # warn at this level or below
WARN_HOURS = 12   # or with fewer hours left than this
PROJECTION_MIN_HOURS = 3  # fewer hours of valid intervals give no estimate
SAMPLE_MINUTES = 5  # link logger interval


def _intervals(readings):
    """[(midpoint, % used, hours)] between valid consecutive readings."""
    out, last_charge = [], None
    rs = sorted(readings, key=lambda x: x[0])
    for (t0, p0, c0), (t1, p1, c1) in zip(rs, rs[1:]):
        if c0:
            last_charge = t0
        if c0 or c1 or p0 is None or p1 is None or p0 < MIN_PCT or p1 < MIN_PCT:
            continue
        if last_charge is not None and t0 - last_charge < AFTER_CHARGE:
            continue
        hours = (t1 - t0).total_seconds() / 3600
        if hours <= 0 or p1 > p0:
            continue
        out.append((t0 + (t1 - t0) / 2, p0 - p1, hours))
    return out


def drain_rates(readings):
    """[(midpoint, %/hour)] between valid consecutive readings."""
    return [(mid, round(used / hours, 2)) for mid, used, hours in _intervals(readings)]


def projection(readings, now: datetime) -> dict:
    """Battery used per hour over the intervals of the last 48 h before `now` (total
    % used divided by total hours) and the resulting time left, once those intervals
    add up to PROJECTION_MIN_HOURS. Readings taken
    after `now` are left out, so a build for an earlier day does not use them."""
    readings = [x for x in readings if x[0] <= now]
    recent = [x for x in _intervals(readings) if now - x[0] <= WINDOW]
    last = max(readings, key=lambda x: x[0]) if readings else None
    span = sum(hours for _, _, hours in recent)
    if round(span, 6) < PROJECTION_MIN_HOURS or last is None or last[1] is None:
        return {"rate_pct_per_h": None, "hours_left": None, "days_left": None,
                "warn": should_warn(last, None)}
    rate = round(sum(used for _, used, _ in recent) / span, 2)
    hours = round(last[1] / rate, 1) if rate > 0 else None
    return {"rate_pct_per_h": rate, "hours_left": hours,
            "days_left": round(hours / 24, 1) if hours is not None else None,
            "warn": should_warn(last, hours)}


def should_warn(last, hours_left) -> bool:
    """"Charge soon": the latest reading (time, %, charging) is at WARN_PCT or below, or fewer than
    WARN_HOURS are left. False without a reading."""
    if last is None or last[1] is None:
        return False
    return last[1] <= WARN_PCT or (hours_left is not None and hours_left < WARN_HOURS)


def level_label(pct) -> str:
    if pct is None:
        return "unknown"
    return "very low" if pct <= 5 else f"{pct}%"


def link_hours_per_day(samples) -> dict:
    """samples: [(datetime, linked 0/1)] every SAMPLE_MINUTES -> {date: hours linked}."""
    out: dict[date, float] = {}
    for t, linked in samples:  # linked None = unknown: counted neither way
        out.setdefault(t.date(), 0.0)
        if linked == 1:
            out[t.date()] += SAMPLE_MINUTES / 60
    return {d: round(h, 2) for d, h in out.items()}
