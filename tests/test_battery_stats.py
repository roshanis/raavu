from datetime import date, datetime, timedelta

import battery_stats as B

T = datetime(2026, 1, 10, 8, 0)


def r(h, pct, chg=False):
    return (T + timedelta(hours=h), pct, chg)


def test_drain_rates_skip_charging_recent_charge_and_low():
    hist = [r(0, 100, True), r(0.25, 99), r(2, 95), r(4, 91), r(6, 8), r(7, 6)]
    rates = B.drain_rates(hist)
    # 0->0.25 starts on a charging reading; 0.25 is within 30 min of charging; readings < 10% excluded
    assert rates == [(T + timedelta(hours=3), 2.0)]


def test_negative_drain_ignored():
    assert B.drain_rates([r(0, 50), r(2, 60)]) == []


def test_projection_uses_last_48h():
    hist = [r(-100, 90), r(-99, 10)] + [r(h, 100 - 2 * h) for h in range(0, 20, 2)]
    p = B.projection(hist, now=T + timedelta(hours=18))
    assert p["rate_pct_per_h"] == 2.0
    assert p["hours_left"] == 64 / 2.0  # last reading (h=18) is 64%
    assert p["days_left"] == round(32 / 24, 1)
    assert p["warn"] is False


def test_projection_warns_when_the_level_is_low():
    hist = [r(0, 40), r(5, 20)]                       # 4 %/h, 5 hours left from 20 %
    p = B.projection(hist, now=T + timedelta(hours=5))
    assert p["hours_left"] == 5.0 and p["warn"] is True
    # 25 % or less warns even with plenty of time left at a slow rate
    slow = B.projection([r(0, 30), r(10, 25)], now=T + timedelta(hours=10))
    assert slow["hours_left"] == 50.0 and slow["warn"] is True
    assert B.projection([r(0, 31), r(10, 26)], now=T + timedelta(hours=10))["warn"] is False


def test_a_full_ring_that_drains_fast_does_not_warn():
    # The screenshot's case: 100 % right after a charge, 4.7 %/h over the last 48 hours = 21 hours left.
    # Under the old 30-hour rule this said "Charge soon" on a full ring.
    hist = [r(-30, 100, True)] + [r(-27 + 3 * k, 90 - 14 * k) for k in range(6)] + [r(-6, 100, True), r(0, 100)]
    p = B.projection(hist, now=T)
    assert p["hours_left"] is not None and 12 <= p["hours_left"] < 30
    assert p["warn"] is False


def test_projection_warns_under_12_hours_left():
    # 60 % at 6 %/h: 10 hours left, warns although the level is well above 25 %
    p = B.projection([r(0, 78), r(3, 60)], now=T + timedelta(hours=3))
    assert p["hours_left"] == 10.0 and p["warn"] is True
    # 12 hours exactly does not
    assert B.projection([r(0, 75), r(3, 60)], now=T + timedelta(hours=3))["hours_left"] == 12.0
    assert B.projection([r(0, 75), r(3, 60)], now=T + timedelta(hours=3))["warn"] is False


def test_low_level_warns_without_an_estimate():
    assert B.projection([r(0, 20)], now=T)["warn"] is True               # one reading: no rate yet
    assert B.projection([r(0, 20)], now=T)["hours_left"] is None
    assert B.projection([r(0, 20, True)], now=T)["warn"] is True         # the rule is the level alone
    assert B.projection([r(0, 40), r(5, 20), r(6, 90, True)], now=T + timedelta(hours=6))["warn"] is False
    assert B.projection([], now=T)["warn"] is False
    assert B.projection([r(0, None)], now=T)["warn"] is False


def test_projection_needs_three_hours_of_readings():
    # A new ring's first two syncs, as seen on a real one: 2 % less in 2 minutes is not 60 % an hour.
    two = [(T, 93, False), (T + timedelta(minutes=2), 91, False)]
    none = {"rate_pct_per_h": None, "hours_left": None, "days_left": None, "warn": False}
    assert B.projection(two, now=T + timedelta(minutes=2)) == none
    assert B.projection([r(0, 90), r(2.99, 80)], now=T + timedelta(hours=3)) == none
    assert B.projection([r(0, 90), r(3, 84)], now=T + timedelta(hours=3))["rate_pct_per_h"] == 2.0
    # The hours add up over several stretches, and a low level warns without them.
    parts = [r(0, 90), r(1.5, 88), r(2, 95), r(3.5, 93)]
    assert B.projection(parts, now=T + timedelta(hours=4))["rate_pct_per_h"] == 1.33
    assert B.projection([r(0, 27), r(0.1, 25)], now=T + timedelta(hours=1))["warn"] is True


