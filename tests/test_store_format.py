# SPDX-License-Identifier: MIT
"""The database format number (PRAGMA user_version) in store.py, the reference copy of the phone's
RingSchema.formatVersion: a new or older file is brought to the current format, and a file from a newer
version is refused with nothing changed. Made-up readings only."""
import re
import sqlite3
from datetime import datetime
from pathlib import Path

import pytest

import store

ROOT = Path(__file__).resolve().parents[1]


def _format(path) -> int:
    db = sqlite3.connect(path)
    try:
        return db.execute("PRAGMA user_version").fetchone()[0]
    finally:
        db.close()


def _set_format(path, value: int) -> None:
    db = sqlite3.connect(path)
    db.execute(f"PRAGMA user_version = {value}")
    db.commit()
    db.close()


def test_the_format_is_one_on_both_sides():
    assert store.FORMAT_VERSION == 1
    swift = (ROOT / "ios" / "RingKit" / "Sources" / "RingStore" / "Schema.swift").read_text(encoding="utf-8")
    assert re.search(r"public static let formatVersion = (\d+)", swift).group(1) == str(store.FORMAT_VERSION)


def test_a_new_database_is_numbered(tmp_path):
    db = store.connect(tmp_path / "new.db")
    assert store.stored_format(db) == store.FORMAT_VERSION
    db.close()
    assert _format(tmp_path / "new.db") == store.FORMAT_VERSION


def test_an_unnumbered_file_is_numbered_and_keeps_its_readings(tmp_path):
    path = tmp_path / "old.db"
    db = store.connect(path)
    store.upsert_series(db, "hr", [(datetime(2026, 1, 1, 0, 0), 60.0)])
    db.close()
    _set_format(path, 0)
    db = store.connect(path)
    assert store.stored_format(db) == store.FORMAT_VERSION
    assert db.execute("SELECT value FROM samples WHERE kind = 'hr'").fetchone()[0] == 60.0
    db.close()


def test_the_oldest_table_shapes_are_migrated_and_numbered(tmp_path):
    path = tmp_path / "oldest.db"
    raw = sqlite3.connect(path)
    raw.executescript("""
        CREATE TABLE samples (kind TEXT, ts TEXT, value REAL, PRIMARY KEY (kind, ts));
        CREATE TABLE sleep_stages (session TEXT, ts TEXT, stage TEXT, minutes INTEGER);
        CREATE TABLE sync_runs (synced_at TEXT PRIMARY KEY, battery INTEGER, notes TEXT);
        INSERT INTO samples VALUES ('hr', '2026-01-01T00:00', 61);
    """)
    raw.close()
    db = store.connect(path)
    assert store.stored_format(db) == store.FORMAT_VERSION
    assert db.execute("SELECT value FROM samples").fetchone()[0] == 61
    db.close()


def test_a_file_from_a_newer_version_is_refused_and_left_as_it_is(tmp_path):
    path = tmp_path / "newer.db"
    store.connect(path).close()
    _set_format(path, store.FORMAT_VERSION + 1)
    before = path.read_bytes()
    with pytest.raises(store.NewerFormatError) as caught:
        store.connect(path)
    assert caught.value.found == store.FORMAT_VERSION + 1
    assert "nothing was changed" in str(caught.value)
    assert isinstance(caught.value, sqlite3.DatabaseError)
    assert path.read_bytes() == before


def test_a_newer_version_that_gets_the_lock_first_is_never_numbered_down(tmp_path):
    """Codex's race: B opens a format-0 file while A holds the write lock and moves it to format 2. B waits
    for the lock, then sees 2 and refuses; the file stays at 2."""
    import threading

    path = tmp_path / "race.db"
    store.connect(path).close()
    _set_format(path, 0)
    a = sqlite3.connect(path, isolation_level=None)
    a.execute("BEGIN IMMEDIATE")
    a.execute(f"PRAGMA user_version = {store.FORMAT_VERSION + 1}")
    result = {}

    def open_b():
        try:
            store.connect(path).close()
            result["b"] = "opened"
        except store.NewerFormatError as e:
            result["b"] = e.found

    b = threading.Thread(target=open_b)
    b.start()
    b.join(0.5)  # B is now waiting for A's lock (its read-only look still saw format 0)
    assert b.is_alive()
    a.execute("COMMIT")
    a.close()
    b.join(10)
    assert result["b"] == store.FORMAT_VERSION + 1
    assert _format(path) == store.FORMAT_VERSION + 1


