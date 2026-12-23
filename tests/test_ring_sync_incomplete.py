# SPDX-License-Identifier: MIT
"""The spare Mac sync sets the ring's clock only when all the activity history is stored in whole.

Setting the clock back was seen to make the ring drop that day's activity (docs/PROMISES.md R2), so a
reply that is missing, cut off or damaged must leave the clock alone, and the run must not count as "ok".
Every reply here is made up; no Bluetooth is used."""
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
    requests, the clock writes and the battery reads in order; `ring.now` is the Mac's clock."""
    state = SimpleNamespace(now=NOW, events=[], db=tmp_path / "ring.db",
                            activity={n: whole(NOW - timedelta(days=n)) for n in range(S.DAYS)},
                            on_request=lambda cmd, sub: None)

    class Clock(datetime):
        @classmethod
        def now(cls, tz=None):
            return state.now if tz is None else datetime.now(tz)

    async def notify(*_a):
        return None

    async def write_v2(_uuid, req, response=False):
        state.events.append(("v2", bytes(req)))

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
        state.events.append(("battery", source))
        return SimpleNamespace(battery_level=80, charging=False)

    async def nothing(*_a, **_k):
        return None

    async def uart(_client, _tap, cmd, sub):
        state.on_request(cmd, sub)
        state.events.append((cmd, list(sub)))
        return state.activity[sub[0]] if cmd == 0x43 else []

    monkeypatch.setattr(S, "datetime", Clock)
    monkeypatch.setattr(S, "connected_ring", found)
    monkeypatch.setattr(S, "make_client", lambda _dev: Client())
    monkeypatch.setattr(S, "Tap", lambda _client: None)
    monkeypatch.setattr(S, "_battery", battery)
    monkeypatch.setattr(S, "keep_profile", nothing)
    monkeypatch.setattr(S, "uart", uart)
    monkeypatch.setattr(S, "remember_clock", lambda *_a: None)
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


def assert_incomplete(ring, code):
    assert code == S.INCOMPLETE_EXIT
    assert clocks(ring) == 0
    assert rows(ring, "SELECT status, battery FROM sync_runs") == [("incomplete", 80)]


def test_whole_activity_sets_the_clock_once_after_all_the_history(ring):
    assert run(ring) == 0
    assert clocks(ring) == 1
    kinds = [kind for kind, _ in ring.events]
    assert kinds[-2:] == ["clock", "battery"] and kinds.count(0x43) == S.DAYS and kinds.count("v2") == 3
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
    kept = rows(ring, "SELECT hex FROM raw_packets WHERE label = 'steps:0' ORDER BY rowid")
    assert [bytes(p) for (p,) in kept] == packets
    assert len(rows(ring, "SELECT 1 FROM raw_packets WHERE label = 'steps:6'")) == 4


def test_an_older_day_not_in_whole_leaves_the_clock_alone_too(ring, capsys):
    ring.activity[1] = []
    ring.activity[3] = [HEADER]
    assert_incomplete(ring, run(ring))
    assert "for: yesterday, 3 days ago." in capsys.readouterr().out


def test_an_incomplete_sync_asks_for_the_same_history(ring):
    """Only the clock write is left out: every request, and its bytes, stay as they were."""
    run(ring)
    normal = [e for e in ring.events if e[0] != "clock"]
    ring.events.clear()
    ring.activity[0] = []
    run(ring)
    assert ring.events == normal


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


def test_midnight_during_the_sync_leaves_the_clock_alone(ring):
    """The new day's activity was never asked for."""
    ring.now = datetime(2026, 11, 30, 23, 59)

    def request(cmd, _sub):
        if cmd == 0x37:
            ring.now = datetime(2026, 12, 1, 0, 0)

    ring.on_request = request
    assert_incomplete(ring, run(ring))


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
