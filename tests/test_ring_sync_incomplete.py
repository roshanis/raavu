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
from datetime import date, datetime, timedelta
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
            reply = state.big[req[1]]
            state.on_big(None, reply() if callable(reply) else reply)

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


def replayed(ring):
    """The history as it is, and once more after it is rebuilt from the raw replies."""
    yield
    with contextlib.closing(store.connect(ring.db)) as db:
        assert "errors" not in S.ingest.reparse(db)
    yield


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


@pytest.mark.parametrize("whole_at, told", [
    (2, None), (3, "in full for yesterday"), (99, "today's and yesterday's activity did not")])
def test_yesterday_is_named_when_it_was_missing_twice(ring, capsys, whole_at, told):
    """Before the clock it is read again with today, and then it is named once: with today when that failed too."""
    good = ring.activity[1]

    def activity(days_ago, nth):
        if days_ago == 1:
            ring.activity[1] = good if nth >= whole_at else [ERROR]

    ring.on_activity = activity
    run(ring)
    out = capsys.readouterr().out
    assert out.count("yesterday") == (told is not None)
    assert told is None or told in out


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


@pytest.mark.parametrize("decoder", ["_step_row", "parse_steps", "steps_dates"])
@pytest.mark.parametrize("read", [1, 2])
def test_activity_that_breaks_the_decoder_is_saved_raw(ring, monkeypatch, decoder, read):
    """Codex on PR 264: whether it is whole and which dates it has were looked at first, so it was lost. The first
    read of today, and the one right before the clock. Even an error must find it saved already."""
    real, broken, saved_then = getattr(P, decoder), [], []

    def saved(label="%steps:0"):
        return [bytes(p) for p, in rows(ring, f"SELECT hex FROM raw_packets WHERE label LIKE '{label}' ORDER BY id")]

    def decode(*args):
        if broken:
            saved_then.append(saved())
            raise ValueError("made-up corrupt reply")
        return real(*args)

    def activity(days_ago, nth):
        if days_ago == 0 and nth == read:
            broken.append(True)

    monkeypatch.setattr(P, decoder, decode)
    ring.on_activity = activity
    assert run(ring) == 1 and clocks(ring) == 0
    assert saved_then[0][:4 * read] == saved()[:4 * read] == ring.activity[0] * read
    # Once it is known to be whole, a later --reparse finds it too.
    assert saved("steps:0") == ring.activity[0] * (1 if decoder == "_step_row" else read)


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
    ring.activity[0], ring.drop_at_end = today_on_the_ring, None  # the ring's day is still Nov 30
    ring.now = datetime(2026, 12, 1, 0, 40)
    assert run(ring) == 0 and clocks(ring) == 1  # the clock is right from here on
    for _ in replayed(ring):
        assert hrv(ring) == [("hrv", f"2026-11-{day}T00:00", 41) for day in range(24, 31)]
    for label in ("held:hrv:2026-12-01", "hrv:2026-11-30@ring-1440"):
        assert rows(ring, f"SELECT COUNT(*) FROM raw_packets WHERE label = '{label}'") == [(len(HRV),)]
    # The next sync, with the clock right, has the new day. The Mac's own clock may have gone back meanwhile.
    ring.activity = {n: whole(ring.now - timedelta(days=n)) for n in range(S.DAYS)}
    ring.now -= timedelta(minutes=30)
    assert run(ring) == 0
    assert hrv(ring)[-1] == ("hrv", "2026-12-01T00:00", 41)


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
    for _ in replayed(ring):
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
    for _ in replayed(ring):
        newest = rows(ring, "SELECT kind, MAX(substr(ts, 1, 10)) FROM samples WHERE kind IN "
                            f"{KINDS} GROUP BY kind ORDER BY kind")
        assert newest == [(kind, str(today.date())) for kind in KINDS]
        assert rows(ring, "SELECT substr(end, 1, 10) FROM sleep_sessions") == [(str(today.date()),)]
    # Every reply is kept as it came, and filed once.
    held, filed = (rows(ring, f"SELECT hex FROM raw_packets WHERE {what} ORDER BY id") for what in (
        "label LIKE 'held:%' AND label NOT LIKE 'held:steps:%'", "label LIKE 'hrv:%' OR label LIKE 'stress:%' OR label LIKE 'big:%'"))
    assert held == filed and len(held) == (S.DAYS + 1) * len(HRV) + 3
    assert bool(rows(ring, "SELECT 1 FROM raw_packets WHERE label LIKE '%@%'")) == (ring_ahead_days != 0)