def test_a_failed_upgrade_leaves_the_file_as_it_was(tmp_path, monkeypatch):
    """Every migration and the number are one transaction: a failure late in it undoes the earlier steps
    (here the raw_packets.batch column)."""
    path = tmp_path / "half.db"
    raw = sqlite3.connect(path)
    raw.executescript("""
        CREATE TABLE raw_packets (ts TEXT, label TEXT, hex TEXT);
        CREATE TABLE samples (kind TEXT, ts TEXT, value REAL, PRIMARY KEY (kind, ts)) WITHOUT ROWID;
    """)
    raw.close()
    monkeypatch.setattr(store, "INDEXES", "CREATE INDEX broken ON no_such_table (x);")
    with pytest.raises(sqlite3.OperationalError):
        store.connect(path)
    db = sqlite3.connect(path)
    assert "batch" not in [r[1] for r in db.execute("PRAGMA table_info(raw_packets)")]
    assert db.execute("SELECT COUNT(*) FROM sqlite_master WHERE name = 'sync_runs'").fetchone()[0] == 0
    assert db.execute("PRAGMA user_version").fetchone()[0] == 0
    db.close()


def test_a_newer_file_with_committed_wal_frames_is_refused_without_touching_either_file(tmp_path):
    """Codex's case: a newer version committed its format number and a row to the -wal file and stopped
    before a checkpoint. Refusing must not checkpoint, truncate or remove the -wal file."""
    import shutil

    live = tmp_path / "live"
    live.mkdir()
    path = live / "ring.db"
    store.connect(path).close()
    writer = sqlite3.connect(path, isolation_level=None)
    writer.execute("PRAGMA journal_mode=WAL")
    writer.execute("PRAGMA wal_autocheckpoint=0")
    writer.execute("BEGIN IMMEDIATE")
    writer.execute(f"PRAGMA user_version = {store.FORMAT_VERSION + 1}")
    writer.execute("INSERT INTO samples (kind, ts, value) VALUES ('hr', '2026-01-01T00:00', 60)")
    writer.execute("COMMIT")
    copy = tmp_path / "copy"
    copy.mkdir()
    for name in ("ring.db", "ring.db-wal"):  # as if the writer had been stopped here
        shutil.copy(live / name, copy / name)
    writer.close()
    main_before = (copy / "ring.db").read_bytes()
    wal_before = (copy / "ring.db-wal").read_bytes()
    assert len(wal_before) > 0
    with pytest.raises(store.NewerFormatError):
        store.connect(copy / "ring.db")
    assert (copy / "ring.db").read_bytes() == main_before
    assert (copy / "ring.db-wal").read_bytes() == wal_before


def test_a_cleanly_closed_wal_file_opens(tmp_path):
    """A WAL-mode file with no -wal or -shm beside it (closed cleanly, or copied after a checkpoint)."""
    path = tmp_path / "ring.db"
    db = store.connect(path)
    db.execute("PRAGMA journal_mode=WAL")
    db.close()
    for side in ("ring.db-wal", "ring.db-shm"):
        assert not (tmp_path / side).exists()
    store.connect(path).close()


def test_a_read_only_look_that_fails_falls_back_to_the_locked_check(tmp_path, monkeypatch):
    """Apple's SQLite can fail to read a WAL file read-only (it can't make the -shm file): the open goes on,
    and the check inside the locked read/write open still refuses a newer file."""
    path = tmp_path / "ring.db"
    store.connect(path).close()
    real = store._check_format
    calls = []

    def flaky(db):
        calls.append(1)
        if len(calls) == 1:
            raise sqlite3.OperationalError("unable to open database file")
        return real(db)

    monkeypatch.setattr(store, "_check_format", flaky)
    store.connect(path).close()
    assert len(calls) == 3   # the failed look, the private copy, then the locked check
    raw = sqlite3.connect(path)
    raw.execute(f"PRAGMA user_version = {store.FORMAT_VERSION + 1}")
    raw.commit()
    raw.close()
    calls.clear()
    with pytest.raises(store.NewerFormatError):
        store.connect(path)


