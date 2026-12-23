"""Turn labelled raw packets into stored samples. Shared by the live sync and
`ring_sync.py --reparse`, so a parser fix can be replayed over all history.

Labels (as stored in raw_packets):
  steps:<days_ago>      0x43 replies (dates come from the packets themselves)
  hr:<YYYY-MM-DD>       0x15 replies for that day
  hrv:<YYYY-MM-DD>      0x39 replies for that day
  stress:<YYYY-MM-DD>   0x37 replies for that day
  big:<name>            big-data V2 frames/chunks; days_ago is relative to `at`,
                        the moment the reply arrived (not the sync start)
  held:<label>          immutable original, ignored by live ingest and replay.
                        Resolved bytes are appended as a separately dated batch.

An optional @ring+N or @ring-N projects the phone receipt time onto the ring clock
for both the 30-day past limit and the 24-hour future limit.
N is a positive multiple of 15 minutes up to 26 hours. A malformed suffix raises
ValueError. These rules match RingLabel.swift and keep the existing database format.

A reading or night dated more than FUTURE_LIMIT after `at` is not stored: the ring's
clock was wrong when it was taken. Nor is a reading no body can give (PLAUSIBLE, for example a
heart rate of 1 or an SpO2 of 255 %), or a night whose stages run far past its own length: the
ring's firmware sent nonsense (found by the chaos loop, docs/CHAOS.md). The raw reply is still kept
in raw_packets, so a re-parse can bring a reading back if a range is ever widened.
"""
from datetime import datetime, timedelta

import parsers as P
import store

DERIVED_KINDS = ("steps", "calories", "distance", "hr", "hrv", "stress", "spo2", "temp")

# A reading dated later than FUTURE_LIMIT after, or older than PAST_LIMIT before, the reply
# arrived came from a wrong ring clock (e.g. a dead-battery reset to 2000-01-01 or corrupt offset).
FUTURE_LIMIT = timedelta(days=1)
PAST_LIMIT = timedelta(days=30)


def not_future(rows, at: datetime, when=lambda row: row[0]) -> list:
    """`rows` without the ones dated more than FUTURE_LIMIT after `at`."""
    limit = at.replace(second=0, microsecond=0) + FUTURE_LIMIT
    return [r for r in rows if when(r) <= limit]


def slot_end(row) -> datetime:
    """When an activity slot ends: it counts 15 minutes, as a night counts until it ends."""
    return row[0] + timedelta(minutes=15)


def partition_clock_window(
    rows, at: datetime, past_end=lambda row: row[0], future_start=lambda row: row[0]
) -> tuple[list, list]:
    """Split `rows` into `(kept, stale)` against `[at - PAST_LIMIT, at + FUTURE_LIMIT]`:
    rows with `past_end(row) < at - PAST_LIMIT` go to `stale` (`past_samples` / `past_sleep`),
    rows with `past_end(row) >= at - PAST_LIMIT` and `future_start(row) <= at + FUTURE_LIMIT` go to `kept`,
    and future rows are dropped."""
    at = at.replace(second=0, microsecond=0)  # the database keeps arrival times to the minute
    low = at - PAST_LIMIT
    high = at + FUTURE_LIMIT
    kept, stale = [], []
    for r in rows:
        if past_end(r) < low:
            stale.append(r)
        elif future_start(r) <= high:
            kept.append(r)
    return kept, stale


def in_clock_window(rows, at: datetime, when=lambda row: row[0]) -> list:
    """`rows` within [at - PAST_LIMIT, at + FUTURE_LIMIT]."""
    return partition_clock_window(rows, at, past_end=when, future_start=when)[0]


# The lowest and highest value a body can give, per kind (inclusive). Far wider than any real
# reading, so only firmware nonsense is left out. Steps and distance are per 15-minute slot.
PLAUSIBLE = {
    "hr": (25, 230),        # bpm
    "hrv": (1, 300),        # ms
    "stress": (0, 100),
    "spo2": (50, 100),      # %
    "temp": (20.0, 42.0),   # skin, deg C
    "steps": (0, 6000),     # per 15 minutes
    "distance": (0, 10000), # metres per 15 minutes
}
# A night is left out when its stages add up to more than this, or to more than twice its length + 1 h.
MAX_NIGHT_MINUTES = 24 * 60


def plausible(kind: str, rows, value=lambda row: row[1]) -> list:
    """`rows` without the readings outside PLAUSIBLE[kind]."""
    low, high = PLAUSIBLE[kind]
    return [r for r in rows if low <= value(r) <= high]