def clock_was_set(ring):
    """This Mac's last sync set the ring's clock, in the time zone it is in now."""
    S.remember_clock(S.utc_offset_min())


def test_a_ring_clock_no_time_zone_explains_files_nothing(ring, capsys):
    """A ring that restarted on an old date: its "today" can't be placed."""
    ring.activity = {n: whole(NOW - timedelta(days=n + 2)) for n in range(S.DAYS)}
    ring.replies = {0x39: HRV}
    assert_incomplete(ring, run(ring), clock=1)
    assert not hrv(ring) and "sync reads again what the ring still has" in capsys.readouterr().out
    assert rows(ring, "SELECT COUNT(DISTINCT label) FROM raw_packets WHERE label LIKE 'held:hrv:%'") == [(S.DAYS,)]


def test_after_a_flight_a_ring_that_was_not_worn_is_not_dated_by_guess(ring):
    """Without activity nothing tells the ring's date. The Mac's is used only when it set the ring's clock last time,
    in the time zone it is in now."""
    ring.activity = {n: [NO_DATA] for n in range(S.DAYS)}
    ring.replies = {0x39: HRV}
    clock_was_set(ring)
    assert run(ring) == 0
    before = hrv(ring)
    assert before
    S.remember_clock(S.utc_offset_min() + 60)
    assert not S.clock_is_known()
    ring.now += timedelta(days=1)
    assert run(ring) == S.INCOMPLETE_EXIT and hrv(ring) == before
    assert S.clock_is_known()
    assert run(ring) == 0 and len(hrv(ring)) > len(before)


@pytest.mark.parametrize("at, dated", [((23, 30), False), ((23, 0), False), ((22, 59), True),
                                       ((0, 30), False), ((1, 0), False), ((1, 1), True)])
def test_without_activity_nothing_is_dated_within_an_hour_of_midnight(ring, at, dated):
    """The ring's clock can be a few minutes off, and nothing shows on which side of its midnight it was."""
    ring.activity = {n: [NO_DATA] for n in range(S.DAYS)}
    ring.replies = {0x39: HRV}
    ring.now = datetime(2026, 11, 30, *at)
    clock_was_set(ring)
    assert run(ring) == (0 if dated else S.INCOMPLETE_EXIT) and bool(hrv(ring)) == dated
    ring.now = datetime(2026, 12, 1, 8)
    assert run(ring) == 0 and hrv(ring)


def test_without_activity_a_clock_that_was_left_alone_gives_no_date(ring):
    """The same time zone as last time, but a sync since got as far as the clock and didn't set it."""
    ring.activity = {n: [NO_DATA] for n in range(S.DAYS)}
    ring.replies = {0x39: HRV}
    clock_was_set(ring)
    S.remember_clock_due()
    assert run(ring) == S.INCOMPLETE_EXIT and not hrv(ring)
    assert run(ring) == 0 and hrv(ring)