def test_projection_none_without_rates():
    assert B.projection([r(0, 100, True)], now=T)["hours_left"] is None


def test_projection_leaves_out_readings_after_now():
    early = [r(0, 90), r(12, 84), r(24, 78)]          # 0.5 % per hour
    later = [r(5000, 60), r(5002, 20), r(5004, 12)]   # months later, a much faster drain
    now = T + timedelta(hours=28)
    assert B.projection(early + later, now) == B.projection(early, now)
    assert B.projection(early + later, now)["rate_pct_per_h"] == 0.5
    assert B.projection(early + later, now)["hours_left"] == 156.0  # from 78 %, the last reading before now


def test_level_label():
    assert B.level_label(0) == "very low" and B.level_label(5) == "very low"
    assert B.level_label(6) == "6%" and B.level_label(None) == "unknown"


def test_link_hours_per_day():
    samples = [(datetime(2026, 1, 10, 0, 0) + timedelta(minutes=5 * i), 1 if i < 24 else 0) for i in range(48)]
    samples += [(datetime(2026, 1, 11, 9, 0), 1)]
    assert B.link_hours_per_day(samples) == {date(2026, 1, 10): 2.0, date(2026, 1, 11): round(5 / 60, 2)}


def test_projection_is_time_weighted():
    # sync-start and sync-end readings a minute apart: a 1% drop inside one sync
    # is 60 %/h on its own, but must not dominate the 12 hours between syncs
    m = 1 / 60
    hist = [r(0, 80), r(m, 80), r(12, 70), r(12 + m, 69)]
    p = B.projection(hist, now=T + timedelta(hours=12 + m))
    assert p["rate_pct_per_h"] == round(11 / 12.0, 2)  # 11% used over 12 hours
    assert p["hours_left"] == round(69 / round(11 / 12.0, 2), 1)
    assert p["warn"] is False
    # the per-interval rates shown on the drain chart are unchanged
    assert [x for _, x in B.drain_rates(hist)] == [0.0, round(10 / (12 - m), 2), 60.0]


def test_projection_weights_intervals_by_hours():
    hist = [r(0, 90), r(10, 80), r(11, 77)]  # 1 %/h for 10 h, then 3 %/h for 1 h
    p = B.projection(hist, now=T + timedelta(hours=11))
    assert p["rate_pct_per_h"] == round(13 / 11, 2)  # not the plain mean (1 + 3) / 2


def test_projection_keeps_exclusions():
    # charging, the 30 minutes after charging and readings under 10% stay out
    hist = [r(0, 100, True), r(0.25, 99), r(1, 98), r(4, 95), r(5, 9), r(7, 5)]
    p = B.projection(hist, now=T + timedelta(hours=7))
    assert p["rate_pct_per_h"] == 1.0  # only 1h -> 4h counts: 3% over 3 hours


# ---------------------------------------------------------------- nights

def night(day, start, start_pct, end, end_pct, rate=None, reason=None):
    return {"day": day, "start": start, "start_pct": start_pct, "end": end, "end_pct": end_pct,
            "rate": rate, "reason": reason}


def test_nights_measure_last_evening_reading_to_first_morning_reading():
    # T is 08:00 on 10 Jan. The 19:00 and 07:30 readings on either side are not the night's.
    hist = [r(-13, 99), r(-9.5, 95), r(-9.3, 92), r(-0.5, 55), r(1, 50), r(3, 48)]
    assert B.nights(hist) == [night(date(2026, 1, 10), datetime(2026, 1, 9, 22, 42), 92,
                                    datetime(2026, 1, 10, 7, 30), 55, rate=round(37 / (8 + 48 / 60), 2))]