def plausible_steps(rows) -> list:
    """Step slots whose steps and distance a body can give (the whole slot goes otherwise)."""
    return plausible("distance", plausible("steps", rows), value=lambda row: row[3])


def plausible_nights(nights) -> list:
    """Nights whose stages fit: at most MAX_NIGHT_MINUTES, and at most twice the night's own length plus an
    hour (a ring night can run a little past its end; one 17 times its length is nonsense)."""
    kept = []
    for night in nights:
        length = (night["end"] - night["start"]).total_seconds() / 60
        staged = sum(minutes for _, _, minutes in night["stages"])
        if staged <= MAX_NIGHT_MINUTES and staged <= 2 * max(length, 0) + 60:
            kept.append(night)
    return kept


def day_for(days_ago: int, at: datetime) -> datetime:
    """Midnight of the day `days_ago` before `at` (use the request time, so a sync
    that runs across midnight still dates each reply correctly)."""
    return (at - timedelta(days=days_ago)).replace(hour=0, minute=0, second=0, microsecond=0)


def _date(label: str) -> datetime:
    return datetime.fromisoformat(label.split(":", 1)[1])


# The most the ring's clock can be ahead of or behind the phone's: 26 hours (UTC-12 to UTC+14).
MAX_RING_MINUTES = 26 * 60


def split_label(label: str) -> tuple:
    """(base label, ring clock's difference from the phone's in minutes, 0 when there is no ending).
    ValueError for a malformed ending (see the module docstring)."""
    if "@" not in label:
        return label, 0
    base, ending = label.split("@", 1)
    sign, digits = ending[4:5], ending[5:]
    if (not ending.startswith("ring") or sign not in ("+", "-") or not digits or len(digits) > 4
            or not all(c in "0123456789" for c in digits)):
        raise ValueError(f"bad label ending: {label!r}")
    n = int(digits)
    if n == 0 or n > MAX_RING_MINUTES or n % 15:
        raise ValueError(f"bad label ending: {label!r}")
    return base, -n if sign == "-" else n


def ingest(db, label: str, packets, at: datetime) -> dict:
    """Parse one labelled batch and upsert it. Returns {kind: rows}."""
    # The database keeps the arrival time to the minute, so the limits are worked out from that same minute:
    # with the seconds, a row right on a limit could be judged one way now and the other way in `reparse`.
    label, ring_minutes = split_label(label)
    at = at.replace(second=0, microsecond=0) + timedelta(minutes=ring_minutes)
    kind = label.split(":", 1)[0]
    pk = [bytes(p) for p in packets]
    if kind == "steps":
        kept, stale = partition_clock_window(plausible_steps(P.parse_steps(pk)), at, past_end=slot_end)
        store.keep_past_steps(db, stale, "stale")
        return {"steps": store.upsert_steps(db, kept)}
    if kind == "hr":
        kept, stale = partition_clock_window(plausible("hr", P.parse_hr_log(pk, _date(label))), at)
        store.keep_past_series(db, "hr", stale, "stale")
        return {"hr": store.upsert_series(db, "hr", kept)}
    if kind == "hrv":
        kept, stale = partition_clock_window(plausible("hrv", P.parse_hrv(pk, _date(label))), at)
        store.keep_past_series(db, "hrv", stale, "stale")
        return {"hrv": store.upsert_series(db, "hrv", kept)}
    if kind == "stress":
        kept, stale = partition_clock_window(plausible("stress", P.parse_stress(pk, _date(label))), at)
        store.keep_past_series(db, "stress", stale, "stale")
        return {"stress": store.upsert_series(db, "stress", kept)}
    if kind == "big":
        out = {}
        for f in P.reassemble_bigdata(pk):  # route by the frame's own type byte
            if f[1] == 0x2A:
                kept, stale = partition_clock_window(plausible("spo2", P.parse_spo2(f, at)), at)
                store.keep_past_series(db, "spo2", stale, "stale")
                out["spo2"] = out.get("spo2", 0) + store.upsert_series(db, "spo2", kept)
            elif f[1] == 0x25:
                kept, stale = partition_clock_window(plausible("temp", P.parse_temperature(f, at)), at)
                store.keep_past_series(db, "temp", stale, "stale")
                out["temp"] = out.get("temp", 0) + store.upsert_series(db, "temp", kept)
            elif f[1] == 0x27:
                kept, stale = partition_clock_window(
                    plausible_nights(P.parse_sleep(f, at)),
                    at,
                    past_end=lambda night: night["end"],
                    future_start=lambda night: night["start"],
                )
                store.keep_past_sleep(db, stale, "stale")
                out["sleep_sessions"] = out.get("sleep_sessions", 0) + store.upsert_sleep(db, kept)
        return out
    return {}