def _hot_journal_copy(tmp_path, fmt):
    """A DELETE-mode file whose writer stopped mid-transaction after dirty pages spilled to the main file:
    the copy has a hot rollback journal, so its first read needs recovery. Committed state: format `fmt`
    and one reading."""
    import shutil

    live = tmp_path / f"live{fmt}"
    live.mkdir()
    path = live / "ring.db"
    store.connect(path).close()
    w = sqlite3.connect(path, isolation_level=None)
    w.execute("PRAGMA journal_mode=DELETE")
    w.execute(f"PRAGMA user_version = {fmt}")
    w.execute("INSERT INTO samples (kind, ts, value) VALUES ('hr', '2026-01-01T00:00', 60)")
    # Many small rows never spilled on Apple's SQLite: larger rows and cache_spill force dirty pages into
    # the main file before the commit.
    w.execute("PRAGMA cache_size = 1")
    w.execute("PRAGMA cache_spill = 1")
    w.execute("BEGIN IMMEDIATE")
    for i in range(500):
        w.execute("INSERT INTO samples (kind, ts, value) VALUES ('hr', ?, 61)", (f"2026-02-01T{i:05d}" + "x" * 200,))
    copy = tmp_path / f"copy{fmt}"
    copy.mkdir()
    # A hot journal starts with SQLite's journal header; a journal of zeros is not hot.
    assert (live / "ring.db-journal").read_bytes()[:8] == bytes.fromhex("d9d505f920a163d7"), "the journal is not hot"
    for name in ("ring.db", "ring.db-journal"):  # as if the writer had been stopped here
        shutil.copy(live / name, copy / name)
    w.execute("ROLLBACK")
    w.close()
    return copy / "ring.db"


def test_a_file_that_needs_recovery_still_opens(tmp_path):
    """Codex's case: the read-only look can't read a file with a hot journal. The original is recovered by
    the read/write open as SQLite always does, and the committed reading is there."""
    path = _hot_journal_copy(tmp_path, store.FORMAT_VERSION)
    db = store.connect(path)
    try:
        assert db.execute("SELECT COUNT(*) FROM samples").fetchone()[0] == 1
        assert db.execute("PRAGMA integrity_check").fetchone()[0] == "ok"
    finally:
        db.close()


def test_a_newer_file_that_needs_recovery_is_refused_untouched(tmp_path):
    """The format is read from a recovered private copy, so a newer file's journal is never played back
    into the original by this version."""
    path = _hot_journal_copy(tmp_path, store.FORMAT_VERSION + 1)
    journal = path.with_name("ring.db-journal")
    main_before, journal_before = path.read_bytes(), journal.read_bytes()
    with pytest.raises(store.NewerFormatError):
        store.connect(path)
    assert path.read_bytes() == main_before
    assert journal.read_bytes() == journal_before


def test_a_newer_version_that_commits_while_this_one_waits_leaves_its_wal_alone(tmp_path):
    """Codex's race: A (newer) holds the write lock and sets format 2 with a row; B (this version) reads
    format 1 in its look and waits for the lock; A commits without a checkpoint. B refuses, and closing B
    neither checkpoints into the main file nor removes the -wal file."""
    import threading
    import time

    path = tmp_path / "ring.db"
    store.connect(path).close()
    a = sqlite3.connect(path, isolation_level=None)
    a.execute("PRAGMA journal_mode=WAL")
    a.execute("PRAGMA wal_autocheckpoint=0")
    a.execute("BEGIN IMMEDIATE")
    a.execute(f"PRAGMA user_version = {store.FORMAT_VERSION + 1}")
    a.execute("INSERT INTO samples (kind, ts, value) VALUES ('hr', '2026-01-01T00:00', 60)")
    outcome = []

    def b():
        try:
            store.connect(path).close()
            outcome.append("opened")
        except store.NewerFormatError:
            outcome.append("refused")

    main_before = path.read_bytes()
    t = threading.Thread(target=b)
    t.start()
    time.sleep(0.5)     # B has looked (format 1) and waits for the lock
    a.execute("COMMIT")
    a.close()           # A exits at once, without a checkpoint (B is still open)
    t.join(30)
    assert outcome == ["refused"]
    assert path.read_bytes() == main_before
    assert path.with_name("ring.db-wal").exists() and path.with_name("ring.db-wal").stat().st_size > 0

