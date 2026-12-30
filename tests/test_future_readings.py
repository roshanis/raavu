# SPDX-License-Identifier: MIT
"""#116 & #136: readings or nights dated more than 1 day after the reply arrived are dropped, and
readings or nights ending more than 30 days before the reply arrived are quarantined into
past_samples / past_sleep while raw_packets keeps every reply verbatim. Synthetic data only."""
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


def v2_frame(frame_type: int, payload: bytes) -> bytes:
    crc = 0xFFFF
    for b in payload:
        crc ^= b
        for _ in range(8):
            crc = ((crc >> 1) ^ 0xA001) if (crc & 1) else (crc >> 1)
    return bytes([0xBC, frame_type]) + struct.pack("<HH", len(payload), crc) + payload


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


def zero_slot(packet):
    """The same slot with 0 steps, 0 calories and 0 metres; a header stays as it is."""
    return packet if packet[1] == 0xF0 else pkt(*packet[:7])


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


@pytest.mark.parametrize("case", GOLDEN["past_replays"], ids=lambda c: c["label"])
def test_thirty_day_limit_on_the_ring_clock_live_and_on_replay(db, case):
    # Seconds exist only at live ingest. Check whole nights by end and steps by slot start.
    at = datetime.fromisoformat(case["synced_at"]).replace(second=59, microsecond=999999)
    packets = [bytes.fromhex(h) for h in case["packets"]]
    label = case["label"]
    store.add_raw(db, at, label, packets)
    ingest.ingest(db, label, packets, at)
    for replay in (False, True):
        if replay:
            ingest.reparse(db)
        for samples, nights, expected in (("samples", "sleep_sessions", "kept"), ("past_samples", "past_sleep", "past")):
            rows = db.execute(f"SELECT ts FROM {samples} WHERE kind='steps' UNION ALL SELECT end FROM {nights}").fetchall()
            assert [row[0] for row in rows] == case[expected]
            if label.startswith("held:"):
                assert db.execute(f"SELECT COUNT(*) FROM {samples}").fetchone() == (0,)
        assert db.execute("SELECT COUNT(*) FROM raw_packets").fetchone() == (len(packets),)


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


def test_the_clock_window_uses_the_thirty_day_past_limit():
    assert ingest.PAST_LIMIT == timedelta(days=30)
    rows = [
        (AT - ingest.PAST_LIMIT - timedelta(minutes=1), 1),
        (AT - ingest.PAST_LIMIT, 2),
        (AT, 3),
        (AT + ingest.FUTURE_LIMIT, 4),
        (AT + ingest.FUTURE_LIMIT + timedelta(minutes=1), 5),
    ]
    assert ingest.partition_clock_window(rows, AT) == (rows[1:4], rows[:1])


def test_delayed_sync_after_ten_days_keeps_steps_and_overnight_sleep(db):
    # 10 days before AT (2025-06-10) and today (2025-06-20).
    packets = steps_reply((25, 6, 10), (25, 6, 20))
    store.add_raw(db, AT, "steps:0", packets)
    assert ingest.ingest(db, "steps:0", packets, AT) == {"steps": 2}
    assert stored_steps(db) == ["2025-06-10T01:00", "2025-06-20T01:00"]

    # Overnight V2 sleep 10 days ago crossing midnight (2025-06-09T23:30 -> 2025-06-10T07:30).
    sleep_frame = v2_frame(0x27, bytes([1, 10, 8, 0x82, 0x05, 0xC2, 0x01, 2, 240, 3, 240]))
    store.add_raw(db, AT, "big:sleep", [sleep_frame])
    assert ingest.ingest(db, "big:sleep", [sleep_frame], AT) == {"sleep_sessions": 1}
    assert db.execute("SELECT start, end FROM sleep_sessions").fetchall() == [
        ("2025-06-09T23:30", "2025-06-10T07:30")
    ]
    assert db.execute("SELECT COUNT(*) FROM past_samples").fetchone()[0] == 0
    assert db.execute("SELECT COUNT(*) FROM past_sleep").fetchone()[0] == 0


