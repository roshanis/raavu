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


def test_a_read_only_look_that_cant_read_falls_back_to_the_private_copy_and_the_locked_check(tmp_path, monkeypatch):
    """Apple's SQLite can fail to read a file read-only: the format then comes from the private copy, the open
    goes on, and the check inside the locked read/write open still refuses a newer file."""
    path = tmp_path / "ring.db"
    store.connect(path).close()
    real = store._check_format
    calls = []

    def flaky(db):
        calls.append(1)
        if len(calls) in (1, 3):   # the in-place (immutable) read and the read-only look
            raise sqlite3.OperationalError("unable to open database file")
        return real(db)

    monkeypatch.setattr(store, "_check_format", flaky)
    store.connect(path).close()
    # Immutable read fails, private copy, look fails, private copy again, the locked check.
    assert len(calls) == 5
    raw = sqlite3.connect(path)
    raw.execute(f"PRAGMA user_version = {store.FORMAT_VERSION + 1}")
    raw.commit()
    raw.close()
    calls.clear()
    with pytest.raises(store.NewerFormatError):
        store.connect(path)


def test_a_read_only_look_that_cant_be_opened_refuses_the_file(tmp_path, monkeypatch):
    """Codex: a read-only open that failed went on to the read/write open. Now it is refused as unknown."""
    path = tmp_path / "ring.db"
    store.connect(path).close()
    before = path.read_bytes()
    real = sqlite3.connect

    def no_read_only(target, *a, **k):
        if "mode=ro" in str(target) and "immutable" not in str(target):
            raise sqlite3.OperationalError("unable to open database file")
        return real(target, *a, **k)

    monkeypatch.setattr(store.sqlite3, "connect", no_read_only)
    with pytest.raises(store.FormatUnknownError):
        store.connect(path)
    assert path.read_bytes() == before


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


def test_a_newer_version_that_commits_to_its_wal_while_this_one_waits_leaves_its_wal_alone(tmp_path, monkeypatch):
    """Codex's race: B (this version) reads format 1 in its look; before B opens for writing, A (newer)
    commits format 2 and a row into a -wal file and stops without a checkpoint (WAL readers don't block
    writers). B refuses, and closing B neither checkpoints into the main file nor removes the -wal file:
    B's look is still open. A runs at a fixed point (right after B's look), not after a sleep."""
    path = tmp_path / "ring.db"
    store.connect(path).close()
    raw = sqlite3.connect(path, isolation_level=None)
    raw.execute("PRAGMA journal_mode=WAL")
    raw.close()
    seen = {}
    real = store._preflight

    def look_then_newer_commits(p):
        look = real(p)
        assert look is not None and look.in_transaction
        _newer_version_commits(p)
        seen["main"] = path.read_bytes()
        seen["wal"] = path.with_name("ring.db-wal").read_bytes()
        return look

    monkeypatch.setattr(store, "_preflight", look_then_newer_commits)
    with pytest.raises(store.NewerFormatError):
        store.connect(path)
    assert len(seen["wal"]) > 0
    assert path.read_bytes() == seen["main"]
    assert path.with_name("ring.db-wal").read_bytes() == seen["wal"]
    monkeypatch.setattr(store, "_preflight", real)
    with pytest.raises(store.NewerFormatError):   # and it is still refused next time, from the -wal
        store.connect(path)


_NEWER_WRITER_STOPS_MIDWAY = """
import os, sqlite3, sys
a = sqlite3.connect(sys.argv[1], isolation_level=None, timeout=float(sys.argv[3]))
a.execute("PRAGMA journal_mode=DELETE")
a.execute(f"PRAGMA user_version = {int(sys.argv[2])}")
a.execute("PRAGMA cache_size = 1")
a.execute("PRAGMA cache_spill = 1")
a.execute("BEGIN IMMEDIATE")
for i in range(500):
    a.execute("INSERT INTO samples (kind, ts, value) VALUES ('hr', ?, 61)", (f"2026-02-01T{i:05d}" + "x" * 200,))
os._exit(0)   # stopped midway: the spilled pages are in the main file and the journal is hot
"""


