"""Battery drain and Mac-link statistics (pure functions).

Readings are (datetime, percent, charging) tuples in time order. A drain rate
is measured between two consecutive readings only when neither is charging,
the first isn't within 30 minutes after a charging reading, and both are at
least 10% (the gauge is unreliable near empty). The "time left" projection is
time-weighted: battery used divided by hours, summed over the valid intervals,
so two readings a minute apart cannot dominate it. With under 3 hours of valid intervals in all there is
no rate and no time left: a sync reads the level twice, and one percent less a minute later is 60% an hour.
A rate of 0 while the latest reading is lower than the last one counted is no answer either, so none is given.

A sync pulls the level down for a while, and afterwards it comes back. That dip is no battery used, so its
readings are left out: a fall within 20 minutes that is back within 6 hours, at no more than the level before
it. The time goes on from the reading before the dip to the one after it. A rise that isn't such a recovery is
a charge between two syncs, and that stretch is left out, use and hours. A fall in the last 20 minutes of a
stretch waits until a later reading shows whether it was a dip. Both times are choices, not measured on a ring.

"Charge soon" (warn) is set only when the battery is actually low: the latest reading is 25% or less,
or under 12 hours are left at the recent rate. A full ring that drains fast (100% at 4.7% an hour is
21 hours) gets the plain estimate, no warning.
"""
from datetime import date, datetime, timedelta

MIN_PCT = 10
AFTER_CHARGE = timedelta(minutes=30)
DIP = timedelta(minutes=20)     # longer than a sync takes: a fall over more than this is battery used
RECOVERY = timedelta(hours=6)   # a ring in use has used up by then what a dip gives back: a later rise is a charge
WINDOW = timedelta(hours=48)
WARN_PCT = 25     # warn at this level or below
WARN_HOURS = 12   # or with fewer hours left than this
PROJECTION_MIN_HOURS = 3  # fewer hours of valid intervals give no estimate
SAMPLE_MINUTES = 5  # link logger interval


def _stretches(readings):
    """The valid readings [(time, %)] between two charges, as one list per stretch, without the readings of
    a sync's dip. In a stretch the time goes up and the level never does."""
    out, stretch, last_charge = [], [], None
    for t, pct, charging in sorted(readings, key=lambda x: x[0]):
        if charging:
            last_charge = t
        valid = not charging and pct is not None and pct >= MIN_PCT and (
            last_charge is None or t - last_charge >= AFTER_CHARGE)
        if stretch and (not valid or t == stretch[-1][0]):
            out.append(stretch)
            stretch = []
        if not valid:
            continue
        if stretch and pct > stretch[-1][1]:
            before = [i for i, (_, level) in enumerate(stretch) if level >= pct]
            low = stretch[-1][0]
            if before and low - stretch[before[-1]][0] <= DIP and t - low <= RECOVERY:
                del stretch[before[-1] + 1:]
            else:  # a charge between two syncs
                out.append(stretch)
                stretch = []
        stretch.append((t, pct))
    if stretch:
        out.append(stretch)
    return [_settled(s) for s in out]


def _settled(stretch):
    """A stretch without the fall of its last 20 minutes, which may be a dip that no later reading shows yet."""
    end = stretch[-1][0]
    before = next(level for t, level in stretch if end - t <= DIP)
    return [x for x in stretch if x[1] >= before]


def _intervals(readings):
    """[(midpoint, % used, hours)] between the consecutive readings of each stretch."""
    return [(t0 + (t1 - t0) / 2, p0 - p1, (t1 - t0).total_seconds() / 3600)
            for s in _stretches(readings) for (t0, p0), (t1, p1) in zip(s, s[1:])]


def drain_rates(readings):
    """[(midpoint, %/hour)] for each of those intervals."""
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
    if rate == 0 and last[1] < _stretches(readings)[-1][-1][1]:  # the only fall is one that waits
        return {"rate_pct_per_h": None, "hours_left": None, "days_left": None,
                "warn": should_warn(last, None)}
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