@pytest.mark.parametrize("silent", [None, "heart rate", "HRV", "stress", "sleep", "SpO2", "temperature"])
def test_a_request_without_any_answer_is_named(ring, capsys, silent):
    """Codex on PR 264: silence passed for "no data", and the day's stress was gone the next morning. It is told, and
    the sync still counts: a ring without the sensor may never answer."""
    ring.replies = {cmd: [pkt(cmd, 0xFF)] for cmd in (0x15, 0x37, 0x39)}
    ring.big = {0x27: big(0x27, 0), 0x25: big(0x25), 0x2A: big(0x2A, 0, *[0] * 48)}
    asked = {"heart rate": 0x15, "HRV": 0x39, "stress": 0x37, "sleep": 0x27, "SpO2": 0x2A, "temperature": 0x25}
    for replies in (ring.replies, ring.big):
        replies.pop(asked.get(silent), None)
    assert run(ring) == 0
    out = capsys.readouterr().out
    assert out.count("did not answer") == (silent is not None)
    assert silent is None or f"the ring did not answer in time about {silent}. The next sync" in out
    assert ("only gives the current day's stress" in out) == (silent == "stress")


@pytest.mark.parametrize("spo2, sleep, temperature, silent", [
    (["spo2"], [], ["sleep", "temp"], None),      # the night came during the next request, with that one's answer
    (["spo2"], [], ["sleep"], "temperature"),     # and then nothing came for that one
    ([], ["spo2", "sleep"], ["temp"], None),
    ([], ["spo2"], ["sleep"], "temperature"),     # everything one request late
    ([], [], ["spo2"], "sleep, temperature"),
    (["spo2"], ["cut off"], ["temp"], None),      # part of an answer is one too
    (["spo2"], [], ["temp", "cut off"], None),
])
def test_silence_is_told_by_what_a_late_frame_is_about(ring, capsys, spo2, sleep, temperature, silent):
    """Codex on PR 264: a night that came late was saved, and the sync said that there was no answer about sleep. A
    frame says itself what it is about (docs/PROTOCOL.md 3). Every byte that came is kept raw."""
    frames = {"spo2": big(0x2A, *SPO2), "sleep": big(0x27, *SLEEP), "temp": big(0x25, *TEMP),
              "cut off": big(0x27, *SLEEP)[:9]}
    ring.replies = {cmd: [pkt(cmd, 0xFF)] for cmd in (0x15, 0x37, 0x39)}
    came = {0x2A: spo2, 0x27: sleep, 0x25: temperature}
    ring.big = {asked: b"".join(frames[name] for name in names) for asked, names in came.items() if names}
    assert run(ring) == 0
    out = capsys.readouterr().out
    assert out.count("did not answer") == (silent is not None)
    assert silent is None or f"did not answer in time about {silent}. The" in out
    nights = rows(ring, "SELECT 1 FROM sleep_sessions")
    assert len(nights) == any("sleep" in names for names in came.values())
    assert [bytes(p) for p, in rows(ring, "SELECT hex FROM raw_packets WHERE label LIKE 'held:big:%' ORDER BY id")] == (
        [ring.big[asked] for asked in came if asked in ring.big])


def test_a_reading_that_came_late_is_named_as_what_it_is(ring, capsys):
    """Codex on PR 264: a night that came during the request for temperature was called temperature."""
    ring.activity = {n: [NO_DATA] for n in range(S.DAYS)}
    ring.big = {0x25: big(0x27, *SLEEP)}
    assert_incomplete(ring, run(ring), clock=1)
    assert "(sleep)" in capsys.readouterr().out


def test_both_gaps_are_named(ring, capsys):
    """An older day that is missing must not hide that today's stress has to be read before midnight."""
    S.remember_clock_due()
    ring.activity[0] = ring.activity[1] = [NO_DATA]
    ring.activity[6] = []
    ring.replies = {0x37: STRESS}
    assert_incomplete(ring, run(ring), clock=1)
    out = capsys.readouterr().out
    assert "activity did not arrive in full for 6 days ago. Also, the ring's date was not certain" in out
    assert "(stress)" in out and "Sync again before midnight" in out


