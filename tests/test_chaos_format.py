# SPDX-License-Identifier: MIT
"""Chaos loop round 4 (0.6.0), rule C12, on store.py (the reference copy of the phone's RingDatabase): ring
database files in random states are opened, and

- a file whose committed format is newer than FORMAT_VERSION is refused (NewerFormatError) and its bytes,
  its -wal's and its -journal's do not change;
- a file of this version's format or older opens with every committed reading and is numbered;
- a file that can't be opened is never changed.

Finding 5: when the private copy that reads the format of a file needing recovery can't be made (the
temporary folder is full or missing), the read/write open recovered the original, a newer file included,
and only then refused it. Made-up readings only. CHAOS_ROUNDS and CHAOS_SEED run a longer or other loop."""
import os
import random
import shutil
import sqlite3
import tempfile

import pytest

import store

ROUNDS = int(os.environ.get("CHAOS_ROUNDS", "40")) * 5
SEED = int(os.environ.get("CHAOS_SEED", "20261221"))
FORMATS = [-(2**31), -7, -1, 0, 0, 1, 1, 1, 2, 2, 3, 17, 2**31 - 1]
SHAPES = ["plain", "wal_frames", "wal_frames_shm", "hot_journal", "garbage", "truncated", "empty"]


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
    db = store.connect(path)
    readings = {}
    for i in range(count):
        ts = f"2026-01-{1 + i // 96:02d}T{(i % 96) // 4:02d}:{15 * (i % 4):02d}"
        readings[ts] = float(40 + rng.randrange(120))
        db.execute("INSERT INTO samples (kind, ts, value) VALUES ('hr', ?, ?)", (ts, readings[ts]))
    db.commit()
    db.close()
    return readings


def _raw(path):
    db = sqlite3.connect(path, isolation_level=None)
    return db


def _make(tmp, shape, fmt, i, rng):
    """Returns (path, committed format or None for not-a-database, committed readings)."""
    path = os.path.join(tmp, f"r{i}.db")
    n = 1 + rng.randrange(40)
    if shape == "plain":
        readings = _base(path, rng, n)
        _raw(path).execute(f"PRAGMA user_version = {fmt}")
        return path, fmt, readings
    if shape in ("wal_frames", "wal_frames_shm"):
        live = os.path.join(tmp, f"r{i}-live.db")
        readings = _base(live, rng, n)
        w = _raw(live)
        w.execute("PRAGMA journal_mode = WAL")
        w.execute("PRAGMA wal_autocheckpoint = 0")
        w.execute(f"PRAGMA user_version = {fmt}")
        w.execute("INSERT INTO samples (kind, ts, value) VALUES ('hr', 'wal-only', 77)")
        readings["wal-only"] = 77.0
        sides = ["-wal", "-shm"] if shape == "wal_frames_shm" else ["-wal"]
        shutil.copyfile(live, path)
        for s in sides:
            shutil.copyfile(live + s, path + s)
        w.close()
        return path, fmt, readings
    if shape == "hot_journal":
        live = os.path.join(tmp, f"r{i}-live.db")
        readings = _base(live, rng, n)
        w = _raw(live)
        w.execute("PRAGMA journal_mode = DELETE")
        w.execute(f"PRAGMA user_version = {fmt}")
        w.execute("PRAGMA cache_size = 1")
        w.execute("BEGIN IMMEDIATE")
        w.execute(f"PRAGMA user_version = {rng.choice(FORMATS)}")
        for k in range(3000):
            w.execute("INSERT INTO samples (kind, ts, value) VALUES ('hr', ?, 1)", (f"hot-{k}",))
        assert os.path.exists(live + "-journal")
        shutil.copyfile(live, path)
        shutil.copyfile(live + "-journal", path + "-journal")
        w.execute("ROLLBACK")
        w.close()
        return path, fmt, readings
    if shape == "garbage":
        data = bytearray(rng.randbytes(512 * (1 + rng.randrange(16))))
        data[0] = 0  # never the SQLite header by chance
        with open(path, "wb") as f:
            f.write(data)
        return path, None, {}
    if shape == "truncated":
        _base(path, rng, 200 + n * 10)
        _raw(path).execute(f"PRAGMA user_version = {fmt}")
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
        assert _snapshot(path) == before, f"{label}: refusing a newer file changed it"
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
            if db.execute("PRAGMA integrity_check").fetchone()[0] != "ok":
                assert _snapshot(path) == before, f"{label}: a damaged file was opened and written to"
            return "damaged, opened"
        assert store.stored_format(db) == store.FORMAT_VERSION, label
        assert db.execute("PRAGMA integrity_check").fetchone()[0] == "ok", label
        stored = dict(db.execute("SELECT ts, value FROM samples WHERE kind = 'hr'"))
        assert stored == readings, f"{label}: the committed readings are not what was saved"
        return "opened"
    finally:
        db.close()


def test_C12_format_chaos(tmp_path):
    rng = random.Random(SEED)
    seen = {}
    leftovers = {n for n in os.listdir(tempfile.gettempdir()) if n.startswith("ring-format-probe-")}
    for i in range(ROUNDS):
        shape, fmt = rng.choice(SHAPES), rng.choice(FORMATS)
        path, committed, readings = _make(str(tmp_path), shape, fmt, i, rng)
        outcome = _check(path, committed, readings, f"round {i} seed {SEED}: {shape}, format {fmt}")
        seen[outcome] = seen.get(outcome, 0) + 1
    assert {n for n in os.listdir(tempfile.gettempdir()) if n.startswith("ring-format-probe-")} == leftovers
    for outcome in ("refused newer", "opened", "not a database"):
        assert seen.get(outcome), f"the loop never produced {outcome}: {seen}"


@pytest.mark.parametrize("fmt", [store.FORMAT_VERSION + 1, store.FORMAT_VERSION])
def test_finding5_no_room_for_the_private_copy_changes_nothing(tmp_path, monkeypatch, fmt):
    """Finding 5: a file that needs recovery, and no private copy can be made. The open stops before the
    read/write connection (which would recover the original) and changes nothing; once there is room
    again, a file of this version's format opens with every reading."""
    rng = random.Random(SEED)
    path, committed, readings = _make(str(tmp_path), "hot_journal", fmt, 0, rng)
    before = _snapshot(path)
    blocker = tmp_path / "not-a-folder"
    blocker.write_bytes(b"x")
    monkeypatch.setattr(tempfile, "tempdir", str(blocker / "inner"))
    # Refused before anything is opened for writing. (store.py raises the temporary folder's own OSError
    # here, when the folder itself can't be made, and FormatUnknownError when the copy can't be.)
    with pytest.raises((store.FormatUnknownError, OSError)):
        store.connect(path)
    assert _snapshot(path) == before
    monkeypatch.undo()
    if fmt > store.FORMAT_VERSION:
        with pytest.raises(store.NewerFormatError):
            store.connect(path)
        assert _snapshot(path) == before
    else:
        db = store.connect(path)
        assert dict(db.execute("SELECT ts, value FROM samples WHERE kind = 'hr'")) == readings
        db.close()
