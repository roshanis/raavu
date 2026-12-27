# SPDX-License-Identifier: MIT
"""Property-based tests for parsers.py.

These need the `hypothesis` package and are skipped when it is not installed.
The deterministic tests are in test_decoder_spec.py, test_decoder_contract.py and
test_decoder_hostile.py, so no deterministic check depends on this file."""
from datetime import datetime, timedelta

import pytest

pytest.importorskip("hypothesis")

from hypothesis import example, given, settings  # noqa: E402
from hypothesis import strategies as st  # noqa: E402

import parsers as p  # noqa: E402


FAST = settings(max_examples=400, deadline=None)


def uart(*data):
    body = bytes(data) + bytes(15 - len(data))
    return body + bytes([sum(body) & 0xFF])


def frame(kind, payload, n=None):
    n = len(payload) if n is None else n
    return bytes([0xBC, kind, n & 0xFF, (n >> 8) & 0xFF, 0, 0]) + payload


dts = st.datetimes(min_value=datetime(1, 1, 1), max_value=datetime(9999, 12, 31, 23, 59, 59, 999999))
days_arg = st.one_of(dts, st.dates())
pkt = st.one_of(st.binary(max_size=20), st.binary(max_size=20).map(bytearray))


def cmd_pkt(cmd):
    return st.one_of(pkt, st.binary(min_size=0, max_size=19).map(lambda b: bytes([cmd]) + b),
                     st.lists(st.integers(0, 255), max_size=14).map(lambda l: uart(cmd, *l)))


def check_rows(rows, sorted_required=True):
    assert isinstance(rows, list)
    for r in rows:
        assert isinstance(r, tuple)
        assert type(r[0]) is datetime and r[0].tzinfo is None
        assert r[0].second == 0 and r[0].microsecond == 0
    if sorted_required:
        ts = [r[0] for r in rows]
        assert ts == sorted(ts)


def gen(seq):
    return (x for x in seq)


# ------------------------------------------------------------- UART fuzz

@FAST
@given(st.lists(cmd_pkt(0x43), max_size=30))
@example([b"\x00\xf0", b"\x43\x00\x01\x01" + bytes(9)])  # 0xF0 in a reply to another command is no header
def test_steps_fuzz(pkts):
    rows = p.parse_steps(gen(pkts))
    check_rows(rows)
    for r in rows:
        assert len(r) == 4 and type(r[1]) is int and type(r[3]) is int
        has_header = any(len(pk) > 1 and pk[0] == 0x43 and pk[1] == 0xF0 for pk in pkts)
        assert (type(r[2]) is int) if has_header else (r[2] is None)
        assert r[0].minute % 15 == 0
    assert len({r[0] for r in rows}) == len(rows)
    assert p.parse_steps(pkts) == rows  # no state


@FAST
@given(st.lists(cmd_pkt(0x15), max_size=30), days_arg)
def test_hr_fuzz(pkts, day):
    rows = p.parse_hr_log(gen(pkts), day)
    check_rows(rows)
    d0 = datetime(day.year, day.month, day.day)
    for t, v in rows:
        assert type(v) is int and v not in (0, 0xFF)
        assert d0 <= t < d0 + timedelta(days=1)
    assert len({r[0] for r in rows}) == len(rows)
    assert p.parse_hr_log(list(map(bytearray, pkts)), day) == rows


@FAST
@given(st.sampled_from([(0x37, "parse_stress"), (0x39, "parse_hrv")]).flatmap(
    lambda c: st.tuples(st.just(c[1]), st.lists(cmd_pkt(c[0]), max_size=30))), days_arg)
def test_series_fuzz(args, day):
    name, pkts = args
    rows = getattr(p, name)(gen(pkts), day)
    check_rows(rows)
    d0 = datetime(day.year, day.month, day.day)
    for t, v in rows:
        assert type(v) is int and v not in (0, 0xFF)
        assert t.minute in (0, 30) and d0 <= t < d0 + timedelta(days=1)
    assert len({r[0] for r in rows}) == len(rows)


# ------------------------------------------------------------ big data

