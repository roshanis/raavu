# SPDX-License-Identifier: MIT
"""Chaos loop round 4 (0.6.0), rule C12, on store.py (the reference copy of the phone's RingDatabase): ring
database files in random states are opened, and

- a file whose committed format is newer than FORMAT_VERSION is refused (NewerFormatError) and every
  committed row stays as it was (SQLite's own upkeep may run, as at any open: PR 185);
- a file of this version's format or older opens with every committed reading and is numbered;
- a file that can't be opened is never changed;
- the torn -wal and the hot journal hold the opposite number on the page a careless reader would trust.

store.connect only (the Mac has no reader beside a writer and no backup import any more): the shapes are
the phone loop's ten. Made-up readings only. CHAOS_ROUNDS and CHAOS_SEED run a longer or other loop."""
import os
import random
import struct
import shutil
import sqlite3

import pytest

import store

ROUNDS = int(os.environ.get("CHAOS_ROUNDS", "40")) * 5
SEED = int(os.environ.get("CHAOS_SEED", "20261221"))
FORMATS = [-(2**31), -7, -1, 0, 0, 1, 1, 1, 2, 2, 3, 17, 2**31 - 1]
SHAPES = ["plain", "wal_checkpointed", "wal_frames", "wal_frames_shm", "wal_stale_shm", "wal_torn_tail",
          "hot_journal", "garbage", "truncated", "empty"]


def _opposite(fmt) -> int:
    """The number on the other side of this version's: a reader that trusts the wrong page gets it wrong."""
    return store.FORMAT_VERSION if fmt > store.FORMAT_VERSION else store.FORMAT_VERSION + 1


def _be32(data, at) -> int:
    return struct.unpack(">I", data[at:at + 4])[0]


def _signed(value) -> int:
    return struct.unpack(">i", struct.pack(">I", value))[0]


def _snapshot(path) -> dict:
    """The file's bytes and its -wal's and -journal's; an empty side file counts as none."""
    out = {}
    for side in ("", "-wal", "-journal"):
        try:
            with open(f"{path}{side}", "rb") as f:
                data = f.read()
        except FileNotFoundError:
            continue
        if side == "" or data:
            out[side] = data
    return out


def _base(path, rng, count):
    """A sound file with `count` heart-rate and stress readings and one raw reply. Returns {"kind ts": value}."""
    db = store.connect(path)
    readings = {}
    for i in range(count):
        ts = f"2026-01-{1 + i // 96:02d}T{(i % 96) // 4:02d}:{15 * (i % 4):02d}"
        readings[f"hr {ts}"] = float(40 + rng.randrange(120))
        readings[f"stress {ts}"] = float(1 + rng.randrange(99))
        db.execute("INSERT INTO samples (kind, ts, value) VALUES ('hr', ?, ?)", (ts, readings[f"hr {ts}"]))
        db.execute("INSERT INTO samples (kind, ts, value) VALUES ('stress', ?, ?)", (ts, readings[f"stress {ts}"]))
    db.execute("INSERT INTO raw_packets (synced_at, label, hex, batch) VALUES ('2026-01-01T00:00', 'hr:2026-01-01', ?, 1)",
               (f"15{count % 256:02x}",))
    db.commit()
    db.close()
    return readings


def _content(db):
    """Every sample {"kind ts": value}, every raw reply row and the format. A failed query raises."""
    samples = {f"{k} {t}": v for k, t, v in db.execute("SELECT kind, ts, value FROM samples")}
    # Whole rows in order: a replay reads them by id, time and batch, so a renumbered, re-timed or doubled
    # reply counts as a change.
    raw = db.execute("SELECT id, synced_at, label, hex, batch FROM raw_packets ORDER BY id").fetchall()
    return samples, raw, db.execute("PRAGMA user_version").fetchone()[0]


def _base_raw(readings) -> list:
    """The raw reply row `_base` wrote, whole, from its stress readings' count (an empty file has none)."""
    count = sum(1 for k in readings if k.startswith("stress "))
    return [(1, "2026-01-01T00:00", "hr:2026-01-01", f"15{count % 256:02x}", 1)] if count else []


def _raw(path):
    db = sqlite3.connect(path, isolation_level=None)
    return db


def _set_format(path, fmt) -> None:
    db = _raw(path)
    try:
        db.execute(f"PRAGMA user_version = {fmt}")
    finally:
        db.close()