def test_nights_window_edges():
    d0 = date(2026, 1, 10)
    # 17:59 belongs to no night; 18:00 is the evening side of the next morning's night
    assert B.nights([(datetime(2026, 1, 9, 17, 59), 90, False), (datetime(2026, 1, 10, 6, 0), 80, False)]) == []
    assert B.nights([(datetime(2026, 1, 9, 18, 0), 90, False), (datetime(2026, 1, 10, 6, 0), 80, False)]) == [
        night(d0, datetime(2026, 1, 9, 18, 0), 90, datetime(2026, 1, 10, 6, 0), 80, rate=0.83)]
    # 03:59 is still the evening side, 04:00 is the morning side
    assert B.nights([(datetime(2026, 1, 9, 22, 0), 90, False), (datetime(2026, 1, 10, 3, 59), 85, False)]) == []
    assert B.nights([(datetime(2026, 1, 9, 22, 0), 90, False), (datetime(2026, 1, 10, 4, 0), 84, False)]) == [
        night(d0, datetime(2026, 1, 9, 22, 0), 90, datetime(2026, 1, 10, 4, 0), 84, rate=1.0)]
    # 12:00 is the last minute of the morning side; 12:01 belongs to no night
    assert B.nights([(datetime(2026, 1, 9, 23, 0), 90, False), (datetime(2026, 1, 10, 12, 0), 77, False)]) == [
        night(d0, datetime(2026, 1, 9, 23, 0), 90, datetime(2026, 1, 10, 12, 0), 77, rate=1.0)]
    assert B.nights([(datetime(2026, 1, 9, 23, 0), 90, False), (datetime(2026, 1, 10, 12, 1), 77, False)]) == []


def test_nights_need_both_sides():
    assert B.nights([]) == []
    assert B.nights([r(-10, 90)]) == []                       # evening only
    assert B.nights([r(-1, 60)]) == []                        # morning only
    assert B.nights([r(-10, None), r(-1, 60)]) == []          # the evening's level is unknown
    assert B.nights([r(-10, 90), r(-1, None), r(5, 40)]) == []   # no known morning level (13:00 is no night)


def test_nights_each_reason_alone():
    s, e = datetime(2026, 1, 9, 22, 0), datetime(2026, 1, 10, 7, 0)
    d = date(2026, 1, 10)
    # on the charger at either end
    assert B.nights([(s, 90, True), (e, 80, False)])[0]["reason"] == "charging"
    assert B.nights([(s, 90, False), (e, 100, True)])[0]["reason"] == "charging"
    # the level went up (charged in between without a reading on the charger)
    assert B.nights([(s, 40, False), (e, 80, False)]) == [night(d, s, 40, e, 80, reason="rose")]
    # the start is 10 minutes after a charging reading
    assert B.nights([(s - timedelta(minutes=10), 100, True), (s, 99, False), (e, 80, False)]) == [
        night(d, s, 99, e, 80, reason="after-charge")]
    # under 10%
    assert B.nights([(s, 30, False), (e, 9, False)])[0]["reason"] == "low"
    assert B.nights([(s, 9, False), (e, 9, False)])[0]["reason"] == "low"
    # under 3 hours
    assert B.nights([(datetime(2026, 1, 10, 2, 0), 90, False), (datetime(2026, 1, 10, 4, 30), 85, False)])[0][
        "reason"] == "short"


def test_nights_reason_precedence():
    s, e = datetime(2026, 1, 10, 2, 0), datetime(2026, 1, 10, 4, 0)
    # charging and rose: charging; rose and low and short: rose
    assert B.nights([(s, 5, True), (e, 8, False)])[0]["reason"] == "charging"
    assert B.nights([(s, 5, False), (e, 8, False)])[0]["reason"] == "rose"
    # after-charge, low and short: after-charge
    assert B.nights([(s - timedelta(minutes=5), 8, True), (s, 8, False), (e, 7, False)])[0]["reason"] == "after-charge"
    # low and short: low
    assert B.nights([(s, 8, False), (e, 7, False)])[0]["reason"] == "low"
    # rose and after-charge (10 minutes after a charging reading): rose
    assert B.nights([(s - timedelta(minutes=10), 100, True), (s, 60, False), (e, 70, False)])[0]["reason"] == "rose"