chunks = st.lists(st.one_of(st.binary(max_size=40), st.binary(max_size=40).map(bytearray),
                            st.builds(lambda k, b: frame(k, b), st.sampled_from([0x25, 0x27, 0x2A]),
                                      st.binary(max_size=60))), max_size=20)


@FAST
@given(chunks)
def test_reassemble_fuzz(cs):
    out = p.reassemble_bigdata(gen(cs))
    assert isinstance(out, list)
    for f in out:
        assert type(f) is bytes and f[0] == 0xBC and len(f) == 6 + (f[2] | f[3] << 8)
    # frames are contiguous non-overlapping substrings in order
    stream = b"".join(bytes(c) for c in cs)
    pos = 0
    for f in out:
        i = stream.find(f, pos)
        assert i >= 0
        pos = i + len(f)


@FAST
@given(st.lists(st.tuples(st.sampled_from([0x25, 0x27, 0x2A]), st.binary(max_size=80)), max_size=8),
       st.lists(st.integers(1, 30), max_size=40))
def test_reassemble_interleaved_valid(frames, cuts):
    fs = [frame(k, b) for k, b in frames]
    stream = b"".join(fs)
    parts, pos = [], 0
    for c in cuts:
        parts.append(bytearray(stream[pos:pos + c]))
        pos += c
    parts.append(stream[pos:])
    assert p.reassemble_bigdata(gen(parts)) == fs
    assert p.reassemble_bigdata(parts[:-1] + [stream[pos:][:-1]] if fs and stream[pos:] else parts) in (fs, fs[:-1])


@FAST
@given(st.binary(max_size=200), days_arg)
def test_bigdata_parsers_random(b, now):
    for fn in (p.parse_spo2, p.parse_temperature, p.parse_sleep):
        for f in (b, bytearray(b)):
            r = fn(f, now)
            assert isinstance(r, list)


@FAST
@given(st.binary(max_size=300), st.integers(0, 0xFFFF), st.booleans(), days_arg)
def test_spo2_temp_mutated(payload, n, lie, now):
    for kind, fn in ((0x2A, p.parse_spo2), (0x25, p.parse_temperature)):
        f = frame(kind, payload, n if lie else None)
        r = fn(f, now)
        check_rows(r)
        assert len({x[0] for x in r}) == len(r)
        for t, v in r:
            if kind == 0x2A:
                assert type(v) is int and t.minute == 0
            else:
                assert type(v) is float and t.minute in (0, 30) and round(v, 1) == v
        other = 0x27
        assert fn(frame(other, payload), now) == []


sleep_rec = st.tuples(st.integers(0, 255), st.integers(0, 1439), st.integers(0, 1439),
                      st.lists(st.tuples(st.integers(0, 255), st.integers(0, 255)), max_size=12))


def enc_sleep(recs):
    out = bytes([len(recs)])
    for d, s, e, stg in recs:
        body = bytes([s & 0xFF, s >> 8, e & 0xFF, e >> 8]) + b"".join(bytes(x) for x in stg)
        out += bytes([d, len(body)]) + body
    return out


@FAST
@given(st.lists(sleep_rec, max_size=6), days_arg)
def test_sleep_valid(recs, now):
    r = p.parse_sleep(frame(0x27, enc_sleep(recs)), now)
    assert isinstance(r, list)
    starts = [s["start"] for s in r]
    assert starts == sorted(starts)
    for s in r:
        assert set(s) == {"start", "end", "stages"}
        for k in ("start", "end"):
            assert type(s[k]) is datetime and s[k].second == 0 and s[k].microsecond == 0
        cur = s["start"]
        for st_, lab, m in s["stages"]:
            assert st_ == cur and type(lab) is str and type(m) is int and m > 0
            cur = cur + timedelta(minutes=m)
    if now.year > 1 and now.year < 9999:
        assert len(r) == len(recs)


@FAST
@given(st.binary(max_size=200), days_arg)
def test_sleep_random_payload(b, now):
    r = p.parse_sleep(frame(0x27, b), now)
    starts = [s["start"] for s in r]
    assert starts == sorted(starts)


# ------------------------------------------------------------ settings

