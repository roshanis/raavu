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
