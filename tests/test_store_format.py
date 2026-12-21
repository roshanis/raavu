# SPDX-License-Identifier: MIT
"""The database format number (PRAGMA user_version) in store.py, the reference copy of the phone's
RingSchema.formatVersion: a new or older file is brought to the current format, and a file from a newer
version is refused before anything is written, with every committed row of the newer version kept. Made-up
readings only."""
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
    b.join(0.5)  # B is now waiting for A's write lock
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



def _rows(path):
    """The format and every reading, read by a plain connection opened after the refusal."""
    db = sqlite3.connect(path)
    try:
        return (db.execute("PRAGMA user_version").fetchone()[0],
                db.execute("SELECT kind, ts, value FROM samples ORDER BY kind, ts").fetchall(),
                db.execute("PRAGMA integrity_check").fetchone()[0])
    finally:
        db.close()


def test_a_cleanly_closed_wal_file_opens(tmp_path):
    path = tmp_path / "ring.db"
    db = store.connect(path)
    db.execute("PRAGMA journal_mode=WAL")
    db.close()
    db = store.connect(path)
    assert store.stored_format(db) == store.FORMAT_VERSION
    db.close()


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
    """A hot journal is rolled back by the open, as SQLite always does, and the committed reading is there."""
    path = _hot_journal_copy(tmp_path, store.FORMAT_VERSION)
    db = store.connect(path)
    try:
        assert db.execute("SELECT COUNT(*) FROM samples").fetchone()[0] == 1
        assert db.execute("PRAGMA integrity_check").fetchone()[0] == "ok"
    finally:
        db.close()


def test_a_newer_file_that_needs_recovery_is_refused_and_keeps_what_the_newer_version_committed(tmp_path):
    """SQLite rolls back the newer version's half-done write (as the newer version itself would on its next
    open); what it committed, the format and the reading, stays."""
    path = _hot_journal_copy(tmp_path, store.FORMAT_VERSION + 1)
    with pytest.raises(store.NewerFormatError):
        store.connect(path)
    assert _rows(path) == (store.FORMAT_VERSION + 1, [("hr", "2026-01-01T00:00", 60.0)], "ok")


_NEWER_WRITER = """
import os, sqlite3, sys
a = sqlite3.connect(sys.argv[1], isolation_level=None)
a.execute("PRAGMA journal_mode=WAL")
a.execute("PRAGMA wal_autocheckpoint=0")
a.execute("BEGIN IMMEDIATE")
a.execute(f"PRAGMA user_version = {int(sys.argv[2])}")
a.execute("INSERT INTO samples (kind, ts, value) VALUES ('hr', '2026-01-01T00:00', 60)")
a.execute("COMMIT")
os._exit(0)   # the newer version stops at once: no close, no checkpoint
"""


def _newer_version_commits(path):
    import subprocess
    import sys

    subprocess.run([sys.executable, "-c", _NEWER_WRITER, str(path), str(store.FORMAT_VERSION + 1)], check=True)


def test_a_newer_file_with_committed_wal_frames_is_refused_and_keeps_them(tmp_path):
    """The newer version committed to its -wal and stopped without a checkpoint. This version refuses the
    file; whether SQLite folds the -wal into the file on close or not, every committed row and the newer
    format are there afterwards, read from a separate process once this one has exited."""
    import subprocess
    import sys

    path = tmp_path / "ring.db"
    store.connect(path).close()
    _newer_version_commits(path)
    refuse = ("import sys; sys.path.insert(0, sys.argv[2]); import store\n"
              "try:\n    store.connect(sys.argv[1])\nexcept store.NewerFormatError:\n    sys.exit(7)\n")
    done = subprocess.run([sys.executable, "-c", refuse, str(path), str(ROOT / "reference")], timeout=60)
    assert done.returncode == 7
    assert _rows(path) == (store.FORMAT_VERSION + 1, [("hr", "2026-01-01T00:00", 60.0)], "ok")


@pytest.mark.parametrize("mode", ["DELETE", "WAL"])
def test_a_refusal_lets_go_of_every_lock(tmp_path, mode):
    """Codex: a refusing open must not keep a transaction open. Right after it, another connection takes the
    exclusive lock (and, in WAL mode, a full checkpoint) without waiting."""
    path = tmp_path / "ring.db"
    store.connect(path).close()
    raw = sqlite3.connect(path, isolation_level=None)
    raw.execute(f"PRAGMA journal_mode={mode}")
    raw.execute(f"PRAGMA user_version = {store.FORMAT_VERSION + 1}")
    raw.close()
    with pytest.raises(store.NewerFormatError):
        store.connect(path)
    other = sqlite3.connect(path, timeout=0, isolation_level=None)
    try:
        if mode == "WAL":
            busy, _, _ = other.execute("PRAGMA wal_checkpoint(TRUNCATE)").fetchone()
            assert busy == 0
        other.execute("BEGIN EXCLUSIVE")
        other.execute("ROLLBACK")
    finally:
        other.close()


def test_two_opens_at_once_both_succeed(tmp_path):
    import threading

    path = tmp_path / "ring.db"
    store.connect(path).close()
    errors = []
    done = []

    def open_close():
        try:
            for _ in range(5):
                store.connect(path).close()
            done.append(True)
        except Exception as e:   # pragma: no cover - reported below
            errors.append(e)

    threads = [threading.Thread(target=open_close) for _ in range(4)]
    for t in threads:
        t.start()
    for t in threads:
        t.join(60)
    assert not any(t.is_alive() for t in threads)
    assert errors == []
    assert len(done) == 4


def test_the_mac_sync_refuses_a_newer_file_with_the_update_line(tmp_path, monkeypatch, capsys):
    """Codex on 91f9cf7: a refusal was a traceback, and ring_sync.sh then gave Bluetooth advice. Now
    ring_sync.py prints the update line and exits with NEWER_FORMAT_EXIT before any Bluetooth."""
    import sys

    import ring_sync

    path = tmp_path / "ring.db"
    store.connect(path).close()
    _set_format(path, store.FORMAT_VERSION + 1)

    def no_bluetooth(*a, **k):
        raise AssertionError("must not look for the ring")

    monkeypatch.setattr(ring_sync, "connected_ring", no_bluetooth)
    monkeypatch.setattr(sys, "argv", ["ring_sync.py", "--db", str(path)])
    with pytest.raises(SystemExit) as stop:
        ring_sync.main()
    assert stop.value.code == ring_sync.NEWER_FORMAT_EXIT == 3
    assert "Update Raavu to open it" in capsys.readouterr().out
    assert _format(path) == store.FORMAT_VERSION + 1


def test_the_phone_does_not_swallow_a_newer_format_from_the_reader():
    """Codex on 91f9cf7: the concurrent reader's refusal went through `try?` and the app opened the history
    anyway. A RingSchemaError now reaches openStoreIfNeeded (`.dataFromNewerVersion`); other reader failures
    still leave the history working without a reader."""
    phone = (ROOT / "ios" / "RingDiary" / "RingDiary" / "PhoneRingStore.swift").read_text(encoding="utf-8")
    opener = phone[phone.index("static func open() throws -> PhoneRingStore {"):]
    opener = opener[:opener.index("\n    }\n")]
    assert "try? RingHistory.openConcurrentReader" not in opener
    assert "reader = try RingHistory.openConcurrentReader(path: file.path)" in opener
    assert "} catch let newer as RingSchemaError {\n                throw newer" in opener
    assert "} catch {\n                reader = nil" in opener