def test_a_failed_last_check_hides_no_other_gap(ring, capsys):
    """Codex and Antigravity on PR 264: only the activity was named, and the stress was lost with the day."""
    S.remember_clock(S.utc_offset_min() + 60)
    ring.replies = {0x37: STRESS, 0x39: HRV}
    ring.activity[4] = []

    def activity(days_ago, nth):
        if days_ago < 2 and nth > 1 or days_ago == 5 and nth > 1:
            ring.activity[days_ago] = []

    ring.on_activity = activity
    assert_incomplete(ring, run(ring))
    out = capsys.readouterr().out
    assert "for 4 days ago. Also, today's and yesterday's activity did not arrive in full, so the ring's clock was not" in out
    assert "(HRV, stress)" in out and "Sync again before midnight" in out
    assert rows(ring, "SELECT notes FROM sync_runs")[0][0].count("(HRV, stress)") == 1
    assert [ts[:10] for _, ts, _ in hrv(ring)] == [f"2026-11-{day}" for day in (25, 26, 27, 28, 29, 30)]


def test_a_failed_last_check_keeps_no_dated_reading_back(ring):
    """The same, but the last answer about today arrived: the ring's date is certain without the clock."""
    S.remember_clock(S.utc_offset_min() + 60)
    ring.replies = {0x37: STRESS, 0x39: HRV}

    def activity(days_ago, nth):
        if days_ago == 1 and nth > 1:
            ring.activity[1] = []

    ring.on_activity = activity
    assert_incomplete(ring, run(ring))
    assert rows(ring, "SELECT ts, value FROM samples WHERE kind = 'stress'") == [("2026-11-30T00:00", 41)]
    assert len(hrv(ring)) == S.DAYS


@pytest.mark.parametrize("empty", [[], "no data"])
def test_an_empty_reply_asks_for_no_other_sync(ring, empty):
    """Codex and Antigravity on PR 264: the ring's own "no data" replies counted as readings left out."""
    S.remember_clock(S.utc_offset_min() + 60)
    ring.activity = {n: [NO_DATA] for n in range(S.DAYS)}
    ring.replies = {cmd: empty and [pkt(cmd, 0xFF)] for cmd in (0x37, 0x39)}
    ring.big = {0x27: big(0x27, 0), 0x25: big(0x25), 0x2A: big(0x2A, 0, *[0] * 48)}
    assert run(ring) == 0


@pytest.mark.parametrize("fails", [RuntimeError("disconnected"), KeyboardInterrupt()])
@pytest.mark.parametrize("known", [True, False])
def test_a_sync_that_breaks_off_files_what_is_certain(ring, monkeypatch, known, fails):
    def drop(_client, _tap, _db, _counts, _errors, _heard, _missing):
        raise fails

    async def goodbye(*_a):
        filed.append(len(hrv(ring)))

    filed, client = [], S.make_client(None)
    type(client).__aexit__ = goodbye
    monkeypatch.setattr(S, "make_client", lambda _dev: client)
    monkeypatch.setattr(S, "ask_missing_again", drop)
    if known:
        clock_was_set(ring)
    ring.replies = {0x37: STRESS, 0x39: HRV}
    with contextlib.suppress(KeyboardInterrupt):
        assert run(ring) == 1
    # The last HRV and the stress came after the last answer that shows the ring's date.
    assert filed == [len(hrv(ring))] == [S.DAYS - (not known)]  # before the goodbye to the ring, which can take long
    assert len(rows(ring, "SELECT 1 FROM samples WHERE kind = 'stress'")) == known