def _newer_version_stops_midway(path, timeout=5.0):
    import subprocess
    import sys

    return subprocess.run([sys.executable, "-c", _NEWER_WRITER_STOPS_MIDWAY, str(path), str(store.FORMAT_VERSION + 1),
                           str(timeout)], capture_output=True, text=True)


def test_a_newer_version_that_stops_midway_after_the_format_check_is_refused_untouched(tmp_path, monkeypatch):
    """Codex's first interleaving: after this version's in-place format check passed, a newer version commits
    format 2 in DELETE mode, spills a second transaction into the main file and stops. The look, opened next,
    can't read the file without recovering it, so the format comes from a recovered private copy: refused,
    and the main file and its journal are exactly as the newer version left them."""
    path = tmp_path / "ring.db"
    store.connect(path).close()
    raw = sqlite3.connect(path, isolation_level=None)
    raw.execute("PRAGMA journal_mode=DELETE")
    raw.close()
    real = sqlite3.connect
    seen = {}

    def newer_before_the_look(target, *a, **k):
        if "mode=ro" in str(target) and "immutable" not in str(target) and not seen:
            done = _newer_version_stops_midway(path)
            assert done.returncode == 0, done.stderr
            journal = path.with_name("ring.db-journal")
            assert journal.read_bytes()[:8] == bytes.fromhex("d9d505f920a163d7"), "the journal is not hot"
            seen["main"], seen["journal"] = path.read_bytes(), journal.read_bytes()
        return real(target, *a, **k)

    monkeypatch.setattr(store.sqlite3, "connect", newer_before_the_look)
    with pytest.raises(store.NewerFormatError):
        store.connect(path)
    assert path.read_bytes() == seen["main"]
    assert path.with_name("ring.db-journal").read_bytes() == seen["journal"]


def test_a_newer_version_cant_write_between_this_ones_look_and_its_write_lock(tmp_path, monkeypatch):
    """Codex's second interleaving: right after the look, before the read/write open, a newer version tries to
    commit format 2 and leave a journal. The look holds its read lock until the read/write connection holds
    the write lock, so the newer version can't write at all (database is locked), and this version opens the
    file in its own format with no journal to recover."""
    path = tmp_path / "ring.db"
    store.connect(path).close()
    raw = sqlite3.connect(path, isolation_level=None)
    raw.execute("PRAGMA journal_mode=DELETE")
    raw.close()
    real = store._preflight
    seen = {}

    def look_then_newer_tries(p):
        look = real(p)
        assert look is not None and look.in_transaction
        seen["writer"] = _newer_version_stops_midway(p, timeout=0.2)
        return look

    monkeypatch.setattr(store, "_preflight", look_then_newer_tries)
    db = store.connect(path)
    try:
        assert seen["writer"].returncode != 0 and "locked" in seen["writer"].stderr
        assert store.stored_format(db) == store.FORMAT_VERSION
    finally:
        db.close()
    assert not path.with_name("ring.db-journal").exists()


def test_two_opens_at_once_both_succeed(tmp_path):
    """Each open holds its look's read lock until it has the write lock; two at once must not wait for each
    other until the busy timeout. The one that finds the write lock taken lets go and starts again."""
    import threading

    path = tmp_path / "ring.db"
    store.connect(path).close()
    raw = sqlite3.connect(path, isolation_level=None)
    raw.execute("PRAGMA journal_mode=DELETE")
    raw.close()
    errors = []

    def open_close():
        try:
            for _ in range(5):
                store.connect(path).close()
        except Exception as e:   # pragma: no cover - reported below
            errors.append(e)

    threads = [threading.Thread(target=open_close) for _ in range(4)]
    for t in threads:
        t.start()
    for t in threads:
        t.join(60)
    assert errors == []


def _clean_newer_wal_file(tmp_path):
    """A cleanly closed WAL-mode file in a newer format, alone in a fresh folder. Built in a staging folder and
    checkpointed there, then only its main file is copied: Apple's SQLite keeps the -wal and -shm on close
    (persistent WAL), so a file closed in place may never be alone (Codex, macOS)."""
    import shutil

    staging = tmp_path / "staging"
    staging.mkdir()
    db = store.connect(staging / "ring.db")
    db.execute("PRAGMA journal_mode=WAL")
    db.execute(f"PRAGMA user_version = {store.FORMAT_VERSION + 1}")
    db.commit()
    assert db.execute("PRAGMA wal_checkpoint(TRUNCATE)").fetchone()[0] == 0
    db.close()
    fresh = tmp_path / "fresh"
    fresh.mkdir()
    shutil.copyfile(staging / "ring.db", fresh / "ring.db")
    return fresh / "ring.db"


