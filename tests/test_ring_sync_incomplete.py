# SPDX-License-Identifier: MIT
"""The spare Mac sync sets the ring's clock only when the activity that could cost is stored in whole.

Setting the clock back was seen to make the ring drop that day's activity (docs/PROMISES.md R2), so a
reply that is missing, cut off or damaged must leave the clock alone, and the run must not count as "ok".
Every reply here is made up; no Bluetooth is used."""
import contextlib
import functools
import itertools
import sqlite3
import struct
from datetime import datetime, timedelta
from types import SimpleNamespace

import pytest

import parsers as P
import ring_sync as S
import store

NOW = datetime(2026, 11, 30, 8, 0)


def pkt(*vals):
    body = bytes(vals) + bytes(15 - len(vals))
    return body + bytes([sum(body) & 0xFF])


def bcd(n):
    return (n // 10) << 4 | n % 10


HEADER = pkt(0x43, 0xF0, 3, 1)
NO_DATA = pkt(0x43, 0xFF)
ERROR = pkt(0xC3, 0xFF)


def slot(day, index, total, steps=100):
    return pkt(0x43, bcd(day.year - 2000), bcd(day.month), bcd(day.day), index, index, total,
               *struct.pack("<HHH", 30, steps, 80))


def whole(day, total=3):
    return [HEADER] + [slot(day, i, total) for i in range(total)]


def damaged(packet):
    return packet[:9] + bytes([packet[9] ^ 1]) + packet[10:]


D = NOW
WHOLE = [
    pytest.param([NO_DATA], id="no data"),
    pytest.param(whole(D), id="header and every packet"),
    pytest.param(whole(D, 1), id="one packet"),
    pytest.param(whole(D, 96), id="a full day"),
    pytest.param([*whole(D)[::-1]], id="out of order"),
    pytest.param([*whole(D), whole(D)[2]], id="a packet sent twice"),
]
NOT_WHOLE = [
    pytest.param([], id="no reply"),
    pytest.param([b""], id="empty packet"),
    pytest.param([ERROR], id="error reply"),
    pytest.param([*whole(D), ERROR], id="error after the data"),
    pytest.param([HEADER], id="header only"),
    pytest.param(whole(D)[1:], id="header missing"),
    pytest.param(whole(D)[:-1], id="last packet missing"),
    pytest.param([p for i, p in enumerate(whole(D)) if i != 2], id="middle packet missing"),
    pytest.param([*whole(D)[:2], damaged(whole(D)[2]), whole(D)[3]], id="damaged packet"),
    pytest.param([*whole(D)[:3], whole(D)[3][:15]], id="short packet"),
    pytest.param([HEADER, slot(D, 0, 2), slot(D, 1, 3)], id="totals disagree"),
    pytest.param([HEADER, slot(D, 0, 2), slot(D, 0, 2, steps=7)], id="one place filled twice"),
    pytest.param([HEADER, pkt(0x43, 0x26, 0x13, 0x01, 20, 0, 1)], id="impossible date"),
    pytest.param([HEADER, pkt(0x43, 0x26, 0x11, 0x30, 96, 0, 1)], id="impossible slot"),
    pytest.param([NO_DATA, slot(D, 0, 1)], id="no data and data"),
    pytest.param([*whole(D)[:3], slot(D - timedelta(days=1), 2, 3)], id="gap filled by another day's packet"),
    pytest.param([HEADER, slot(D, 0, 2), slot(D, 1, 2)[:4] + slot(D, 0, 2)[4:5] + slot(D, 1, 2)[5:15]
                  + bytes([(slot(D, 1, 2)[15] - 1) & 0xFF])], id="two packets for one slot"),
    pytest.param([*whole(D), pkt(0x43, 0xF0, 3, 0)], id="two headers that disagree"),
    pytest.param([damaged(NO_DATA)], id="damaged no-data reply"),
]


@pytest.mark.parametrize("packets", WHOLE)
def test_a_whole_reply_is_recognised(packets):
    assert P.steps_reply_complete(packets)


@pytest.mark.parametrize("packets", NOT_WHOLE)
def test_a_reply_with_something_missing_is_not_whole(packets):
    assert not P.steps_reply_complete(packets)


@pytest.fixture
def ring(monkeypatch, tmp_path):
    """A stand-in ring: `ring.activity[n]` is the 0x43 reply for n days ago. `ring.events` has the
    requests, the clock writes and the battery reads in order; `ring.now` is the Mac's clock. `ring.big[type]`
    is the big-data reply to a request of that type."""
    state = SimpleNamespace(now=NOW, events=[], db=tmp_path / "ring.db", replies={}, big={}, drop_at_end=None,
                            activity={n: whole(NOW - timedelta(days=n)) for n in range(S.DAYS)},
                            on_activity=lambda days_ago, nth: None)

    class Clock(datetime):
        @classmethod
        def now(cls, tz=None):
            return state.now if tz is None else datetime.now(tz)

    async def notify(_uuid, callback):
        state.on_big = callback

    async def write_v2(_uuid, req, response=False):
        state.events.append(("v2", bytes(req)))
        if req[1] in state.big:
            state.on_big(None, state.big[req[1]])

    services = SimpleNamespace(get_characteristic=lambda _u: SimpleNamespace(properties=["write"]))

    class Client:
        bleak_client = SimpleNamespace(services=services, start_notify=notify, write_gatt_char=write_v2)

        async def __aenter__(self):
            return self

        async def __aexit__(self, *_a):
            return False

        async def set_time(self, _when):
            state.events.append(("clock", None))

    async def found():
        return SimpleNamespace(name="stand-in")

    async def battery(_client, _db, source):
        if source == "sync-end" and state.drop_at_end:
            raise state.drop_at_end
        state.events.append(("battery", source))
        return SimpleNamespace(battery_level=80, charging=False)

    async def nothing(*_a, **_k):
        return None

    async def uart(_client, _tap, cmd, sub):
        state.events.append((cmd, list(sub)))
        if cmd == 0x43:
            state.on_activity(sub[0], state.events.count((cmd, list(sub))))
        return state.activity[sub[0]] if cmd == 0x43 else state.replies.get(cmd, [])

    state.real_uart = S.uart
    monkeypatch.setattr(S, "datetime", Clock)
    monkeypatch.setattr(S, "connected_ring", found)
    monkeypatch.setattr(S, "make_client", lambda _dev: Client())
    monkeypatch.setattr(S, "Tap", lambda _client: None)
    monkeypatch.setattr(S, "_battery", battery)
    monkeypatch.setattr(S, "keep_profile", nothing)
    monkeypatch.setattr(S, "uart", uart)
    monkeypatch.setattr(S, "CLOCK_FILE", tmp_path / ".ring-clock.local.json")
    monkeypatch.setattr(S.asyncio, "sleep", nothing)
    monkeypatch.setattr(S, "DB", state.db)
    monkeypatch.setattr("sys.argv", ["ring_sync.py"])
    return state


def run(ring):
    """Runs the command as scripts/ring_sync.sh does. Returns its exit status, 0 when it just returns."""
    try:
        S.main()
    except SystemExit as e:
        return e.code
    return 0


def rows(ring, sql):
    with sqlite3.connect(ring.db) as db:
        return db.execute(sql).fetchall()


def clocks(ring):
    return sum(kind == "clock" for kind, _ in ring.events)


def assert_incomplete(ring, code, clock=0):
    assert code == S.INCOMPLETE_EXIT
    assert clocks(ring) == clock
    assert rows(ring, "SELECT status, battery FROM sync_runs") == [("incomplete", 80)]


def test_whole_activity_sets_the_clock_once_after_all_the_history(ring):
    assert run(ring) == 0
    assert clocks(ring) == 1
    asked = [(0x43, [n, 0x0F, 0x00, 0x5F, 0x01]) for n in range(S.DAYS)]
    assert [e for e in ring.events if e[0] == 0x43] == [*asked, asked[0], asked[1]]
    # Today and yesterday are read once more after all the rest, right before the clock.
    assert ring.events[-5][0] == "v2"
    assert ring.events[-4:] == [asked[0], asked[1], ("clock", None), ("battery", "sync-end")]
    assert sum(kind == "v2" for kind, _ in ring.events) == 3
    assert rows(ring, "SELECT status FROM sync_runs") == [("ok",)]


def test_a_ring_with_no_activity_still_gets_its_clock_set(ring):
    """A new ring, or one whose battery ran out, answers "no data" for every day. It needs the clock most."""
    ring.activity = {n: [NO_DATA] for n in range(S.DAYS)}
    assert run(ring) == 0
    assert clocks(ring) == 1


@pytest.mark.parametrize("packets", NOT_WHOLE)
def test_todays_activity_not_in_whole_leaves_the_clock_alone(ring, packets):
    """The six older days arrive in whole, which does not make up for today."""
    ring.activity[0] = packets
    assert_incomplete(ring, run(ring))
    # What did arrive is kept as it came, and the older days are stored.
    kept = rows(ring, "SELECT label, hex FROM raw_packets WHERE label LIKE '%steps:0' ORDER BY rowid")
    assert [bytes(p) for _, p in kept] == packets * 3  # the first read and two tries before the clock
    assert {label for label, _ in kept[len(packets):]} <= {"held:steps:0"}
    assert len(rows(ring, "SELECT 1 FROM raw_packets WHERE label = 'steps:6'")) == 4


def test_yesterday_not_in_whole_leaves_the_clock_alone_too(ring, capsys):
    """A clock that goes back over midnight makes yesterday the ring's current day again."""
    ring.activity[1] = []
    assert_incomplete(ring, run(ring))
    assert "the ring's clock was not set" in capsys.readouterr().out


def test_an_older_day_not_in_whole_is_incomplete_but_the_clock_is_set(ring, capsys):
    """Codex on PR 217: a clock left wrong for an old gap would put the next sync's readings on the wrong day."""
    ring.activity[3] = [HEADER]
    ring.activity[6] = [ERROR]
    assert_incomplete(ring, run(ring), clock=1)
    out = capsys.readouterr().out
    assert "for 3 days ago, 6 days ago." in out and "clock was not set" not in out


@pytest.mark.parametrize("failing", [1, 2])
def test_a_gap_that_closes_before_the_clock_does_no_harm(ring, failing):
    """Only the last of the three reads of today has it all."""
    good = ring.activity[0]

    def activity(days_ago, nth):
        if days_ago == 0:
            ring.activity[0] = [ERROR] if nth <= failing else good

    ring.on_activity = activity
    assert run(ring) == 0
    assert clocks(ring) == 1


def test_steps_taken_during_the_sync_are_read_before_the_clock(ring):
    def activity(days_ago, nth):
        if days_ago == 0 and nth == 2:
            ring.activity[0] = [HEADER, *(slot(NOW, i, 3, steps=[100, 100, 180][i]) for i in range(3))]

    ring.on_activity = activity
    assert run(ring) == 0
    assert rows(ring, "SELECT value FROM samples WHERE kind = 'steps' AND ts = '2026-11-30T00:30'") == [(180,)]


def test_the_rings_midnight_during_the_sync_reads_both_its_days(ring):
    """The ring is ahead of the Mac and starts a new day after today was read. Its new today is "no data", and
    the day that ended has steps the first read didn't."""
    def activity(days_ago, nth):
        if nth == 2:
            ring.activity = {0: [NO_DATA], 1: [HEADER, slot(NOW, 0, 1, steps=555)]}

    ring.on_activity = activity
    assert run(ring) == 0
    assert clocks(ring) == 1
    assert rows(ring, "SELECT value FROM samples WHERE kind = 'steps' AND ts = '2026-11-30T00:00'") == [(555,)]


def test_midnight_between_the_last_two_reads_skips_no_day(ring):
    """Codex on PR 217: the ring's midnight passed between the two, and the day that ended was in neither."""
    old_today, old_yesterday = ring.activity[0], ring.activity[1]
    ring.activity[0] = []  # not read until the last pair

    def activity(days_ago, nth):
        first = sum(e == (0x43, [0, 0x0F, 0x00, 0x5F, 0x01]) for e in ring.events)
        if first == 2 and days_ago == 0:
            ring.activity[0] = old_today
        elif first >= 2 and days_ago == 1:  # midnight has passed
            ring.activity[0], ring.activity[1] = [NO_DATA], old_today
        else:
            ring.activity[1] = old_yesterday

    ring.on_activity = activity
    run(ring)
    assert clocks(ring) == 1
    assert len(rows(ring, "SELECT 1 FROM samples WHERE kind = 'steps' AND ts LIKE '2026-11-30T%'")) == 3


def test_a_stray_no_data_answer_does_not_hide_known_activity(ring):
    """Codex on PR 217: today was cut short, and a repeated "no data" for yesterday then answered for it."""
    ring.activity[1] = [NO_DATA]

    def activity(days_ago, nth):
        if days_ago == 0:
            ring.activity[0] = whole(NOW)[:-1] if nth == 1 else [NO_DATA]

    ring.on_activity = activity
    assert_incomplete(ring, run(ring))


def test_an_old_day_is_asked_for_again_before_the_clock(ring):
    """Codex on PR 217: a clock set forward moves the oldest day out of the ring's week."""
    good = ring.activity[6]

    def activity(days_ago, nth):
        if days_ago == 6:
            ring.activity[6] = [] if nth == 1 else good

    ring.on_activity = activity
    assert run(ring) == 0
    assert len(rows(ring, "SELECT 1 FROM samples WHERE kind = 'steps' AND ts LIKE '2026-11-24T%'")) == 3


def test_one_day_repeated_for_the_next_is_a_missing_day(ring):
    ring.activity[4] = ring.activity[3]

    def activity(days_ago, nth):
        if days_ago == 4 and nth == 2:
            ring.activity[4] = []

    ring.on_activity = activity
    assert_incomplete(ring, run(ring), clock=1)


def test_a_damaged_second_read_never_replaces_a_good_value(ring):
    def activity(days_ago, nth):
        if days_ago == 0 and nth > 1:
            ring.activity[0] = [*whole(NOW)[:3], damaged(whole(NOW)[3])]

    ring.on_activity = activity
    assert_incomplete(ring, run(ring))
    sql = "SELECT value FROM samples WHERE kind = 'steps' AND ts = '2026-11-30T00:30'"
    assert rows(ring, sql) == [(100,)]
    with contextlib.closing(store.connect(ring.db)) as db:
        S.ingest.reparse(db)
    assert rows(ring, sql) == [(100,)]


def test_a_slow_reply_is_read_to_its_end(monkeypatch):
    """96 packets, 70 ms apart, take longer than the 6 seconds a silent ring gets."""
    at, sent = [0.0], whole(NOW, 96)
    tap = SimpleNamespace(packets=[])

    async def sleep(seconds):
        at[0] += seconds
        tap.packets[:] = [(0.0, p) for p in sent[:int(at[0] / 0.07)]]

    async def send(_packet):
        return None

    monkeypatch.setattr(S.asyncio, "sleep", sleep)
    monkeypatch.setattr(S.asyncio, "get_running_loop", lambda: SimpleNamespace(time=lambda: at[0]))
    coroutine = S.uart(SimpleNamespace(send_packet=send), tap, 0x43, [0])
    with pytest.raises(StopIteration) as done:
        coroutine.send(None)
    assert done.value.value == sent


def test_one_days_reply_does_not_stand_in_for_the_next(ring):
    ring.activity[0] = ring.activity[1]
    assert_incomplete(ring, run(ring))


@pytest.mark.parametrize("lost", [True, False])
def test_a_late_packet_on_the_real_link_does_not_fill_a_gap(ring, monkeypatch, lost):
    """Codex on PR 217, with the real `uart`: the last packet of the day before comes again, just when today's
    last packet is lost. With nothing lost the same link sets the clock."""
    tap = SimpleNamespace(packets=[])

    async def send(_client, packet):
        if packet[0] == 0x43:
            day = NOW - timedelta(days=packet[1])
            reply = whole(day) if packet[1] or not lost else [*whole(day)[:-1], whole(NOW - timedelta(days=1))[-1]]
            tap.packets += [(0.0, p) for p in reply]

    client = S.make_client(None)
    type(client).send_packet = send
    monkeypatch.setattr(S, "make_client", lambda _dev: client)
    monkeypatch.setattr(S, "Tap", lambda _client: tap)
    monkeypatch.setattr(S, "uart", functools.partial(ring.real_uart, settle=0.0, max_wait=0.02))
    if lost:
        assert_incomplete(ring, run(ring))
    else:
        assert run(ring) == 0
        assert clocks(ring) == 1


def test_activity_that_could_not_be_stored_leaves_the_clock_alone(ring, monkeypatch):
    real = S.ingest.ingest

    def failing(db, label, packets, at):
        if label == "steps:0":
            raise sqlite3.OperationalError("disk I/O error")
        return real(db, label, packets, at)

    monkeypatch.setattr(S.ingest, "ingest", failing)
    assert_incomplete(ring, run(ring))


def test_a_raw_reply_that_could_not_be_stored_ends_the_sync(ring, monkeypatch):
    def failing(*_a):
        raise sqlite3.OperationalError("database or disk is full")

    monkeypatch.setattr(S.store, "add_raw", failing)
    assert run(ring) == 1
    assert clocks(ring) == 0
    assert rows(ring, "SELECT status FROM sync_runs") == [("failed",)]


def test_yesterday_cut_short_and_then_no_data_leaves_the_clock_alone(ring):
    """Codex on PR 217: today arrived in full, which hid that yesterday's second answer couldn't be right."""
    def activity(days_ago, nth):
        if days_ago == 1:
            ring.activity[1] = whole(NOW - timedelta(days=1))[:-1] if nth == 1 else [NO_DATA]

    ring.on_activity = activity
    assert_incomplete(ring, run(ring))


HRV = [pkt(0x39, 0, 5, 30), pkt(0x39, 1, 0, 41, *[0] * 11), pkt(0x39, 2), pkt(0x39, 3), pkt(0x39, 4, *[0] * 12)]


def hrv(ring):
    return rows(ring, "SELECT * FROM samples WHERE kind = 'hrv' ORDER BY ts")


@pytest.mark.parametrize("end", [None, RuntimeError("disconnected"), KeyboardInterrupt()])
@pytest.mark.parametrize("today_on_the_ring", [whole(NOW), [NO_DATA]])
def test_after_the_clock_was_left_alone_readings_keep_the_rings_date(ring, end, today_on_the_ring):
    """Codex on PR 217: one hour east, the clock was left alone at 23:20. At 00:40 the ring was still on the
    day before, and its HRV was saved a day late. That holds too when the first sync broke off at its end."""
    ring.replies = {0x39: HRV}
    ring.now = datetime(2026, 11, 30, 23, 20)
    ring.activity[0], ring.drop_at_end = [], end
    if isinstance(end, KeyboardInterrupt):
        with pytest.raises(KeyboardInterrupt):
            S.main()
    else:
        assert run(ring) == (S.INCOMPLETE_EXIT if end is None else 1)
    assert clocks(ring) == 0
    before = hrv(ring)
    ring.activity[0], ring.drop_at_end = today_on_the_ring, None  # the ring's day is still Nov 30
    ring.now = datetime(2026, 12, 1, 0, 40)
    assert run(ring) == 0 and clocks(ring) == 1  # the clock is right from here on
    with contextlib.closing(store.connect(ring.db)) as db:
        S.ingest.reparse(db)
    assert before and hrv(ring) == before
    for label in ("held:hrv:2026-12-01", "hrv:2026-11-30@ring-1440"):
        assert rows(ring, f"SELECT COUNT(*) FROM raw_packets WHERE label = '{label}'") == [(len(HRV),)]
    # The next sync, with the clock right, has the new day. The Mac's own clock may have gone back meanwhile.
    ring.activity = {n: whole(ring.now - timedelta(days=n)) for n in range(S.DAYS)}
    ring.now -= timedelta(minutes=30)
    assert run(ring) == 0
    assert len(hrv(ring)) > len(before)


STRESS = [pkt(0x37, *p[1:15]) for p in HRV]


@pytest.mark.parametrize("today_on_the_ring", [whole(NOW + timedelta(days=1)), [NO_DATA]])
def test_stress_is_filed_when_the_ring_is_seen_to_have_the_macs_date(ring, monkeypatch, today_on_the_ring):
    """Codex on PR 217: the link dropped at the clock, and the next sync was a day later. The ring only gives
    today's stress, so keeping it raw left that day out for good."""
    def drop(_client):
        raise RuntimeError("disconnected")

    with monkeypatch.context() as m:
        m.setattr(S, "set_clock", drop)
        assert run(ring) == 1
    assert S.clock_is_due()
    ring.now += timedelta(days=1)
    ring.replies = {0x37: STRESS, 0x39: HRV}
    ring.activity = {n: whole(ring.now - timedelta(days=n)) for n in range(S.DAYS)}
    ring.activity[0] = today_on_the_ring
    assert run(ring) == 0 and not S.clock_is_due()
    with contextlib.closing(store.connect(ring.db)) as db:
        for replayed in (False, True):
            if replayed:
                S.ingest.reparse(db)
            assert rows(ring, "SELECT DISTINCT substr(ts, 1, 10) FROM samples WHERE kind = 'stress'") == [("2026-12-01",)]


def big(kind, *payload):
    return bytes([0xBC, kind, *struct.pack("<H", len(payload)), 0, 0, *payload])


SPO2, TEMP = [0, *[96, 98] * 24], [0, 30, *[165] * 48]
SLEEP = [1, 0, 8, *struct.pack("<HH", 23 * 60, 6 * 60), 2, 240, 3, 180]
KINDS = ("hrv", "spo2", "stress", "temp")


@pytest.mark.parametrize("activity", ["both days", "yesterday only"])
@pytest.mark.parametrize("ring_ahead_days", [-1, 0, 1])
def test_readings_get_the_rings_own_date(ring, ring_ahead_days, activity):
    """Issue 219: after a flight the ring can still be on another date, and the sync counted back from the Mac's."""
    today = NOW + timedelta(days=ring_ahead_days)
    ring.activity = {n: whole(today - timedelta(days=n)) for n in range(S.DAYS)}
    if activity == "yesterday only":
        ring.activity[0] = [NO_DATA]
    ring.replies = {0x37: STRESS, 0x39: HRV}
    ring.big = {0x2A: big(0x2A, *SPO2), 0x25: big(0x25, *TEMP), 0x27: big(0x27, *SLEEP)}
    assert run(ring) == 0 and clocks(ring) == 1
    with contextlib.closing(store.connect(ring.db)) as db:
        for replayed in (False, True):
            if replayed:
                assert "errors" not in S.ingest.reparse(db)
            newest = rows(ring, "SELECT kind, MAX(substr(ts, 1, 10)) FROM samples WHERE kind IN "
                                f"{KINDS} GROUP BY kind ORDER BY kind")
            assert newest == [(kind, str(today.date())) for kind in KINDS]
            assert rows(ring, "SELECT substr(end, 1, 10) FROM sleep_sessions") == [(str(today.date()),)]
    if ring_ahead_days == 0 and activity == "both days":  # an everyday sync keeps every reply once
        assert rows(ring, "SELECT COUNT(*) FROM raw_packets WHERE label LIKE 'held:%' OR label LIKE '%@%'") == [(0,)]


def test_a_ring_clock_no_time_zone_explains_files_nothing(ring, capsys):
    """A ring that restarted on an old date: its "today" can't be placed."""
    ring.activity = {n: whole(NOW - timedelta(days=n + 2)) for n in range(S.DAYS)}
    ring.replies = {0x39: HRV}
    assert_incomplete(ring, run(ring), clock=1)
    assert not hrv(ring) and "sync reads again what the ring still has" in capsys.readouterr().out
    assert rows(ring, "SELECT COUNT(DISTINCT label) FROM raw_packets WHERE label LIKE 'held:hrv:%'") == [(S.DAYS,)]


def test_after_a_flight_a_ring_that_was_not_worn_is_not_dated_by_guess(ring):
    """Without activity nothing tells the ring's date. In the same time zone the Mac's is used, as always."""
    ring.activity = {n: [NO_DATA] for n in range(S.DAYS)}
    ring.replies = {0x39: HRV}
    assert run(ring) == 0
    before = hrv(ring)
    assert before
    S.remember_clock(S.utc_offset_min() + 60)
    assert S.clock_zone_changed()
    ring.now += timedelta(days=1)
    assert run(ring) == S.INCOMPLETE_EXIT and hrv(ring) == before
    assert not S.clock_zone_changed()
    assert run(ring) == 0 and len(hrv(ring)) > len(before)


def test_both_gaps_are_named(ring, capsys):
    """An older day that is missing must not hide that today's stress has to be read before midnight."""
    S.remember_clock_due()
    ring.activity[0] = ring.activity[1] = [NO_DATA]
    ring.activity[4] = []
    ring.replies = {0x37: STRESS}
    assert_incomplete(ring, run(ring), clock=1)
    out = capsys.readouterr().out
    assert "activity did not arrive in full for 4 days ago. Also, the ring's clock" in out
    assert "Sync again before midnight" in out


def test_an_empty_reply_asks_for_no_other_sync(ring):
    S.remember_clock_due()
    ring.activity[0] = ring.activity[1] = [NO_DATA]
    assert run(ring) == 0


@pytest.mark.parametrize("doubt", ["clock left alone", "another time zone"])
@pytest.mark.parametrize("ring_ahead_min", [-180, -60, -2, 0, 2, 60, 180])
@pytest.mark.parametrize("midnight_after", range(0, 30, 2))
@pytest.mark.parametrize("whose_midnight", ["mac", "ring"])
def test_nothing_is_filed_under_a_day_the_ring_was_not_on(
        ring, monkeypatch, ring_ahead_min, midnight_after, whose_midnight, doubt):
    """A minute passes with every request, and midnight, the Mac's or the ring's, comes after any of them."""
    midnight = datetime(2026, 12, 1)
    ahead = timedelta(minutes=ring_ahead_min)
    ring.now = midnight - timedelta(minutes=midnight_after) - (ahead if whose_midnight == "ring" else timedelta())
    true_day = {}  # reply -> the ring's day it is about
    ring_days = set()

    async def uart(_client, _tap, cmd, sub):
        ring.now += timedelta(minutes=1)
        today = ring.now + ahead
        ring_days.add(today.date())
        if cmd == 0x43:
            return whole(today - timedelta(days=sub[0]))
        if cmd not in (0x37, 0x39):
            return []
        reply = [pkt(cmd, 0xEE, len(true_day))]
        true_day[reply[0]] = (today - timedelta(days=sub[0] if sub else 0)).date()
        return reply

    monkeypatch.setattr(S, "uart", uart)
    if doubt == "another time zone":
        S.remember_clock(S.utc_offset_min() + 60)
    else:
        S.remember_clock_due()
    run(ring)
    filed = rows(ring, "SELECT label, hex FROM raw_packets WHERE label LIKE 'hrv:%' OR label LIKE 'stress:%'")
    assert all(S.ingest.split_label(label)[0].split(":")[1] == str(true_day[bytes(reply)]) for label, reply in filed)
    assert len(filed) == (len(true_day) if len(ring_days) == 1 else 0)


def test_the_note_about_the_clock_keeps_the_time_zone(ring):
    assert run(ring) == 0
    offset = S._clock_note()["utc_offset_min"]
    ring.activity[0] = []
    ring.now += timedelta(minutes=5)
    run(ring)
    assert S.clock_is_due() and S.clock_moved_back(offset - 60) == 60


@pytest.mark.parametrize("worn", list(itertools.product([True, False], repeat=S.DAYS)))
def test_a_healthy_ring_always_finishes_whatever_days_it_was_worn(ring, worn):
    """Codex and Antigravity on PR 217: a ring not worn for two days could never finish a sync."""
    ring.activity = {n: whole(NOW - timedelta(days=n)) if on else [NO_DATA] for n, on in enumerate(worn)}
    assert run(ring) == 0
    assert clocks(ring) == 1


def test_an_incomplete_run_does_not_count_as_a_sync(ring):
    ring.activity[0] = []
    run(ring)
    db = store.connect(ring.db)
    try:
        assert not store.synced_ok_since(db, NOW - timedelta(days=1))
    finally:
        db.close()
    ring.activity[0] = whole(NOW)
    ring.now = NOW + timedelta(minutes=5)
    assert run(ring) == 0
    assert rows(ring, "SELECT status FROM sync_runs ORDER BY synced_at") == [("incomplete",), ("ok",)]
