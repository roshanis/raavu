"""Safety rail: only known-safe packets may ever be written to the ring."""
import pytest

from ring_client import make_packet

import ring_guard as G


def pk(cmd, *sub):
    return bytes(make_packet(cmd, bytearray(sub)))


ALLOWED = [
    pk(0x01, 0x26, 0x11, 0x14, 0x19, 0x15, 0x00, 1),   # set time
    pk(0x03), pk(0x15, 0, 0, 0, 0), pk(0x37), pk(0x39, 0, 0, 0, 0), pk(0x43, 0, 0x0F, 0, 0x5F, 1),
    pk(0x16, 0x01), pk(0x16, 0x02, 0x01, 30), pk(0x2C, 0x02, 0x01), pk(0x36, 0x01), pk(0x38, 0x02, 0x00),
    pk(0x3A, 0x03, 0x01), pk(0x3A, 0x03, 0x02, 0x01),
    pk(0x69, 0x01, 0x01), pk(0x69, 0x01, 0x00), pk(0x69, 0x03, 0x25), pk(0x1E, 0x33),
    pk(0x6A, 0x01, 0x00, 0x00), pk(0x6A, 0x03, 0x00, 0x00),
]


@pytest.mark.parametrize("p", ALLOWED, ids=lambda p: p[:3].hex())
def test_allowed_uart(p):
    G.check("uart", p)


@pytest.mark.parametrize("cmd", [0x08, 0xFF, 0xC9, 0xCA, 0x7F, 0x80])
def test_dangerous_commands_refused(cmd):
    with pytest.raises(G.Refused, match=f"0x{cmd:02x}"):
        G.check("uart", pk(cmd, 0x66, 0x66))


@pytest.mark.parametrize("cmd", [0x16, 0x2C, 0x36, 0x38])
def test_settings_delete_refused(cmd):
    with pytest.raises(G.Refused, match="delete"):
        G.check("uart", pk(cmd, 0x03))


@pytest.mark.parametrize("p", [
    pk(0x69), pk(0x69, 0x0B, 0x25), pk(0x69, 0x01, 0x25), pk(0x69, 0x01, 0x02), pk(0x69, 0x03, 0x01),
    pk(0x69, 0x01, 0x00, 0x01), pk(0x1E), pk(0x1E, 0x01), pk(0x1E, 0x33, 0x01), pk(0x6A), pk(0x6A, 0x01, 0x01),
    pk(0x6A, 0x0B), pk(0x6A, 0x01, *[0] * 12, 0x01)], ids=lambda p: p[:4].hex())
def test_live_reading_commands_pass_only_as_recorded(p):
    with pytest.raises(G.Refused, match="live reading"):
        G.check("uart", p)


def test_temperature_delete_refused():
    # temperature carries a 0x03 sub-command in byte 1; its read/write/delete op is byte 2
    with pytest.raises(G.Refused, match="delete"):
        G.check("uart", pk(0x3A, 0x03, 0x03))


# ---------- settings writes: only the values docs/PROTOCOL.md records ----------
@pytest.mark.parametrize("p", [pk(0x16, 0x02, 0x01, 5), pk(0x16, 0x02, 0x02, 60), pk(0x16, 0x02, 0x02, 30),
                               pk(0x2C, 0x02, 0x00), pk(0x36, 0x02, 0x01), pk(0x38, 0x02, 0x01),
                               pk(0x3A, 0x03, 0x02, 0x00)], ids=lambda p: p[:4].hex())
def test_settings_write_with_recorded_values_allowed(p):
    G.check("uart", p)


@pytest.mark.parametrize("minutes", [0, 1, 4, 7, 13, 59, 61, 65, 120, 255])
def test_heart_rate_write_with_unrecorded_interval_refused(minutes):
    for on_off in (0x01, 0x02):
        with pytest.raises(G.Refused, match="interval"):
            G.check("uart", pk(0x16, 0x02, on_off, minutes))


@pytest.mark.parametrize("on_off", [0x00, 0x03, 0x1E, 0xFF])
def test_heart_rate_write_with_unrecorded_on_off_byte_refused(on_off):
    with pytest.raises(G.Refused, match="on/off byte"):
        G.check("uart", pk(0x16, 0x02, on_off, 30))


@pytest.mark.parametrize("cmd", [0x2C, 0x36, 0x38])
def test_on_off_write_with_unrecorded_byte_refused(cmd):
    for on_off in (0x02, 0x03, 0x1E, 0xFF):
        with pytest.raises(G.Refused, match="on/off byte"):
            G.check("uart", pk(cmd, 0x02, on_off))


def test_temperature_write_with_unrecorded_byte_refused():
    for on_off in (0x02, 0x03, 0xFF):
        with pytest.raises(G.Refused, match="on/off byte"):
            G.check("uart", pk(0x3A, 0x03, 0x02, on_off))


def test_settings_reads_are_not_refused_by_the_value_checks():
    for p in (pk(0x16, 0x01), pk(0x2C, 0x01), pk(0x36, 0x01), pk(0x38, 0x01), pk(0x3A, 0x03, 0x01)):
        G.check("uart", p)


# ---------- settings commands: only the exact packets docs/PROTOCOL.md records ----------
RECORDED = {pk(cmd, 0x01) for cmd in (0x16, 0x2C, 0x36, 0x38)} | {pk(0x3A, 0x03, 0x01)}             # reads
RECORDED |= {pk(0x16, 0x02, on_off, minutes) for on_off in (0x01, 0x02) for minutes in range(5, 61, 5)}
RECORDED |= {pk(cmd, 0x02, on_off) for cmd in (0x2C, 0x36, 0x38) for on_off in (0x00, 0x01)}
RECORDED |= {pk(0x3A, 0x03, 0x02, on_off) for on_off in (0x00, 0x01)}