def test_overnight_sleep_crossing_thirty_day_cutoff_stays_whole_when_end_is_in_window(db):
    # AT is 2025-06-20T09:30, so AT - 30d is 2025-05-21T09:30.
    # Session 1 (days_ago=30): 2025-05-20T23:30 -> 2025-05-21T10:00 (start < cutoff, end >= cutoff -> kept).
    crossing = v2_frame(0x27, bytes([1, 30, 10, 0x82, 0x05, 0x58, 0x02, 2, 250, 3, 250, 2, 130]))
    store.add_raw(db, AT, "big:sleep", [crossing])
    assert ingest.ingest(db, "big:sleep", [crossing], AT) == {"sleep_sessions": 1}
    assert db.execute("SELECT start, end FROM sleep_sessions").fetchall() == [
        ("2025-05-20T23:30", "2025-05-21T10:00")
    ]
    assert db.execute("SELECT COUNT(*) FROM past_sleep").fetchone()[0] == 0

    # Session 2 (days_ago=31): 2025-05-19T23:30 -> 2025-05-20T07:30 (end < cutoff -> quarantined in past_sleep).
    older = v2_frame(0x27, bytes([1, 31, 8, 0x82, 0x05, 0xC2, 0x01, 2, 240, 3, 240]))
    store.add_raw(db, AT, "big:sleep", [older])
    assert ingest.ingest(db, "big:sleep", [older], AT) == {"sleep_sessions": 0}
    assert db.execute("SELECT start, end FROM sleep_sessions").fetchall() == [
        ("2025-05-20T23:30", "2025-05-21T10:00")
    ]
    assert db.execute("SELECT start, end, why FROM past_sleep").fetchall() == [
        ("2025-05-19T23:30", "2025-05-20T07:30", "stale")
    ]


def test_dead_battery_year_2000_and_255_day_stale_readings_quarantine_and_survive_reparse(db):
    steps = steps_reply((0, 1, 1), (25, 6, 19), (25, 6, 20))
    store.add_raw(db, AT, "steps:0", steps)
    assert ingest.ingest(db, "steps:0", steps, AT) == {"steps": 2}
    assert stored_steps(db) == ["2025-06-19T01:00", "2025-06-20T01:00"]

    spo2_payload = bytes([0xFF, 98, 98]) + bytes(46)
    spo2_frame = v2_frame(0x2A, spo2_payload)
    store.add_raw(db, AT, "big:spo2", [spo2_frame])
    assert ingest.ingest(db, "big:spo2", [spo2_frame], AT) == {"spo2": 0}
    assert db.execute("SELECT COUNT(*) FROM samples WHERE kind='spo2'").fetchone()[0] == 0

    stale_sleep = v2_frame(0x27, bytes([1, 0xFF, 8, 0x82, 0x05, 0xC2, 0x01, 2, 240, 3, 240]))
    store.add_raw(db, AT, "big:sleep", [stale_sleep])
    assert ingest.ingest(db, "big:sleep", [stale_sleep], AT) == {"sleep_sessions": 0}
    assert db.execute("SELECT COUNT(*) FROM sleep_sessions").fetchone()[0] == 0

    expected_past_samples = [
        ("calories", "2000-01-01T01:00", 7.0, "stale"),
        ("distance", "2000-01-01T01:00", 250.0, "stale"),
        ("spo2", "2024-10-08T00:00", 98.0, "stale"),
        ("steps", "2000-01-01T01:00", 300.0, "stale"),
    ]
    expected_past_sleep = [("2024-10-07T23:30", "2024-10-08T07:30", "stale")]
    assert (
        db.execute("SELECT kind, ts, value, why FROM past_samples ORDER BY kind, ts").fetchall()
        == expected_past_samples
    )
    assert (
        db.execute("SELECT start, end, why FROM past_sleep ORDER BY start").fetchall()
        == expected_past_sleep
    )
    expected_raw_count = len(steps) + 2
    assert db.execute("SELECT COUNT(*) FROM raw_packets").fetchone()[0] == expected_raw_count

    ingest.reparse(db)
    assert stored_steps(db) == ["2025-06-19T01:00", "2025-06-20T01:00"]
    assert db.execute("SELECT COUNT(*) FROM sleep_sessions").fetchone()[0] == 0
    assert (
        db.execute("SELECT kind, ts, value, why FROM past_samples ORDER BY kind, ts").fetchall()
        == expected_past_samples
    )
    assert (
        db.execute("SELECT start, end, why FROM past_sleep ORDER BY start").fetchall()
        == expected_past_sleep
    )
    assert db.execute("SELECT COUNT(*) FROM raw_packets").fetchone()[0] == expected_raw_count


