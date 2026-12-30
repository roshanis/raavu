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
    hist = [r(0, 80), r(m, 80), r(12, 70), r(12 + m, 69), r(24, 60)]
    p = B.projection(hist, now=T + timedelta(hours=24))
    assert p["rate_pct_per_h"] == round(20 / 24.0, 2)  # 20% used over 24 hours
    assert p["hours_left"] == round(60 / round(20 / 24.0, 2), 1)
    assert p["warn"] is False
    # each pair on its own
    assert [x for _, x in B.drain_rates(hist)] == [0.0, round(10 / (12 - m), 2), 60.0, round(9 / (12 - m), 2)]


def test_projection_weights_intervals_by_hours():
    hist = [r(0, 90), r(10, 80), r(12, 74)]  # 1 %/h for 10 h, then 3 %/h for 2 h
    p = B.projection(hist, now=T + timedelta(hours=12))
    assert p["rate_pct_per_h"] == round(16 / 12, 2)  # not the plain mean (1 + 3) / 2


def test_projection_keeps_exclusions():
    # charging, the 30 minutes after charging and readings under 10% stay out
    hist = [r(0, 100, True), r(0.25, 99), r(1, 98), r(4, 95), r(5, 9), r(7, 5)]
    p = B.projection(hist, now=T + timedelta(hours=7))
    assert p["rate_pct_per_h"] == 1.0  # only 1h -> 4h counts: 3% over 3 hours


# ---------------------------------------------------------------- the dip at a sync (issue 283)
def syncs(drain, every, dip, hours, start=100):
    """A made-up log: the level read at the start of each sync, and `dip` lower 3 minutes on, at its end."""
    out = []
    for k in range(int(hours / every) + 1):
        level = round(start - drain * k * every)
        out += [r(k * every, level), r(k * every + 0.05, level - dip)]
    return out


def rate(hist):
    return B.projection(hist, now=max(t for t, _, _ in hist))["rate_pct_per_h"]


def test_the_dip_at_each_sync_is_no_battery_used():
    # Before this rule the same logs gave 60 % an hour for a sync every half hour and 2.7 for one every 3 hours, or
    # nothing at all: the fall counted, and the way back was left out with its hours.
    for drain, every in ((0.8, 0.5), (0.8, 1), (0.8, 3), (0.8, 6), (1.5, 0.5), (1.5, 3), (1.5, 12)):
        level = rate(syncs(drain, every, 0, 40))
        assert abs(level - drain) <= 0.03, (drain, every)
        for dip in (2, 3, 5):
            assert abs(rate(syncs(drain, every, dip, 40)) - drain) <= 0.03, (drain, every, dip)
    # A few hours after a charge the last sync's own dip still weighs a lot, so it waits for the next reading.
    hist = syncs(1.5, 3, 3, 3)
    assert [p for _, p, _ in hist] == [100, 97, 96, 93]
    assert rate(hist) == 1.33 and rate(hist[:-1]) == 1.33
    # One sync right after another: the level comes back all the way only once the ring rests.
    m = 1 / 60
    twice = [r(0, 90), r(2 * m, 87), r(12 * m, 88), r(14 * m, 85), r(6, 89)]
    assert [(u, round(h, 2)) for _, u, h in B._intervals(twice)] == [(1, 6.0)]


def test_a_real_fast_drain_still_shows():
    for dip in (0, 3):
        assert abs(rate(syncs(8, 3, dip, 9)) - 8) <= 0.1
        # The level never comes back between syncs this close, so one dip can stay in it: never too low, at most a little high.
        assert 9.9 <= rate(syncs(10, 0.5, dip, 6)) <= 10.5
    p = B.projection(syncs(8, 3, 3, 6), now=T + timedelta(hours=7))
    assert p["hours_left"] == round(49 / 8, 1) and p["warn"] is True
    # A sudden fall that doesn't come back counts once 20 minutes have passed.
    drop = [r(0, 90), r(5, 85), r(5.1, 60)]
    assert rate(drop) == 1.0
    assert rate(drop + [r(5.5, 60)]) == round(30 / 5.5, 2)


def test_a_battery_running_down_still_says_charge_soon():
    # A fall at every reading, the last ones half an hour apart: 10 hours left.
    p = B.projection([r(0, 60), r(3, 51), r(3.5, 47), r(4, 43)], now=T + timedelta(hours=4))
    assert p["hours_left"] == 10.1 and p["warn"] is True
    p = B.projection([r(0, 43), r(3, 43), r(3.5, 37), r(4, 31)], now=T + timedelta(hours=4))
    assert p["rate_pct_per_h"] == 3.0 and p["warn"] is True


def test_a_level_that_stood_still_until_the_last_sync_gives_no_estimate():
    # A rate of 0 would be shown as "hasn't run down in the last 48 hours" beside a lower level.
    still = [r(0, 43), r(3, 43), r(4, 43)]
    end = T + timedelta(hours=5)
    assert B.projection(still, end)["rate_pct_per_h"] == 0
    for last in (r(4.05, 38), r(4.05, 38, True), r(4.05, 9)):
        assert B.projection(still + [last], end)["rate_pct_per_h"] is None, last
    assert B.projection(still + [r(4.05, 25)], end)["warn"] is True
    # A higher last reading is no fall.
    assert B.projection(still + [r(4.05, 90, True)], end)["rate_pct_per_h"] == 0