def test_nights_after_charge_is_30_minutes():
    s, e = datetime(2026, 1, 9, 22, 0), datetime(2026, 1, 10, 7, 0)
    # 29 minutes after the charging reading: no rate; 30 minutes: a rate
    assert B.nights([(s - timedelta(minutes=29), 100, True), (s, 99, False), (e, 90, False)])[0]["reason"] == \
        "after-charge"
    assert B.nights([(s - timedelta(minutes=30), 100, True), (s, 99, False), (e, 90, False)])[0]["rate"] == 1.0
    # a charging reading with an unknown level counts too
    assert B.nights([(s - timedelta(minutes=29), None, True), (s, 99, False), (e, 90, False)])[0]["reason"] == \
        "after-charge"
    # a charging reading outside the night windows (17:45) still counts for an 18:05 start
    assert B.nights([(datetime(2026, 1, 9, 17, 45), 100, True), (datetime(2026, 1, 9, 18, 5), 99, False),
                     (e, 90, False)])[0]["reason"] == "after-charge"


def test_nights_need_3_hours():
    # 01:01 to 04:00 is 2 h 59 min: no rate; 01:00 to 04:00 is exactly 3 hours: a rate
    s = datetime(2026, 1, 10, 1, 0)
    assert B.nights([(s + timedelta(minutes=1), 90, False), (s + timedelta(hours=3), 89, False)])[0]["reason"] == \
        "short"
    assert B.nights([(s, 90, False), (s + timedelta(hours=3), 87, False)]) == [
        night(date(2026, 1, 10), s, 90, s + timedelta(hours=3), 87, rate=1.0)]


def test_nights_equal_levels_none_charging_and_unsorted_input():
    s, e = datetime(2026, 1, 9, 22, 0), datetime(2026, 1, 10, 7, 0)
    assert B.nights([(s, 80, False), (e, 80, False)])[0]["rate"] == 0.0
    # charging None counts as not charging, also for the 30 minutes after a charge
    assert B.nights([(s - timedelta(minutes=5), 90, None), (s, 80, None), (e, 71, None)])[0]["rate"] == 1.0
    # the input order does not matter
    hist = [r(1, 50), r(-0.5, 55), r(-9.3, 92), r(-13, 99), r(-9.5, 95)]
    assert B.nights(hist) == B.nights(sorted(hist, key=lambda x: x[0]))


def test_nights_same_minute_keeps_the_input_order():
    s, e = datetime(2026, 1, 9, 22, 0), datetime(2026, 1, 10, 7, 0)
    # the last of two evening readings in one minute is the start, the first of two morning ones the end
    assert B.nights([(s, 90, False), (s, 91, False), (e, 81, False), (e, 80, False)]) == [
        night(date(2026, 1, 10), s, 91, e, 81, rate=1.11)]
    assert B.nights([(s, 91, False), (s, 90, False), (e, 80, False), (e, 81, False)]) == [
        night(date(2026, 1, 10), s, 90, e, 80, rate=1.11)]


def test_nights_charging_with_an_unknown_level_in_between():
    s, e = datetime(2026, 1, 9, 22, 0), datetime(2026, 1, 10, 7, 0)
    hist = [(s, 90, False), (datetime(2026, 1, 10, 2, 0), None, True), (e, 80, False)]
    assert B.nights(hist)[0]["reason"] == "charging"
    # one before the start, or after the end, does not count (beyond the 30 minutes)
    hist = [(s - timedelta(hours=1), None, True), (s, 90, False), (e, 81, False), (e + timedelta(hours=1), None, True)]
    assert B.nights(hist)[0]["rate"] == 1.0
    # a later evening reading becomes the start: the charge before it is no longer in between
    hist = [(s, 90, False), (datetime(2026, 1, 9, 23, 0), None, True), (datetime(2026, 1, 10, 0, 0), 99, False),
            (e, 92, False)]
    assert B.nights(hist)[0]["rate"] == 1.0


def test_nights_across_a_month_end_and_a_year_end():
    hist = [(datetime(2026, 1, 30, 23, 0), 90, False), (datetime(2026, 1, 31, 7, 0), 82, False),
            (datetime(2026, 1, 31, 23, 0), 80, False), (datetime(2026, 2, 1, 7, 0), 72, False),
            (datetime(2026, 12, 31, 20, 0), 90, False), (datetime(2027, 1, 1, 8, 0), 78, False)]
    assert [(n["day"], n["rate"]) for n in B.nights(hist)] == [
        (date(2026, 1, 31), 1.0), (date(2026, 2, 1), 1.0), (date(2027, 1, 1), 1.0)]