def test_refusing_a_cleanly_closed_newer_file_adds_no_file_beside_it(tmp_path):
    """Codex: a read-only look at a WAL file can create an empty -wal and a -shm. A cleanly closed file is
    read in place with an immutable open, so refusing it leaves the folder exactly as it was."""
    path = _clean_newer_wal_file(tmp_path)
    before = {p.name: p.read_bytes() for p in path.parent.iterdir()}
    assert sorted(before) == ["ring.db"]
    with pytest.raises(store.NewerFormatError):
        store.connect(path)
    assert {p.name: p.read_bytes() for p in path.parent.iterdir()} == before


@pytest.mark.parametrize("fails", ["ring.db", "ring.db-journal"])
def test_when_the_private_copy_fails_the_original_is_never_opened_for_writing(tmp_path, monkeypatch, fails):
    """Codex: a probe that couldn't be made (no room, say) went on to the read/write open, which played the
    journal back into the original. Now the format is unknown, the file is refused and nothing changes."""
    import shutil

    path = _hot_journal_copy(tmp_path, store.FORMAT_VERSION + 1)
    journal = path.with_name("ring.db-journal")
    main_before, journal_before = path.read_bytes(), journal.read_bytes()
    real = shutil.copyfile

    def full_disk(src, dst, *a, **k):
        if Path(src).name == fails:
            raise OSError(28, "No space left on device")
        return real(src, dst, *a, **k)

    monkeypatch.setattr(shutil, "copyfile", full_disk)
    with pytest.raises(store.FormatUnknownError):
        store.connect(path)
    assert path.read_bytes() == main_before and journal.read_bytes() == journal_before


def test_when_there_is_no_temporary_folder_the_original_is_never_opened_for_writing(tmp_path, monkeypatch):
    import tempfile

    path = _hot_journal_copy(tmp_path, store.FORMAT_VERSION + 1)
    journal = path.with_name("ring.db-journal")
    main_before, journal_before = path.read_bytes(), journal.read_bytes()
    not_a_folder = tmp_path / "not-a-folder"
    not_a_folder.write_text("x")
    monkeypatch.setattr(tempfile, "tempdir", str(not_a_folder))
    with pytest.raises(store.FormatUnknownError):
        store.connect(path)
    assert path.read_bytes() == main_before and journal.read_bytes() == journal_before


def test_when_the_private_copy_cant_be_read_the_original_is_never_opened_for_writing(tmp_path, monkeypatch):
    path = _hot_journal_copy(tmp_path, store.FORMAT_VERSION)
    journal = path.with_name("ring.db-journal")
    main_before, journal_before = path.read_bytes(), journal.read_bytes()
    real = store._check_format
    calls = []

    def unreadable(db):
        calls.append(1)
        if len(calls) == 1:   # the private copy: a file with a journal is read from a copy first
            raise sqlite3.DatabaseError("disk I/O error")
        return real(db)

    monkeypatch.setattr(store, "_check_format", unreadable)
    with pytest.raises(store.FormatUnknownError):
        store.connect(path)
    assert path.read_bytes() == main_before and journal.read_bytes() == journal_before


def test_a_file_opened_through_a_link_is_probed_by_content(tmp_path):
    """Codex: a link copied as a link led the probe back to the original. The copy is made from the file
    the link points to, with that file's journal."""
    path = _hot_journal_copy(tmp_path, store.FORMAT_VERSION + 1)
    journal = path.with_name("ring.db-journal")
    main_before, journal_before = path.read_bytes(), journal.read_bytes()
    link = tmp_path / "link.db"
    link.symlink_to(path)
    with pytest.raises(store.NewerFormatError):
        store.connect(link)
    assert path.read_bytes() == main_before and journal.read_bytes() == journal_before