@pytest.mark.parametrize("drops_at", ["the last checks", "clock", "battery", "goodbye"])
def test_a_link_that_drops_at_the_end_hides_no_gap(ring, monkeypatch, capsys, drops_at):
    """Codex on PR 264: only the lost link was told, and the day's stress was gone the next morning."""
    async def drop(*_a):
        raise RuntimeError("disconnected")

    if drops_at == "battery":
        ring.drop_at_end = RuntimeError("disconnected")
    elif drops_at == "goodbye":
        client = S.make_client(None)
        type(client).__aexit__ = drop
        monkeypatch.setattr(S, "make_client", lambda _dev: client)
    else:
        monkeypatch.setattr(S, "set_clock" if drops_at == "clock" else "activity_at_risk_is_stored", drop)
    S.remember_clock(S.utc_offset_min() + 60)
    ring.now = datetime(2026, 11, 30, 23, 50)
    ring.activity = {n: [NO_DATA] if n != 4 else [] for n in range(S.DAYS)}
    ring.replies = {0x37: STRESS}
    assert run(ring) == 1
    out = capsys.readouterr().out
    assert out.count("(stress)") == out.count("Sync again before midnight") == out.count("did not answer") == 1
    # Which days are missing is only known after the last checks. Until then none is named.
    assert ("in full for 4 days ago. Also, the ring's date" in out) == (drops_at != "the last checks")
    assert ("did not arrive" in out) == (drops_at != "the last checks")
    assert "SYNC FAILED: RuntimeError: disconnected" in out


@pytest.mark.parametrize("slow, label", [(0x37, "stress"), (0x39, "hrv")])
def test_a_reply_is_kept_with_the_time_it_came(ring, monkeypatch, slow, label):
    """Asked for at 08:00:59, there at 08:01:01."""
    real = S.uart

    async def uart(client, tap, cmd, sub):
        packets = await real(client, tap, cmd, sub)
        ring.now = datetime(2026, 11, 30, 8, 1, 1) if cmd == slow else datetime(2026, 11, 30, 8, 0, 59)
        return packets

    monkeypatch.setattr(S, "uart", uart)
    ring.replies = {0x37: STRESS, 0x39: HRV}
    assert run(ring) == 0
    assert rows(ring, f"SELECT DISTINCT synced_at FROM raw_packets WHERE label LIKE '%{label}:%'") == [("2026-11-30T08:01",)]


def answer(days_ago, *days, whole=True, early=True):
    """One answer about activity, in November 2026."""
    return S.ActivityAnswer(days_ago, whole, {date(2026, 11, day) for day in days}, early, NOW.date())


@pytest.mark.parametrize("answers, expected", [
    ([answer(0, 30), answer(1, 29), answer(2, 28)], [30, 30, 30]),
    ([answer(0, 28), answer(1, 28), answer(2, 27)], [28, None, 29]),  # the ring's midnight after the first
    ([answer(0, 30), answer(1, 28)], [None, None]),  # they contradict each other
    ([answer(0, 30), answer(1, 28), answer(2, 28), answer(0, 30)], [None] * 4),
    ([answer(0, 28), answer(1, 29)], [None, None]),  # two days further on
    ([answer(0), answer(1, 28)], [29, 29]),  # not worn today: on the 28th the first would have had activity
    ([answer(0), answer(1, 28, early=False)], [None, 29]),  # unless those steps were its last minutes
    ([answer(0), answer(1), answer(2, 27)], [None, None, 29]),  # the second can be the first again
    ([answer(0, 29), answer(1), answer(2, 27)], [29, 29, 29]),
    ([answer(0), answer(1)], [None, None]),
    ([answer(0, whole=False), answer(1, 28), answer(2, 27)], [None, None, 29]),  # the second can be the first's, late
    ([answer(0, whole=False), answer(1), answer(2, 27)], [None, None, 29]),
    ([answer(0, 29), answer(1, whole=False), answer(1, 28), answer(0, 29)], [29, None, None, 29]),
    ([answer(0, 29, whole=False), answer(1, 28), answer(2, 27)], [None, None, 29]),
    ([answer(5, 24), answer(6, 23, whole=False), answer(6, 23), answer(0, 30)], [29, None, None, 30]),  # after midnight?
    ([answer(0, 28), answer(6, 22), answer(0)], [28, 28, 29]),  # the 28th had activity already
    ([answer(1), answer(1, 28, early=False)], [28, 29]),
    ([answer(0, 29), answer(1, 29), answer(2, 27)], [29, None, 29]),  # the first answer came again
    ([answer(0, 28), answer(6, 22), answer(0), answer(1, 28)], [28, 28, 29, 29]),
    ([answer(0), answer(0, 29), answer(1, 28)], [29, 29, 29]),  # the day's first steps, in between
])
def test_what_the_answers_tell_about_the_rings_date(answers, expected):
    assert S.ring_dates(answers) == [day and date(2026, 11, day) for day in expected]