def _nights_slowly(readings):
    """The night rule written out plainly, for the property test below (no code shared with nights)."""
    rs = sorted(readings, key=lambda x: x[0])
    days = sorted({t.date() for t, _, _ in rs} | {t.date() + timedelta(days=1) for t, _, _ in rs})
    out = []
    for d in days:
        midnight = datetime(d.year, d.month, d.day)
        eve_from, split, noon = midnight - timedelta(hours=6), midnight + timedelta(hours=4), midnight + timedelta(hours=12)
        evening = [i for i, (t, p, _) in enumerate(rs) if eve_from <= t < split and p is not None]
        # 12:00 is the last minute of the morning side, with any second in it (for a reading on the
        # minute this is "t <= noon")
        morning = [i for i, (t, p, _) in enumerate(rs) if split <= t < noon + timedelta(minutes=1) and p is not None]
        if not evening or not morning:
            continue
        i, j = evening[-1], morning[0]
        (t0, p0, _), (t1, p1, _) = rs[i], rs[j]
        hours = (t1 - t0).total_seconds() / 3600
        charges = [t for t, _, c in rs[:i + 1] if c is True]
        if any(c is True for _, _, c in rs[i:j + 1]):
            reason = "charging"
        elif p1 > p0:
            reason = "rose"
        elif charges and (t0 - charges[-1]).total_seconds() < 30 * 60:
            reason = "after-charge"
        elif min(p0, p1) < 10:
            reason = "low"
        elif hours < 3:
            reason = "short"
        else:
            reason = None
        out.append(night(d, t0, p0, t1, p1, rate=None if reason else round((p0 - p1) / hours, 2), reason=reason))
    return out


def test_nights_match_a_plain_reading_of_the_rule():
    import random
    rng = random.Random(20261118)
    listed = reasons = 0
    for _ in range(300):
        start = datetime(2026, 1, 28, 0, 0) + timedelta(minutes=rng.randrange(0, 24 * 60))
        log = []
        for _ in range(rng.randrange(0, 25)):
            t = start + timedelta(minutes=rng.randrange(0, 4 * 24 * 60))
            p = None if rng.random() < 0.15 else rng.randrange(0, 101)
            c = rng.choice([True, False, False, False, None])
            log.append((t, p, c))
            if rng.random() < 0.1:                       # a second reading in the same minute
                log.append((t, rng.randrange(0, 101), rng.choice([True, False, None])))
        got = B.nights(log)
        assert got == _nights_slowly(log), log
        listed += len(got)
        reasons += sum(1 for n in got if n["reason"])
    assert listed > 100 and 0 < reasons < listed            # the logs reach both kinds of night


# ---------------------------------------------------------------- readings that carry seconds
# Rows recovered from early logs keep their stamp to the second (store.backfill_battery_from_logs).
# Lengths of time, the order of two readings, the 30 minutes after a charge and "not after now" go by
# the second; the side of the night a reading is on, and the start and end a night lists, go by the
# minute. The same cases, with the same answers, are in battery_nights.json for the phone.

def test_the_30_minutes_after_a_charge_go_by_the_second():
    s, e = datetime(2026, 1, 9, 22, 0), datetime(2026, 1, 10, 7, 0)

    def night_after(gap):
        n = B.nights([(s - gap, 100, True), (s, 99, False), (e, 90, False)])[0]
        return n["reason"], n["rate"]

    assert night_after(timedelta(minutes=29, seconds=30)) == ("after-charge", None)
    assert night_after(timedelta(minutes=29, seconds=59)) == ("after-charge", None)
    assert night_after(timedelta(minutes=30)) == (None, 1.0)
    assert night_after(timedelta(minutes=30, seconds=1)) == (None, 1.0)
    # both readings on second 30 are exactly 30 minutes apart: a rate, over 8 h 59 min 30 s
    assert B.nights([(s - timedelta(minutes=29, seconds=30), 100, True), (s + timedelta(seconds=30), 99, False),
                     (e, 59, False)])[0]["rate"] == 4.45

    def drain_after(gap):
        return B.drain_rates([(T - gap, 100, True), (T, 99, False), (T + timedelta(hours=2), 90, False)])

    assert drain_after(timedelta(minutes=29, seconds=30)) == []
    assert drain_after(timedelta(minutes=29, seconds=59)) == []
    assert drain_after(timedelta(minutes=30)) == [(T + timedelta(hours=1), 4.5)]
    assert drain_after(timedelta(minutes=30, seconds=1)) == [(T + timedelta(hours=1), 4.5)]