def passes(p) -> bool:
    return G._verdict("uart", bytes(p)) is None


def with_byte(p, at, value) -> bytes:
    q = bytearray(p)
    q[at] = value
    q[15] = sum(q[:15]) & 0xFF
    return bytes(q)


def test_every_recorded_settings_packet_passes():
    assert len(RECORDED) == 5 + 24 + 6 + 2
    assert all(passes(p) for p in RECORDED)


@pytest.mark.parametrize("p", [
    pk(0x16, 0x00), pk(0x16, 0x04, 0x01, 30), pk(0x16, 0xFF, 0x01, 30), pk(0x2C, 0x00, 0x02), pk(0x36, 0x04),
    pk(0x38, 0x80, 0x01), pk(0x3A, 0x03, 0x00), pk(0x3A, 0x03, 0x04, 0x01), pk(0x3A, 0x03, 0xFF),
], ids=lambda p: p[:4].hex())
def test_settings_packet_with_unrecorded_operation_refused(p):
    with pytest.raises(G.Refused, match="operation"):
        G.check("uart", p)


@pytest.mark.parametrize("p", [pk(0x3A, 0x01), pk(0x3A, 0x02, 0x01), pk(0x3A, 0x02, 0x02, 0x01),
                               pk(0x3A, 0x00, 0x02, 0x01), pk(0x3A, 0xFF, 0x01)], ids=lambda p: p[:4].hex())
def test_temperature_packet_without_its_03_byte_refused(p):
    with pytest.raises(G.Refused, match="byte 1"):
        G.check("uart", p)


@pytest.mark.parametrize("p", [
    pk(0x16, 0x01, 0x01), pk(0x16, 0x01, 0x00, 30), pk(0x16, 0x02, 0x01, 30, 0x05), pk(0x2C, 0x01, 0x00, 0x1E),
    pk(0x2C, 0x02, 0x01, 0x1E), pk(0x36, 0x02, 0x00, 0x00, 0x01), pk(0x3A, 0x03, 0x01, 0x01),
    pk(0x3A, 0x03, 0x02, 0x01, 0x01), with_byte(pk(0x38, 0x01), 14, 0x01),
], ids=lambda p: p[:5].hex())
def test_settings_packet_with_a_byte_after_the_recorded_form_refused(p):
    with pytest.raises(G.Refused, match="not 00"):
        G.check("uart", p)


def test_changing_any_one_byte_of_a_recorded_settings_packet_gives_a_recorded_packet_or_a_refusal():
    for p in RECORDED:
        for at in range(1, 15):
            for value in range(256):
                q = with_byte(p, at, value)
                assert passes(q) == (q in RECORDED), q.hex(" ")


@pytest.mark.parametrize("cmd", [0x16, 0x2C, 0x36, 0x38, 0x3A])
def test_no_other_pair_of_first_payload_bytes_passes_on_a_settings_command(cmd):
    for b1 in range(256):
        for b2 in range(256):
            q = pk(cmd, b1, b2)
            assert passes(q) == (q in RECORDED), q.hex(" ")


def test_guard_and_restore_agree_on_the_heart_rate_intervals():
    import read_connected as R
    assert list(G.HR_INTERVALS) == list(R.HR_INTERVALS_OK) == list(range(5, 61, 5))


@pytest.mark.parametrize("p", [pk(0x50, 0x55, 0xAA), pk(0x04, 1), pk(0x21, 2), pk(0x0A, 2), pk(0x73, 1)])
def test_unlisted_refused(p):
    with pytest.raises(G.Refused, match="not on the allow-list"):
        G.check("uart", p)


def test_bad_length_or_checksum_refused():
    with pytest.raises(G.Refused, match="16 bytes"):
        G.check("uart", b"\x03\x00")
    bad = bytearray(pk(0x03))
    bad[15] ^= 1
    with pytest.raises(G.Refused, match="checksum"):
        G.check("uart", bytes(bad))


def test_v2_only_three_known_requests():
    for req in G.V2_ALLOWED:
        G.check("v2", req)
    with pytest.raises(G.Refused):
        G.check("v2", bytes([0xBC, 0x2C, 0x01, 0x00, 0x00, 0x00, 0x02]))  # alarm write
    with pytest.raises(G.Refused):
        G.check("v2", b"\xbc\x27")


def test_unknown_channel_refused():
    with pytest.raises(G.Refused):
        G.check("hid", pk(0x03))


def test_log_records_sent_and_refused(tmp_path):
    log = tmp_path / "tx.log"
    G.check("uart", pk(0x03), log_path=log)
    with pytest.raises(G.Refused):
        G.check("uart", pk(0xFF, 0x66, 0x66), log_path=log)
    lines = log.read_text().splitlines()
    assert lines[0].split("\t")[1:3] == ["SENT", "uart"]
    assert lines[1].split("\t")[1:3] == ["REFUSED", "uart"] and "ff 66 66" in lines[1]


def test_guard_wraps_lowest_level_write():
    import asyncio
    import read_connected as R

    class FakeBleak:
        def __init__(self):
            self.written = []

        async def write_gatt_char(self, char, data, response=None):
            self.written.append(bytes(data))

    b = FakeBleak()
    R.guard_writes(b)
    asyncio.run(b.write_gatt_char(R.UART_RX, pk(0x03)))
    with pytest.raises(G.Refused):
        asyncio.run(b.write_gatt_char(R.UART_RX, pk(0xFF, 0x66, 0x66)))
    with pytest.raises(G.Refused):
        asyncio.run(b.write_gatt_char("00002a06-0000-1000-8000-00805f9b34fb", b"\x01"))  # any other char
    assert b.written == [pk(0x03)]
