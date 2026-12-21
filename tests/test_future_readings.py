# SPDX-License-Identifier: MIT
"""#116: a reading or night dated more than a day after the reply arrived came from a wrong ring
clock. It is not stored, but the raw reply is, so a re-parse sees the same rule. Synthetic data only."""
import struct
from datetime import datetime, timedelta

import pytest

import ingest
import store


def pkt(*vals):
    body = bytes(vals) + bytes(15 - len(vals))
    return body + bytes([sum(body) & 0xFF])


def bcd(n):
    return (n // 10) << 4 | n % 10


def steps_pkt(y, m, d, slot, idx, total, steps):
    return pkt(0x43, bcd(y), bcd(m), bcd(d), slot, idx, total, *struct.pack("<HHH", 7, steps, 250))


AT = datetime(2025, 6, 20, 9, 30)


@pytest.fixture
def db():
    return store.connect(":memory:")


def steps_reply(*days):
    """One steps reply with 300 steps at 01:00 on each of `days` (y, m, d)."""
    return [pkt(0x43, 0xF0, 1, 0)] + [steps_pkt(*day, 4, i, len(days), 300) for i, day in enumerate(days)]


def stored_steps(db):
    return [ts for (ts,) in db.execute("SELECT ts FROM samples WHERE kind='steps' ORDER BY ts")]


def test_not_future_keeps_up_to_a_day_ahead():
    rows = [(AT, 1), (AT + timedelta(days=1), 2), (AT + timedelta(days=1, minutes=1), 3)]
    assert ingest.not_future(rows, AT) == rows[:2]


def test_not_future_reads_a_night_by_its_start():
    nights = [{"start": AT - timedelta(hours=8)}, {"start": AT + timedelta(days=40)}]
    assert ingest.not_future(nights, AT, when=lambda n: n["start"]) == nights[:1]


def test_steps_dated_in_the_future_are_not_stored(db):
    packets = steps_reply((25, 6, 19), (25, 6, 20), (26, 6, 19))  # the last is a year ahead
    store.add_raw(db, AT, "steps:0", packets)
    assert ingest.ingest(db, "steps:0", packets, AT) == {"steps": 2}
    assert stored_steps(db) == ["2025-06-19T01:00", "2025-06-20T01:00"]


def test_a_reparse_drops_them_too(db):
    packets = steps_reply((25, 6, 19), (99, 1, 1))
    store.add_raw(db, AT, "steps:0", packets)
    ingest.ingest(db, "steps:0", packets, AT)
    ingest.reparse(db)
    assert stored_steps(db) == ["2025-06-19T01:00"]
    # The raw reply is kept as it came.
    assert db.execute("SELECT COUNT(*) FROM raw_packets").fetchone()[0] == len(packets)


def test_a_label_with_the_rings_time_checks_against_it_live_and_on_reparse(db):
    """Issue 191: after a zone change the ring's clock is ahead of the phone's; the label carries the ring's
    time, and the not-in-the-future check uses it, the same on a re-parse."""
    phone = datetime(2025, 6, 18, 23, 0)  # synced_at: the phone's clock, over a day before the reading
    packets = steps_reply((25, 6, 20))
    label = "steps:0@2025-06-20T09:30"
    store.add_raw(db, phone, label, packets)
    assert ingest.ingest(db, label, packets, phone) == {"steps": 1}
    assert stored_steps(db) == ["2025-06-20T01:00"]
    ingest.reparse(db)
    assert stored_steps(db) == ["2025-06-20T01:00"]
    assert ingest.ingest(db, "steps:0", packets, phone) == {"steps": 0}  # without it: a day too far ahead