def _dump(db) -> dict:
    return {table: db.execute(f"SELECT * FROM {table} ORDER BY 1, 2, 3").fetchall()
            for table in ("samples", "past_samples", "sleep_sessions", "past_sleep")}


@pytest.mark.parametrize("seconds", [0, 1, 30, 59])
def test_the_live_sync_and_a_reparse_agree_right_on_the_past_limit(db, seconds):
    """The database keeps the arrival time to the minute; the live sync has seconds too. A slot or a night
    that ends exactly 30 days before the arrival minute is kept by both, one that ends earlier by neither."""
    at = datetime(2025, 6, 20, 1, 15, seconds, 500)
    packets = steps_reply((25, 5, 20), (25, 5, 21), (25, 6, 20))   # the second ends at the limit: 21 May 01:15
    store.add_raw(db, at, "steps:0", packets)
    assert ingest.ingest(db, "steps:0", packets, at) == {"steps": 2}
    assert stored_steps(db) == ["2025-05-21T01:00", "2025-06-20T01:00"]

    evening = datetime(2025, 6, 20, 7, 30, seconds, 500)
    night = v2_frame(0x27, bytes([1, 30, 8, 0x82, 0x05, 0xC2, 0x01, 2, 240, 3, 240]))  # ends 21 May 07:30
    store.add_raw(db, evening, "big:sleep", [night])
    assert ingest.ingest(db, "big:sleep", [night], evening) == {"sleep_sessions": 1}

    live = _dump(db)
    assert [row for row in live["past_samples"] if row[0] == "steps"] == [("steps", "2025-05-20T01:00", 300.0, "stale")]
    assert live["past_sleep"] == []
    ingest.reparse(db)
    assert _dump(db) == live


@pytest.mark.parametrize("minute, kept", [(1, True), (14, True), (15, True), (16, False)])
def test_a_slot_is_too_old_only_once_its_end_is(db, minute, kept):
    """21 May 01:00 to 01:15, against 30 days before 20 June 01:`minute`."""
    at = datetime(2025, 6, 20, 1, minute)
    packets = steps_reply((25, 5, 21))
    store.add_raw(db, at, "steps:0", packets)
    ingest.ingest(db, "steps:0", packets, at)
    live = _dump(db)
    assert stored_steps(db) == (["2025-05-21T01:00"] if kept else [])
    assert bool(live["past_samples"]) is not kept
    ingest.reparse(db)
    assert _dump(db) == live


@pytest.mark.parametrize("minutes_ahead, kept", [(1440, True), (1441, False)])
def test_a_slot_that_starts_too_far_ahead_is_dropped_by_its_start(db, minutes_ahead, kept):
    at = datetime(2025, 6, 20, 1, 0) - timedelta(minutes=minutes_ahead)
    assert ingest.ingest(db, "steps:0", steps_reply((25, 6, 20)), at) == {"steps": int(kept)}
    assert stored_steps(db) == (["2025-06-20T01:00"] if kept else [])
    assert db.execute("SELECT COUNT(*) FROM past_samples").fetchone()[0] == 0


@pytest.mark.parametrize("header, kinds", [(True, ["calories", "distance", "steps"]), (False, ["distance", "steps"])])
def test_a_stale_slot_with_no_steps_is_set_aside_too(db, header, kinds):
    """0 steps is a reading. Calories are missing, not zero, when the reply's header did not come."""
    packets = [zero_slot(p) for p in steps_reply((0, 1, 1))]
    if not header:
        packets = packets[1:]
    store.add_raw(db, AT, "steps:0", packets)
    assert ingest.ingest(db, "steps:0", packets, AT) == {"steps": 0}
    expected = [(kind, "2000-01-01T01:00", 0.0, "stale") for kind in kinds]
    assert db.execute("SELECT kind, ts, value, why FROM past_samples ORDER BY kind").fetchall() == expected
    ingest.reparse(db)
    assert db.execute("SELECT kind, ts, value, why FROM past_samples ORDER BY kind").fetchall() == expected
    assert stored_steps(db) == []


def test_the_window_helpers_count_in_minutes_too():
    at = datetime(2025, 6, 20, 1, 0, 59)
    edge = [(at.replace(second=0) - ingest.PAST_LIMIT, 1), (at.replace(second=0) + ingest.FUTURE_LIMIT, 2)]
    assert ingest.partition_clock_window(edge, at) == (edge, [])
    assert ingest.not_future([(edge[1][0] + timedelta(seconds=30), 3)], at) == []