def _make(tmp, shape, fmt, i, rng):
    """Returns (path, committed format or None for not-a-database, committed readings)."""
    path = os.path.join(tmp, f"r{i}.db")
    n = 1 + rng.randrange(40)
    if shape == "plain":
        readings = _base(path, rng, n)
        _set_format(path, fmt)
        assert not any(os.path.exists(path + s) for s in ("-wal", "-shm", "-journal")), "plain: side files"
        return path, fmt, readings
    if shape == "wal_checkpointed":
        readings = _base(path, rng, n)
        db = _raw(path)
        db.execute("PRAGMA journal_mode = WAL")
        db.execute(f"PRAGMA user_version = {fmt}")
        db.close()
        for side in ("-wal", "-shm"):  # the file alone, every frame copied back (Apple's SQLite keeps both)
            if os.path.exists(path + side):
                assert side == "-shm" or os.path.getsize(path + side) == 0, "wal_checkpointed: frames left"
                os.remove(path + side)
        return path, fmt, readings
    if shape in ("wal_frames", "wal_frames_shm", "wal_stale_shm", "wal_torn_tail"):
        live = os.path.join(tmp, f"r{i}-live.db")
        readings = _base(live, rng, n)
        w = _raw(live)
        w.execute("PRAGMA journal_mode = WAL")
        w.execute("PRAGMA wal_autocheckpoint = 0")
        w.execute(f"PRAGMA user_version = {fmt}")
        w.execute("INSERT INTO samples (kind, ts, value) VALUES ('hr', 'wal-only', 77)")
        readings["hr wal-only"] = 77.0
        cut_at = shm_before_cut = None
        if shape == "wal_torn_tail":
            # A change to the opposite number whose commit frame is cut in half: its page 1 frame is whole.
            with open(live + "-shm", "rb") as f:  # the index as it was: a crash mid-write never reaches it
                shm_before_cut = f.read()
            committed_end = os.path.getsize(live + "-wal")
            other = _opposite(fmt)
            w.execute("BEGIN IMMEDIATE")
            w.execute(f"PRAGMA user_version = {other}")
            for k in range(50):
                w.execute("INSERT INTO samples (kind, ts, value) VALUES ('hr', ?, 1)", (f"torn-{k}" + "x" * 200,))
            w.execute("COMMIT")
            with open(live + "-wal", "rb") as f:
                wal = f.read()
            frame = 24 + _be32(wal, 8)
            assert (len(wal) - committed_end) // frame >= 2, "wal_torn_tail: the change is one frame"
            assert _be32(wal, committed_end) == 1, "wal_torn_tail: the change's first frame is not page 1"
            assert _signed(_be32(wal, committed_end + 24 + 60)) == other, "wal_torn_tail: page 1 lacks the other number"
            cut_at = len(wal) - frame // 2
        sides = ["-wal", "-shm"] if shape in ("wal_frames_shm", "wal_torn_tail") else ["-wal"]
        shutil.copyfile(live, path)
        for s in sides:
            shutil.copyfile(live + s, path + s)
            assert os.path.exists(path + s), f"{shape}: {s} was not copied"
        w.close()
        if cut_at is not None:
            with open(path + "-wal", "r+b") as f:
                f.truncate(cut_at)
            with open(path + "-shm", "wb") as f:
                f.write(shm_before_cut)
            assert (os.path.getsize(path + "-wal") - 32) % frame, "wal_torn_tail: the -wal ends on a frame boundary"
        if shape == "wal_stale_shm":
            with open(path + "-shm", "wb") as f:
                f.write(rng.randbytes(32768))
        return path, fmt, readings
    if shape == "hot_journal":
        # A crash mid-commit: the file's page 1 already holds the opposite number, the hot journal the
        # committed one.
        live = os.path.join(tmp, f"r{i}-live.db")
        readings = _base(live, rng, n)
        w = _raw(live)
        w.execute("PRAGMA journal_mode = DELETE")
        w.execute(f"PRAGMA user_version = {fmt}")
        w.execute("PRAGMA cache_size = 1")
        w.execute("PRAGMA cache_spill = 1")
        w.execute("BEGIN IMMEDIATE")
        other = _opposite(fmt)
        w.execute(f"PRAGMA user_version = {other}")
        for k in range(500):
            w.execute("INSERT INTO samples (kind, ts, value) VALUES ('hr', ?, 1)", (f"hot-{k}" + "x" * 200,))
        with open(live + "-journal", "rb") as f:
            journal = f.read()
        assert journal[:8] == bytes([0xd9, 0xd5, 0x05, 0xf9, 0x20, 0xa1, 0x63, 0xd7]), "the journal is not hot"
        assert _be32(journal, 8) != 0, "hot_journal: the first segment counts no records"
        sector = _be32(journal, 20)
        assert _be32(journal, sector) == 1, "hot_journal: the first record is not page 1"
        assert _signed(_be32(journal, sector + 4 + 60)) == fmt, "hot_journal: the journal's page 1 is not the committed one"
        shutil.copyfile(live, path)
        shutil.copyfile(live + "-journal", path + "-journal")
        w.execute("ROLLBACK")
        w.close()
        with open(path, "r+b") as f:
            f.seek(60)
            f.write(struct.pack(">i", other))
        with open(path, "rb") as f:
            assert _signed(_be32(f.read(64), 60)) == other, "hot_journal: the file lacks the other number"
        return path, fmt, readings
    if shape == "garbage":
        data = bytearray(rng.randbytes(512 * (1 + rng.randrange(16))))
        data[0] = 0  # never the SQLite header by chance
        with open(path, "wb") as f:
            f.write(data)
        return path, None, {}
    if shape == "truncated":
        _base(path, rng, 200 + n * 10)
        _set_format(path, fmt)
        with open(path, "rb") as f:
            data = f.read()
        pages = len(data) // 4096
        keep = 4096 * (1 + rng.randrange(max(1, pages - 1)))
        with open(path, "wb") as f:
            f.write(data[:keep])
        return path, None, {}
    with open(path, "wb"):
        pass
    return path, 0, {}  # an empty file is a new database