def test_a_nights_3_hours_go_by_the_second():
    s = datetime(2026, 1, 10, 1, 0)

    def outcome(start, end):
        n = B.nights([(start, 90, False), (end, 87, False)])[0]
        return n["reason"], n["rate"]

    assert outcome(s + timedelta(seconds=30), s + timedelta(hours=3)) == ("short", None)            # 2 h 59 min 30 s
    assert outcome(s + timedelta(seconds=1), s + timedelta(hours=3)) == ("short", None)             # 2 h 59 min 59 s
    assert outcome(s + timedelta(seconds=30), s + timedelta(hours=3, seconds=30)) == (None, 1.0)    # 3 h 0 min 0 s
    # the rate divides by the hours to the second: 10% over 3 h 0 min 30 s
    assert B.nights([(s, 90, False), (s + timedelta(hours=3, seconds=30), 80, False)])[0]["rate"] == 3.32


def test_two_readings_in_one_minute_are_ordered_by_the_second():
    s, e = datetime(2026, 1, 9, 22, 0), datetime(2026, 1, 10, 7, 0)
    d = date(2026, 1, 10)
    # evening: the later second is the start, though it is given first
    late, early = s + timedelta(seconds=40), s + timedelta(seconds=10)
    assert B.nights([(late, 91, False), (early, 90, False), (e, 80, False)]) == [night(d, late, 91, e, 80, rate=1.22)]
    # morning: the earlier second is the end, though it is given last
    late, early = e + timedelta(seconds=50), e + timedelta(seconds=20)
    assert B.nights([(s, 90, False), (late, 81, False), (early, 80, False)]) == [night(d, s, 90, early, 80, rate=1.11)]
    # a charging reading with an unknown level 30 s before the start, given last: just charged, not "in between"
    hist = [(s + timedelta(seconds=40), 90, False), (e, 81, False), (s + timedelta(seconds=10), None, True)]
    assert B.nights(hist)[0]["reason"] == "after-charge"
    # two readings in the same second keep the order they were given in
    same = s + timedelta(seconds=30)
    assert B.nights([(same, 90, False), (same, 91, False), (e, 81, False)])[0]["start_pct"] == 91
    assert B.nights([(same, 91, False), (same, 90, False), (e, 81, False)])[0]["start_pct"] == 90


def test_the_side_of_a_night_goes_by_the_minute_whatever_the_second():
    d = date(2026, 1, 10)
    eve, last_evening = datetime(2026, 1, 9, 22, 0), datetime(2026, 1, 10, 3, 59, 59)
    # 03:59:59 is still the evening side; 12:00:30 is still the morning side; 17:59:30 belongs to no night
    assert B.nights([(eve, 90, False), (last_evening, 85, False), (datetime(2026, 1, 10, 7, 0), 80, False)]) == [
        night(d, last_evening, 85, datetime(2026, 1, 10, 7, 0), 80, rate=1.67)]
    noon = datetime(2026, 1, 10, 12, 0, 30)
    assert B.nights([(datetime(2026, 1, 9, 23, 0), 90, False), (noon, 77, False)]) == [
        night(d, datetime(2026, 1, 9, 23, 0), 90, noon, 77, rate=1.0)]
    assert B.nights([(datetime(2026, 1, 9, 17, 59, 30), 90, False), (datetime(2026, 1, 10, 7, 0), 80, False)]) == []


def test_drain_between_two_readings_goes_by_the_second():
    # one second apart: 1% in a second is 3600% an hour, placed half a second on
    pair = B.drain_rates([(T, 80, False), (T + timedelta(seconds=1), 79, False)])
    assert pair == [(T + timedelta(microseconds=500000), 3600.0)]
    # written to the second, as the golden files and the phone hold it, the half second is dropped
    assert pair[0][0].isoformat(timespec="seconds") == "2026-01-10T08:00:00"
    odd = B.drain_rates([(T, 90, False), (T + timedelta(hours=1, seconds=15), 85, False)])
    assert odd == [(T + timedelta(minutes=30, seconds=7, microseconds=500000), 4.98)]
    assert odd[0][0].isoformat(timespec="seconds") == "2026-01-10T08:30:07"
    # the order of two readings in one minute goes by the second, whatever order they are given in
    hist = [(T + timedelta(hours=3, seconds=30), 50, False), (T + timedelta(hours=3), 60, False), (T, 90, False)]
    assert [x for _, x in B.drain_rates(hist)] == [10.0, 1200.0]
    # two readings in the same second are no pair
    same = [(T + timedelta(seconds=7), 80, False), (T + timedelta(seconds=7), 79, False),
            (T + timedelta(hours=2, seconds=7), 70, False)]
    assert B.drain_rates(same) == [(T + timedelta(hours=1, seconds=7), 4.5)]