def test_the_last_minutes_of_a_day_do_not_tell_what_was_there_before_them(ring, capsys):
    """Its first steps at 23:58, after "no data" for today and before midnight: that answer was still from the old day."""
    ring.activity = {n: whole(NOW - timedelta(days=n - 1)) for n in range(S.DAYS)}
    ring.activity[0], ring.activity[1] = [NO_DATA], [HEADER, pkt(0x43, 0x26, 0x11, 0x30, 95, 0, 1, 30, 0, 100, 0, 80, 0)]
    ring.replies = {0x39: HRV}
    ring.now = datetime(2026, 12, 1, 0, 0, 30)
    assert_incomplete(ring, run(ring), clock=1)
    assert "(HRV)" in capsys.readouterr().out
    assert [ts[:10] for _, ts, _ in hrv(ring)] == [f"2026-11-{day}" for day in (25, 26, 27, 28, 29, 30)]


def test_a_late_answer_that_is_asked_for_again_costs_no_reading(ring):
    good, ring.activity[4] = ring.activity[4], ring.activity[3]

    def activity(days_ago, nth):
        if days_ago == 4 and nth == 2:
            ring.activity[4] = good

    ring.on_activity = activity
    ring.replies = {0x37: STRESS, 0x39: HRV}
    assert run(ring) == 0
    assert len(hrv(ring)) == S.DAYS


SECRET_DAY = {"hrv": lambda d: 20 + d.day, "stress": lambda d: 20 + d.day, "spo2": lambda d: 60 + d.day,
              "temp": lambda d: round(30 + d.day / 10, 1)}


def ticking(ring, monkeypatch, ahead_min, lost=(), worn=lambda day: True, seconds=60, late=False, again=()):
    """A ring that answers by its own clock, `ahead_min` before the Mac's. Time passes with every request, and each
    reading tells the day it is about. `lost`: which answers about activity don't come, or come `late`, in place of
    the next one. `again`: in place of which ones the answer before comes once more."""
    ring.ahead = timedelta(minutes=ahead_min)
    ring.heard = 0

    def today():
        return (ring.now + ring.ahead).date()

    async def uart(_client, _tap, cmd, sub):
        ring.now += timedelta(seconds=seconds)
        day = today() - timedelta(days=sub[0] if cmd != 0x15 and sub else 0)
        if cmd == 0x43:
            ring.heard += 1
            before, ring.answer = getattr(ring, "answer", None), whole(day, 1) if worn(day) else [NO_DATA]
            nth = ring.heard - 1
            return [] if nth in lost else before if late and nth - 1 in lost or nth in again else ring.answer
        value = SECRET_DAY["hrv"](day)
        return [] if cmd == 0x15 else [pkt(cmd, 0, 5, 30), pkt(cmd, 1, 0, value, *[0] * 11), *(pkt(cmd, n) for n in (2, 3, 4))]

    def frame(kind):
        ring.now += timedelta(seconds=seconds)
        day = today()
        if kind == 0x27:
            return big(kind, 1, 0, 8, *struct.pack("<HH", 23 * 60, 6 * 60), 2, 200 + day.day, 3, 180)
        return big(kind, 0, *([SECRET_DAY["spo2"](day)] * 48 if kind == 0x2A else [30] + [100 + day.day] * 48))

    monkeypatch.setattr(S, "uart", uart)
    ring.big = {kind: functools.partial(frame, kind) for kind in (0x2A, 0x25, 0x27)}
    real = S.set_clock

    async def set_clock(client):
        await real(client)
        ring.ahead = timedelta()

    monkeypatch.setattr(S, "set_clock", set_clock)


