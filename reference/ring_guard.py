"""Safety rail: the single gate for every byte written to the ring.

Only the commands documented in docs/PROTOCOL.md that this project uses are
allowed. Everything else is refused, explicitly including power-off (0x08),
factory reset (0xFF) and the other destructive or unknown ids. A packet for
one of the five settings commands passes only when it is exactly a read or a
write that docs/PROTOCOL.md records: the recorded operation, a recorded on/off
value and heart-rate interval, and 00 in every other payload byte. The three
live reading commands pass only as the exact packets recorded there. Every packet, sent
or refused, is appended to logs/ring-tx.log.
"""
from datetime import datetime
from pathlib import Path

LOG = Path(__file__).resolve().parent.parent / "logs" / "ring-tx.log"

# UART command ids we use (see docs/PROTOCOL.md).
UART_ALLOWED = {
    0x01: "set time", 0x03: "battery", 0x15: "HR log", 0x16: "HR setting", 0x1E: "realtime keep-alive",
    0x2C: "SpO2 setting", 0x36: "stress setting", 0x37: "stress history", 0x38: "HRV setting",
    0x39: "HRV history", 0x3A: "temperature setting", 0x43: "activity history",
    0x69: "realtime start", 0x6A: "realtime stop",
}
# Refused with a specific reason even before the allow-list check.
UART_FORBIDDEN = {0x08: "power off", 0xFF: "factory reset", 0xC9: "unknown/firmware", 0xCA: "unknown/firmware",
                  0x7F: "unknown", 0x80: "error-flag id"}
SETTINGS = {0x16, 0x2C, 0x36, 0x38}       # op is byte 1
TEMPERATURE = 0x3A                         # byte 1 = 0x03 sub-command, op is byte 2
OP_READ = 0x01
OP_WRITE = 0x02
OP_DELETE = 0x03
# Live readings: only the packets docs/PROTOCOL.md section 8 records, every other payload byte 00.
LIVE = {
    0x69: {bytes([0x01, 0x00]), bytes([0x01, 0x01]), bytes([0x03, 0x25])},  # start heart rate (two forms), SpO2
    0x1E: {bytes([0x33, 0x00])},                                            # keep it running
    0x6A: {bytes([0x01, 0x00]), bytes([0x03, 0x00])},                       # stop heart rate, SpO2
}
HR_SETTING = 0x16                          # write: 02, (1 on / 2 off), minutes
HR_INTERVALS = range(5, 61, 5)             # minutes: 5 to 60 in steps of 5 (docs/PROTOCOL.md)

V2_ALLOWED = {
    bytes([0xBC, 0x2A, 0x01, 0x00, 0xFF, 0x00, 0xFF]),  # SpO2 history
    bytes([0xBC, 0x27, 0x01, 0x00, 0xFF, 0x00, 0xFF]),  # sleep history
    bytes([0xBC, 0x25, 0x01, 0x00, 0x3E, 0x81, 0x02]),  # temperature history
}


class Refused(Exception):
    pass


def _log(path, verdict, channel, data, why=""):
    try:
        path.parent.mkdir(parents=True, exist_ok=True)
        with path.open("a") as f:
            f.write(f"{datetime.now().isoformat(timespec='seconds')}\t{verdict}\t{channel}\t{bytes(data).hex(' ')}"
                    f"{chr(9) + why if why else ''}\n")
    except OSError:
        pass  # logging must never block a safety decision


def _verdict(channel: str, p: bytes) -> str | None:
    if channel == "v2":
        return None if p in V2_ALLOWED else "V2 request not on the allow-list"
    if channel != "uart":
        return f"unknown channel {channel!r}"
    if len(p) != 16:
        return "UART packets must be exactly 16 bytes"
    if p[15] != sum(p[:15]) & 0xFF:
        return "bad checksum"
    cmd = p[0]
    if cmd in UART_FORBIDDEN:
        return f"command 0x{cmd:02x} ({UART_FORBIDDEN[cmd]}) is forbidden"
    if cmd not in UART_ALLOWED:
        return f"command 0x{cmd:02x} is not on the allow-list"
    if cmd in SETTINGS and p[1] == OP_DELETE:
        return f"settings delete (0x{cmd:02x} 03) is forbidden"
    if cmd == TEMPERATURE and p[2] == OP_DELETE:
        return "settings delete (0x3a 03 03) is forbidden"
    if cmd in SETTINGS or cmd == TEMPERATURE:
        return _settings_verdict(cmd, p)
    if cmd in LIVE and (p[1:3] not in LIVE[cmd] or any(p[3:15])):
        return f"live reading command 0x{cmd:02x}: not one of the recorded packets"
    return None


def _settings_verdict(cmd: int, p: bytes) -> str | None:
    """A settings packet passes only as one of the exact read and write packets docs/PROTOCOL.md records."""
    op_at = 1
    if cmd == TEMPERATURE:
        if p[1] != 0x03:
            return f"temperature setting: byte 1 is 0x{p[1]:02x}, not 03"
        op_at = 2
    if p[op_at] == OP_READ:
        used = op_at + 1
    elif p[op_at] != OP_WRITE:
        return f"setting 0x{cmd:02x}: operation 0x{p[op_at]:02x} is not 01 (read) or 02 (write)"
    elif cmd == HR_SETTING:
        if p[2] not in (0x01, 0x02):
            return f"heart-rate setting write: on/off byte 0x{p[2]:02x} is not 01 (on) or 02 (off)"
        if p[3] not in HR_INTERVALS:
            return f"heart-rate setting write: interval {p[3]} is not one of 5, 10, ... 60 minutes"
        used = 4
    else:
        if p[op_at + 1] not in (0x00, 0x01):
            which = "temperature setting" if cmd == TEMPERATURE else f"setting 0x{cmd:02x}"
            return f"{which} write: on/off byte 0x{p[op_at + 1]:02x} is not 00 (off) or 01 (on)"
        used = op_at + 2
    if any(p[used:15]):  # docs/PROTOCOL.md: unused payload bytes are 00
        return f"setting 0x{cmd:02x}: a byte after the recorded packet is not 00"
    return None


def check(channel: str, data, log_path: Path | None = None) -> None:
    """Raise Refused unless `data` may be written on `channel` ("uart" or "v2")."""
    p = bytes(data)
    why = _verdict(channel, p)
    _log(log_path or LOG, "REFUSED" if why else "SENT", channel, p, why or "")
    if why:
        raise Refused(why)