def test_projection_leaves_out_a_reading_later_in_nows_own_minute():
    hist = [(T, 90, False), (T + timedelta(hours=3, seconds=30), 20, False)]
    none = {"rate_pct_per_h": None, "hours_left": None, "days_left": None, "warn": False}
    assert B.projection(hist, now=T + timedelta(hours=3)) == none                      # 30 s after now
    kept = {"rate_pct_per_h": 23.27, "hours_left": 0.9, "days_left": 0.0, "warn": True}
    assert B.projection(hist, now=T + timedelta(hours=3, seconds=30)) == kept           # at now, to the second
    assert B.projection(hist, now=T + timedelta(hours=3, minutes=1)) == kept           # a minute on


def test_projection_reads_the_latest_reading_by_the_second():
    at = T + timedelta(hours=3)
    now = at + timedelta(minutes=1)
    # the later second of the last minute is the latest reading, though the earlier one comes first
    hist = [(T, 90, False), (at + timedelta(seconds=5), 60, False), (at + timedelta(seconds=55), 26, False)]
    assert B.projection(hist, now) == {"rate_pct_per_h": 21.23, "hours_left": 1.2, "days_left": 0.0, "warn": True}
    # an unknown level as the latest reading: no estimate and no warning, whatever came before it
    hist = [(T, 90, False), (at + timedelta(seconds=5), 60, False), (at + timedelta(seconds=55), None, False)]
    none = {"rate_pct_per_h": None, "hours_left": None, "days_left": None, "warn": False}
    assert B.projection(hist, now) == none
    assert B.projection([(T, 40, False), (at, 20, False), (at + timedelta(seconds=55), None, False)], now) == none
    # with no rate, "Charge soon" still follows the latest level: 25% in the later second, 26% before it
    low = [(at + timedelta(seconds=5), 26, True), (at + timedelta(seconds=55), 25, False)]
    assert B.projection(low, now)["warn"] is True
    assert B.projection(low[:1], now)["warn"] is False


def test_nights_with_seconds_match_a_plain_reading_of_the_rule():
    import random
    rng = random.Random(20261121)
    base = datetime(2026, 1, 28)
    edges = [18 * 3600, 28 * 3600, 36 * 3600]   # 18:00, then 04:00 and 12:00 the next day, in seconds
    listed = reasons = with_seconds = 0
    seen = set()
    for _ in range(400):
        log = []
        for _ in range(rng.randrange(0, 14)):
            if log and rng.random() < 0.4:      # 30 minutes or 3 hours after an earlier reading, give or take 2 s
                t = rng.choice(log)[0] + timedelta(seconds=rng.choice([1800, 10800]) + rng.randrange(-2, 3))
            elif rng.random() < 0.5:            # within 90 s of an edge of the night
                t = base + timedelta(days=rng.randrange(0, 2), seconds=rng.choice(edges) + rng.randrange(-90, 91))
            else:
                t = base + timedelta(seconds=rng.randrange(0, 3 * 86400))
            p = None if rng.random() < 0.12 else rng.randrange(0, 101)
            log.append((t, p, rng.choice([True, False, False, False, None])))
            if rng.random() < 0.15:             # another reading in the same minute, at any second of it
                log.append((t.replace(second=rng.randrange(0, 60)), rng.randrange(0, 101),
                            rng.choice([True, False, None])))
        got = B.nights(log)
        assert got == _nights_slowly(log), log
        listed += len(got)
        reasons += sum(1 for n in got if n["reason"])
        seen |= {n["reason"] for n in got}
        with_seconds += sum(1 for t, _, _ in log if t.second)
    assert listed > 100 and 0 < reasons < listed and with_seconds > 1000
    assert seen == {None, "charging", "rose", "after-charge", "low", "short"}