def _keep_what_rebuild_removed(db, old_samples, old_nights) -> None:
    """After a re-parse: each real reading and each night from before it that is no longer stored as it
    was goes to past_samples / past_sleep as 'rebuild'."""
    for kind, ts, value in old_samples:
        db.execute("INSERT OR IGNORE INTO past_samples SELECT ?, ?, ?, 'rebuild' WHERE NOT EXISTS "
                   "(SELECT 1 FROM samples WHERE kind = ? AND ts = ? AND value IS ?)",
                   (kind, ts, value, kind, ts, value))
    for night in old_nights:
        if store.stored_night(db, night[0]) != night:
            store.keep_past_night(db, night, "rebuild")


def reparse(db) -> dict:
    """Rebuild all derived data (samples except battery, sleep) from raw_packets.
    Batches are replayed oldest first, so newer syncs win, exactly as live. As on the
    phone (RingIngestor.reparse), it reads the raw replies only while it holds the
    write lock, and deletes and replays them in the same transaction: a stop or an
    error part way leaves the stored rows as they were, and no batch can be stored in
    between and lost. Every real reading and every night it removes or changes is
    kept in past_samples and past_sleep as 'rebuild', so a re-parse never erases one."""
    totals, errors = {}, []
    store._IN_REPARSE.add(id(db))
    try:
        with db:
            if not db.in_transaction:
                db.execute("BEGIN IMMEDIATE")
            # Rows carry a batch number (since 2026-11-15); older rows fall back to contiguous
            # runs of the same (synced_at, label). Grouping by (synced_at, label) alone would merge
            # two same-minute batches, and one "no data" 0xFF reply would then wipe a good one.
            raw_batches: list[tuple[object, str, str, list[tuple[str, bytes]]]] = []
            # Rows store either raw binary BLOBs (current) or spaced hex text (legacy). Reading
            # typeof(hex) + CAST(hex AS BLOB) handles both and keeps a damaged text row as one
            # bad batch listed under errors, as on the phone, without stopping the replay.
            for synced_at, label, val_type, raw_val, batch in db.execute(
                    "SELECT synced_at, label, typeof(hex), CAST(hex AS BLOB), batch FROM raw_packets ORDER BY id"):
                key = (batch if batch is not None else ("legacy", synced_at, label), synced_at, label)
                if not raw_batches or raw_batches[-1][:3] != key:
                    raw_batches.append((*key, []))
                raw_batches[-1][3].append((val_type, raw_val))
            kinds = ','.join('?' * len(DERIVED_KINDS))
            old_samples = db.execute(f"SELECT kind, ts, value FROM samples WHERE kind IN ({kinds}) "
                                     "AND COALESCE(value, 0) <> 0", DERIVED_KINDS).fetchall()
            old_nights = [store.stored_night(db, start) for (start,) in
                          db.execute("SELECT start FROM sleep_sessions ORDER BY start").fetchall()]
            db.execute(f"DELETE FROM samples WHERE kind IN ({kinds})", DERIVED_KINDS)
            db.execute("DELETE FROM sleep_stages")
            db.execute("DELETE FROM sleep_sessions")
            for _batch, synced_at, label, raw_list in raw_batches:
                try:
                    pk = [raw if typ == "blob" else bytes.fromhex(raw.decode()) for typ, raw in raw_list]
                    for k, v in ingest(db, label, pk, datetime.fromisoformat(synced_at)).items():
                        totals[k] = totals.get(k, 0) + v
                except Exception as e:  # noqa: BLE001 - one bad batch must not stop the replay
                    # ...unless SQLite rolled the whole rebuild back (disk full, I/O error): then
                    # stop, so no later batch is written outside it and the old rows stay. A write
                    # that failed part way left nothing behind (store._reparse_call).
                    if not db.in_transaction:
                        raise
                    errors.append(f"{label}@{synced_at}: {type(e).__name__}: {e}")
            _keep_what_rebuild_removed(db, old_samples, old_nights)
    finally:
        store._IN_REPARSE.discard(id(db))
    if errors:
        totals["errors"] = errors
    return totals