@FAST
@given(st.binary(max_size=20))
def test_pref_only_valueerror(b):
    try:
        r = p.parse_pref(b)
    except ValueError:
        return
    assert r["kind"] in {"heart_rate", "spo2", "stress", "hrv", "temperature"}
    assert type(r["enabled"]) is bool


# ------------------------------------------- fuzz tests from the spec suite

packet_st = st.binary(max_size=24)
cmd_packet_st = st.builds(lambda c, rest: bytes([c]) + rest,
                          st.sampled_from([0x15, 0x37, 0x39, 0x43]), st.binary(max_size=20))
any_packets = st.lists(st.one_of(packet_st, cmd_packet_st), max_size=40)
frame_st = st.one_of(
    st.binary(max_size=400),
    st.builds(frame, st.sampled_from([0x25, 0x27, 0x2A, 0x00]), st.binary(max_size=400)),
    st.builds(lambda k, b, cut: frame(k, b)[:cut], st.sampled_from([0x25, 0x27, 0x2A]),
              st.binary(max_size=200), st.integers(0, 210)),
)


@settings(max_examples=300, deadline=None)
@given(any_packets, st.datetimes())
def test_spec_fuzz_uart(packets, day):
    for batch in (packets, [bytearray(x) for x in packets]):
        assert isinstance(p.parse_steps(iter(batch)), list)
        for fn in (p.parse_hr_log, p.parse_stress, p.parse_hrv):
            assert all(t.date() == day.date() for t, _ in fn(iter(batch), day))


@settings(max_examples=300, deadline=None)
@given(st.lists(st.binary(max_size=60), max_size=20))
def test_spec_fuzz_reassemble(chunks):
    for f in p.reassemble_bigdata(iter(chunks)):
        assert f[0] == 0xBC and len(f) == 6 + f[2] + 256 * f[3]


@settings(max_examples=400, deadline=None)
@given(frame_st, st.datetimes())
def test_spec_fuzz_bigdata(data, now):
    for fn in (p.parse_spo2, p.parse_temperature, p.parse_sleep):
        assert isinstance(fn(data, now), list)
        assert isinstance(fn(bytearray(data), now), list)


@settings(max_examples=300, deadline=None)
@given(st.one_of(st.binary(max_size=20), st.builds(lambda c, r: bytes([c]) + r,
                 st.sampled_from([0x16, 0x2C, 0x36, 0x38, 0x3A]), st.binary(max_size=16))))
def test_spec_fuzz_pref(packet):
    try:
        result = p.parse_pref(packet)
    except ValueError:
        return
    assert result["kind"] in {"heart_rate", "spo2", "stress", "hrv", "temperature"}


# --------------------------------------- fuzz tests from the contract suite

@settings(max_examples=400, deadline=None)
@given(st.lists(st.binary(max_size=20), max_size=12),
       st.datetimes(min_value=datetime(1, 1, 1), max_value=datetime(9999, 12, 31)),
       st.sampled_from([0x15, 0x37, 0x39, 0x43, 0xBC]))
def test_contract_fuzz_uart(chunks, when, cmd):
    pk = [bytes([cmd]) + c for c in chunks] + chunks
    p.parse_steps(gen(pk))
    for fn in (p.parse_hr_log, p.parse_stress, p.parse_hrv):
        for r in fn(gen(pk), when):
            assert r[0].second == 0 and r[0].microsecond == 0
    p.reassemble_bigdata(gen(pk))


@settings(max_examples=400, deadline=None)
@given(st.binary(max_size=300), st.sampled_from([0x25, 0x27, 0x2A]),
       st.datetimes(min_value=datetime(1, 1, 1), max_value=datetime(9999, 12, 31)), st.booleans())
def test_contract_fuzz_bigdata(payload, t, when, wellformed):
    f = frame(t, payload) if wellformed else bytes([0xBC, t]) + payload
    for fn in (p.parse_spo2, p.parse_temperature, p.parse_sleep):
        out = fn(f, when)
        assert isinstance(out, list)
    rows = p.parse_spo2(f, when) + p.parse_temperature(f, when)
    for r in rows:
        assert r[0].second == 0
    for s in p.parse_sleep(f, when):
        assert all(st_[0] >= s["start"] for st_ in s["stages"])