def days_filed(ring):
    """The days in the history, by kind. Fails when a reading is not on the ring's day it is about."""
    days = {}
    for kind, ts, value in rows(ring, f"SELECT kind, ts, value FROM samples WHERE kind IN {KINDS}"):
        day = date.fromisoformat(ts[:10])
        assert value == SECRET_DAY[kind](day), (kind, ts, value)
        days.setdefault(kind, set()).add(day)
    for end, minutes in rows(ring, "SELECT end, MAX(minutes) FROM sleep_sessions JOIN sleep_stages ON session = start GROUP BY start"):
        day = date.fromisoformat(end[:10])
        assert minutes == 200 + day.day, (end, minutes)
        days.setdefault("sleep", set()).add(day)
    return days


NOV30, DEC1 = date(2026, 11, 30), date(2026, 12, 1)


def test_an_answer_that_came_after_a_reading_does_not_date_it(ring, monkeypatch):
    """Codex and Antigravity on PR 264: the first activity was lost, and the ring's midnight passed before the second.
    The same HRV was saved on Nov 30 and Dec 1, and the sync said "ok"."""
    S.remember_clock(S.utc_offset_min() - 60)
    ring.now = datetime(2026, 12, 1, 0, 55, 30)
    ticking(ring, monkeypatch, -60, lost=[0], seconds=90)  # HRV at 23:59 on the ring, the next activity at 00:01
    assert_incomplete(ring, run(ring), clock=1)
    assert days_filed(ring)["hrv"] == {DEC1 - timedelta(days=n) for n in range(2, S.DAYS)}
    assert rows(ring, "SELECT COUNT(*) FROM raw_packets WHERE label = 'hrv:2026-12-01'") == [(0,)]


@pytest.mark.parametrize("not_worn, last, fault", [
    ([DEC1], 6, {"lost": [0], "late": True}), ([NOV30, DEC1], 5, {"lost": [0], "late": True}),
    ([NOV30, DEC1], 5, {"again": [1]})])
def test_an_answer_about_the_day_before_does_not_date_the_next_reading(ring, monkeypatch, capsys, not_worn, last, fault):
    """Codex on PR 264: Nov 30's activity, or its "no data", came in place of the 29th's, so the ring seemed to be on
    Dec 1. The same HRV was saved on Nov 29 and 30, and the sync said "ok"."""
    clock_was_set(ring)
    ring.now = datetime(2026, 11, 30, 23, 53, 30)  # midnight after the second HRV
    ticking(ring, monkeypatch, 0, worn=lambda day: day not in not_worn, **fault)
    assert_incomplete(ring, run(ring), clock=1)
    assert days_filed(ring)["hrv"] == {DEC1 - timedelta(days=n) for n in range(2, last + 1)}
    assert "HRV" in capsys.readouterr().out


def test_a_night_is_not_saved_twice_when_the_ring_passes_midnight(ring, monkeypatch):
    """Codex on PR 264: a first Mac sync, the ring an hour ahead. Its new date showed only at the end."""
    ring.now = datetime(2026, 11, 30, 22, 38)
    ticking(ring, monkeypatch, 60)
    assert_incomplete(ring, run(ring), clock=1)
    ring.now += timedelta(hours=10)
    assert run(ring) == 0
    for _ in replayed(ring):
        assert days_filed(ring)["sleep"] <= {NOV30, DEC1}


def test_the_macs_midnight_does_not_move_a_reading(ring, monkeypatch):
    """Antigravity on PR 264: Dec 1's HRV was saved as Nov 30's, and then replaced by it."""
    ring.now = datetime(2026, 11, 30, 23, 57, 30)
    ticking(ring, monkeypatch, 60)
    assert run(ring) == 0
    assert days_filed(ring)["hrv"] == {DEC1 - timedelta(days=n) for n in range(S.DAYS)}


@pytest.mark.parametrize("ring_today, lost", [
    (datetime(2000, 1, 10, 8), [1]), (datetime(2000, 1, 10, 8), []), (datetime(2026, 12, 1, 8), [0, 1])])