def test_a_dip_that_no_reading_has_shown_the_end_of_waits():
    # The fall of the last 20 minutes is left out with its time, whatever ends the stretch: now, a charge, an unknown level.
    for end in ([], [r(6, 100, True)], [r(6, None)], [r(6, 9)], [r(6, 95)]):
        hist = [r(0, 90), r(4, 86), r(4.05, 83), *end]
        assert B.drain_rates(hist) == [(T + timedelta(hours=2), 1.0)], end
    # After 20 minutes and a second it counts.
    late = [r(0, 90), r(4, 86), (T + timedelta(hours=4, minutes=20, seconds=1), 83, False)]
    assert [u for _, u, _ in B._intervals(late)] == [4, 3]
    assert [u for _, u, _ in B._intervals(late[:-1] + [(T + timedelta(hours=4, minutes=20), 83, False)])] == [4]


def test_a_charge_between_two_syncs_is_no_recovery():
    # Higher than before the dip: a charge that no reading saw. That stretch is left out, use and hours.
    seen = [r(0, 60), r(5, 50), r(10, 80), r(15, 70)]
    assert [(u, h) for _, u, h in B._intervals(seen)] == [(10, 5.0), (10, 5.0)]
    dips = [r(0, 60), r(0.05, 57), r(5, 50), r(5.05, 47), r(10, 80), r(10.05, 77), r(15, 70), r(15.05, 67)]
    assert rate(dips) == 2.0
    # One more percent than before the dip is a charge, and so is any rise after a fall that took over 20 minutes.
    assert B._intervals([r(0, 90), r(0.05, 87), r(6, 91)]) == []
    assert [u for _, u, _ in B._intervals([r(0, 90), r(0.05, 87), r(6, 90)])] == [0]
    assert [u for _, u, _ in B._intervals([r(0, 90), r(0.5, 87), r(6, 89), r(9, 86)])] == [3, 3]
    # A rise more than 6 hours after the dip is a charge too: a ring in use is lower by then, not higher.
    part = [r(0, 90), r(3, 72), r(4, 66), r(14, 71), r(17, 53)]
    p = B.projection(part, now=T + timedelta(hours=17))
    assert p["rate_pct_per_h"] == 6.0 and p["warn"] is True
    assert [u for _, u, _ in B._intervals([r(0, 90), r(0.05, 87), r(6.05, 88)])] == [2]
    assert B._intervals([r(0, 90), r(0.05, 87), r(6.06, 88)]) == []
    # A charge that was seen ends the dip too, also one that didn't reach the level before it.
    assert B._intervals([r(0, 90), r(0.05, 87), r(0.5, 88, True), r(6, 89)]) == []


def test_dips_alone_give_no_estimate_before_three_hours():
    assert rate(syncs(1, 1, 3, 2)) is None
    assert rate(syncs(1, 1, 3, 3)) == 1.0


# ---------------------------------------------------------------- readings that carry seconds
# Rows recovered from early logs keep their stamp to the second (store.backfill_battery_from_logs).
# Lengths of time, the order of two readings, the 30 minutes after a charge and "not after now" go by
# the second. The same cases, with the same answers, are in battery_drain.json for the phone.

def test_the_30_minutes_after_a_charge_go_by_the_second():
    def drain_after(gap):
        return B.drain_rates([(T - gap, 100, True), (T, 99, False), (T + timedelta(hours=2), 90, False)])

    assert drain_after(timedelta(minutes=29, seconds=30)) == []
    assert drain_after(timedelta(minutes=29, seconds=59)) == []
    assert drain_after(timedelta(minutes=30)) == [(T + timedelta(hours=1), 4.5)]
    assert drain_after(timedelta(minutes=30, seconds=1)) == [(T + timedelta(hours=1), 4.5)]


def test_drain_between_two_readings_goes_by_the_second():
    # one second apart: 1% in a second is 3600% an hour, placed half a second on
    pair = B.drain_rates([(T, 80, False), (T + timedelta(seconds=1), 79, False), (T + timedelta(hours=2), 70, False)])
    assert pair[0] == (T + timedelta(microseconds=500000), 3600.0)
    # written to the second, as the golden files and the phone hold it, the half second is dropped
    assert pair[0][0].isoformat(timespec="seconds") == "2026-01-10T08:00:00"
    odd = B.drain_rates([(T, 90, False), (T + timedelta(hours=1, seconds=15), 85, False)])
    assert odd == [(T + timedelta(minutes=30, seconds=7, microseconds=500000), 4.98)]
    assert odd[0][0].isoformat(timespec="seconds") == "2026-01-10T08:30:07"
    # the order of two readings in one minute goes by the second, whatever order they are given in
    hist = [(T + timedelta(hours=3, seconds=30), 50, False), (T + timedelta(hours=3), 60, False), (T, 90, False),
            (T + timedelta(hours=5, seconds=30), 48, False)]
    assert [x for _, x in B.drain_rates(hist)] == [10.0, 1200.0, 1.0]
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
    assert B.projection(hist, now) == {"rate_pct_per_h": 10.0, "hours_left": 2.6, "days_left": 0.1, "warn": True}
    # an unknown level as the latest reading: no estimate and no warning, whatever came before it
    hist = [(T, 90, False), (at + timedelta(seconds=5), 60, False), (at + timedelta(seconds=55), None, False)]
    none = {"rate_pct_per_h": None, "hours_left": None, "days_left": None, "warn": False}
    assert B.projection(hist, now) == none
    assert B.projection([(T, 40, False), (at, 20, False), (at + timedelta(seconds=55), None, False)], now) == none
    # with no rate, "Charge soon" still follows the latest level: 25% in the later second, 26% before it
    low = [(at + timedelta(seconds=5), 26, True), (at + timedelta(seconds=55), 25, False)]
    assert B.projection(low, now)["warn"] is True
    assert B.projection(low[:1], now)["warn"] is False