def _check(path, committed, readings, label) -> str:
    before = _snapshot(path)
    if committed is not None and committed > store.FORMAT_VERSION:
        with pytest.raises(store.NewerFormatError) as caught:
            store.connect(path)
        assert caught.value.found == committed, label
        # SQLite's own upkeep may run on the way, as at any open (PR 185): every committed row stays.
        db = _raw(path)
        try:
            samples, raw, fmt = _content(db)
            assert fmt == committed, f"{label}: format changed"
            assert samples == readings, f"{label}: refusing a newer file changed its readings"
            assert raw == _base_raw(readings), f"{label}: refusing a newer file changed its raw replies"
            assert db.execute("PRAGMA integrity_check").fetchone()[0] == "ok", label
        finally:
            db.close()
        return "refused newer"
    try:
        db = store.connect(path)
    except store.NewerFormatError:
        pytest.fail(f"{label}: refused as newer")
    except sqlite3.DatabaseError as e:
        assert committed is None, f"{label}: a sound file did not open: {e}"
        assert _snapshot(path) == before, f"{label}: a file that could not be opened was changed"
        return "not a database"
    try:
        if committed is None:
            db.execute("PRAGMA integrity_check").fetchone()
            db.close()
            assert _snapshot(path) == before, f"{label}: a damaged file was opened and changed"
            return "damaged, opened"
        assert store.stored_format(db) == store.FORMAT_VERSION, label
        assert db.execute("PRAGMA integrity_check").fetchone()[0] == "ok", label
        stored, raw, _ = _content(db)
        assert stored == readings, f"{label}: the committed readings are not what was saved"
        assert raw == _base_raw(readings), f"{label}: the raw replies are not what was saved"
        return "opened"
    finally:
        db.close()


def test_C12_format_chaos(tmp_path):
    rng = random.Random(SEED)
    seen = {}
    files = tmp_path / "files"
    files.mkdir()
    for i in range(ROUNDS):
        shape, fmt = rng.choice(SHAPES), rng.choice(FORMATS)
        path, committed, readings = _make(str(files), shape, fmt, i, rng)
        outcome = _check(path, committed, readings, f"round {i} seed {SEED}: {shape}, format {fmt}")
        seen[outcome] = seen.get(outcome, 0) + 1
    if ROUNDS < 100:  # a short replay of one seed may not draw every shape
        return
    for outcome in ("refused newer", "opened", "not a database"):
        assert seen.get(outcome), f"the loop never produced {outcome}: {seen}"