def test_a_lost_answer_is_not_a_ring_that_was_not_worn(ring, monkeypatch, ring_today, lost):
    """Antigravity on PR 264: a ring whose clock was never set, or a day ahead, was given the Mac's date."""
    clock_was_set(ring)
    ticking(ring, monkeypatch, (ring_today - NOW).total_seconds() / 60, lost, worn=lambda day: day.day in (9, 30))
    assert_incomplete(ring, run(ring), clock=1)
    assert days_filed(ring).get("stress", set()) <= {DEC1}


def test_an_everyday_sync_over_midnight_saves_no_day_wrong(ring, monkeypatch):
    """Antigravity on PR 264: the ring two minutes fast, its new day two minutes before the Mac's."""
    clock_was_set(ring)
    ring.now = datetime(2026, 11, 30, 23, 50)
    ticking(ring, monkeypatch, 2)
    assert_incomplete(ring, run(ring), clock=1)
    first = days_filed(ring)
    assert first["stress"] == {DEC1} and len(first["hrv"]) >= S.DAYS - 2


CLOCK_STATES = {"left alone": lambda ring: S.remember_clock_due(), "first sync": lambda ring: None, "known": clock_was_set,
                "another time zone": lambda ring: S.remember_clock(S.utc_offset_min() + 60)}
WORN = {"every day": lambda day: True, "not today": lambda day: day not in (NOV30, DEC1), "never": lambda day: False}
SYNCS = list(itertools.product(CLOCK_STATES, WORN, [(), (0,), (0, 1), (7, 8, 9, 10)], [-180, -60, -2, 0, 2, 60, 180],
                               range(0, 32), ["mac", "ring"]))


@pytest.mark.parametrize("clock, worn, lost, ahead_min, midnight_after, whose_midnight", [
    case for case in SYNCS[::83]
    # A clock that this Mac set is right, or shows that it isn't.
    if case[0] != "known" or abs(case[3]) < 60 or case[1:3] == ("every day", ())])
def test_no_reading_is_filed_under_a_day_the_ring_was_not_on(
        ring, monkeypatch, capsys, clock, worn, lost, ahead_min, midnight_after, whose_midnight):
    """A minute passes with every request, and midnight, the Mac's or the ring's, comes after any of them."""
    CLOCK_STATES[clock](ring)
    ring.now = datetime(2026, 12, 1) - timedelta(minutes=midnight_after)
    if whose_midnight == "ring":
        ring.now -= timedelta(minutes=ahead_min)
    ticking(ring, monkeypatch, ahead_min, lost, WORN[worn])
    started = (ring.now + ring.ahead).date()
    code = run(ring)
    out = capsys.readouterr().out
    filed = days_filed(ring)
    # What is not in the history is named, and only then.
    held = {name: rows(ring, f"SELECT COUNT(DISTINCT batch) FROM raw_packets WHERE label LIKE 'held:{kind}%'")[0][0]
            - rows(ring, f"SELECT COUNT(DISTINCT batch) FROM raw_packets WHERE label LIKE '{kind}%'")[0][0]
            for kind, name in S.RELATIVE_KINDS.items()}
    left = [name for name, count in held.items() if count]
    assert (f"({', '.join(left)})" in out) if left else "not in your history yet" not in out
    assert code == (S.INCOMPLETE_EXIT if left or not clocks(ring) else 0)
    same_day = started == (ring.now + timedelta(minutes=ahead_min)).date()
    if worn == "every day" and not lost:
        assert not left if same_day else sum(held.values()) <= 6  # those around the midnight
    # With the clock right, one more sync brings what the ring still has.
    if clocks(ring):
        ring.now += timedelta(hours=9)
        assert run(ring) == 0
        today = ring.now.date()
        assert days_filed(ring)["hrv"] >= {today - timedelta(days=n) for n in range(S.DAYS)}
        assert all(today in days and filed.get(kind, set()) <= days for kind, days in days_filed(ring).items())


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
