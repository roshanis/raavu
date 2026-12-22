# SPDX-License-Identifier: MIT
"""#116: a reading or night dated more than a day after the reply arrived came from a wrong ring
clock. It is not stored, but the raw reply is, so a re-parse sees the same rule. Synthetic data only."""
import json
import struct
from datetime import datetime, timedelta
from pathlib import Path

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


GOLDEN = json.loads((Path(__file__).resolve().parents[1] / "ios" / "RingKit" / "Tests" / "Golden"
                     / "ring-label-endings.json").read_text())


@pytest.mark.parametrize("case", GOLDEN["endings"], ids=lambda c: c["label"])
def test_a_label_ending_is_read_as_the_swift_side_reads_it(case):
    """Issue 191: "@ring+<minutes>" / "@ring-<minutes>", a whole number of quarter hours, not zero, at most
    26 hours; anything else after "@" is a bad label. RingIngestTests reads the same cases."""
    if case.get("bad"):
        with pytest.raises(ValueError):
            ingest.split_label(case["label"])
    else:
        base, minutes = ingest.split_label(case["label"])
        assert minutes == case["ring_minutes"]
        assert base == case["label"].split("@", 1)[0]


@pytest.mark.parametrize("case", GOLDEN["replays"], ids=lambda c: c["label"])
def test_the_24_hour_check_counts_on_the_rings_clock_live_and_on_reparse(db, case):
    """Issue 191: the label keeps how far the ring's clock was ahead of the phone's, and the not-in-the-
    future check allows 24 hours after synced_at read on the ring's clock: the last 15-minute slot at that
    edge is kept and the next one dropped, either way round. A re-parse gives the same. Same cases as
    RingIngestTests/LabelEndingGoldenTests.swift."""
    at = datetime.fromisoformat(case["synced_at"])
    packets = [bytes.fromhex(h) for h in case["packets"]]
    store.add_raw(db, at, case["label"], packets)
    assert ingest.ingest(db, case["label"], packets, at) == {"steps": len(case["steps"])}
    assert stored_steps(db) == case["steps"]
    ingest.reparse(db)
    assert stored_steps(db) == case["steps"]


def test_a_bad_ending_keeps_the_raw_reply_and_is_reported_on_reparse(db):
    packets = steps_reply((25, 6, 19))
    label = "steps:0@2025-06-20T09:30"  # the first try's ending (a time), never released
    store.add_raw(db, AT, label, packets)
    with pytest.raises(ValueError):
        ingest.ingest(db, label, packets, AT)
    errors = ingest.reparse(db)["errors"]
    assert len(errors) == 1 and "bad label ending" in errors[0]
    assert db.execute("SELECT COUNT(*) FROM raw_packets").fetchone()[0] == len(packets)

def test_a_held_reply_is_kept_raw_and_never_decoded_live_or_on_reparse(db):
    """Issue 191: the phone holds a big-data reply whose request went out on one ring date and whose last
    packet came on the next ("held:" in front of its label): ingest writes nothing for it, the raw reply is
    kept, and a re-parse neither decodes it nor reports it. The same reply under its own label decodes."""
    def crc16(data):
        crc = 0xFFFF
        for b in data:
            crc ^= b
            for _ in range(8):
                crc = (crc >> 1) ^ 0xA001 if crc & 1 else crc >> 1
        return crc

    payload = bytes([0, 0x1E]) + bytes(range(130, 178))
    frame = bytes([0xBC, 0x25]) + struct.pack("<HH", len(payload), crc16(payload)) + payload
    for label in ("held:big:temp", "held:big:temp@ring+660"):
        store.add_raw(db, AT, label, [frame])
        assert ingest.ingest(db, label, [frame], AT) == {}
    assert db.execute("SELECT COUNT(*) FROM samples WHERE kind = 'temp'").fetchone()[0] == 0
    assert "errors" not in ingest.reparse(db)
    assert db.execute("SELECT COUNT(*) FROM samples WHERE kind = 'temp'").fetchone()[0] == 0
    assert db.execute("SELECT COUNT(*) FROM raw_packets").fetchone()[0] == 2
    assert ingest.ingest(db, "big:temp", [frame], AT) == {"temp": 48}
