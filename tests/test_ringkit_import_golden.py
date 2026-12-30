"""The history-import golden (ios/RingKit/Tests/Golden/import_history.json) and its reference import.

- The golden still matches store.py, demo_data.py and tools/make_import_golden.py.
- Battery rows recovered from early logs (to the second, some without a level) come through as stored.
- The reference import (the rules RingStore's importHistory must follow) refuses files that are not
  sound ring databases, writes nothing then, and never changes the source file.
- RingStore's copy of the ledger table and the backup-name helper match the generator and backup_db.sh.
- The Swift import keeps the raw-row rules: plain INSERTs only, the read-only open, no-deletes.
All data here is synthetic.
"""
import hashlib
import importlib.util
import re
import sqlite3
from datetime import datetime, timedelta
from pathlib import Path

import pytest

import store

ROOT = Path(__file__).resolve().parent.parent
SOURCES = ROOT / "ios" / "RingKit" / "Sources"
IMPORT_SWIFT = SOURCES / "RingStore" / "HistoryImport.swift"


def _tool():
    spec = importlib.util.spec_from_file_location("make_import_golden", ROOT / "tools" / "make_import_golden.py")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def _swift(path: Path) -> str:
    """Swift source without // comments, so documentation never counts as code."""
    return "\n".join(line.split("//", 1)[0] for line in path.read_text().splitlines())


def test_import_golden_is_current():
    tool = _tool()
    assert tool.OUT.read_text() == tool.render(tool.build())


# The battery log of the backup "recovered_battery", stated by hand in (time as stored, source) order:
# (time, level, charging, source). Rows recovered from early logs (source 'log-backfill') keep their
# time as written, to the second, and may have no level; the sync's own rows are on the whole minute.
LOG = "log-backfill"
RECOVERED_BACKUP = [
    ("2026-11-08T08:00", 91, 0, "sync-start"),
    ("2026-11-08T08:00:00", 92, 0, LOG),
    ("2026-11-08T08:00:40", None, 0, LOG),
    ("2026-11-08T08:02", 90, 0, "sync-end"),
    ("2026-11-08T13:15:07", 84, None, LOG),
    ("2026-11-08T21:30:30", None, 1, LOG),
    ("2026-11-08T22:00:29", 99, 0, LOG),
    ("2026-11-09T07:00:05", 90, 0, LOG),
    ("2026-11-09T07:00:55", None, None, LOG),
    ("2026-11-09T12:00", 88, 0, LOG),
]
# A phone that holds some of them already, and what the import finds for each of its rows.
PHONE_BATTERY = [
    ("2026-11-08T08:00", 89, 0, "sync"),          # its own reading: another source, so another key
    ("2026-11-08T08:00:40", None, 0, LOG),        # present: no level on either side is the same value
    ("2026-11-08T13:15:07", 80, None, LOG),       # conflict: 84 in the backup
    ("2026-11-08T21:30:30", 100, 1, LOG),         # conflict: no level in the backup
    ("2026-11-08T22:00:29", None, 0, LOG),        # conflict: 99 in the backup
    ("2026-11-09T07:00", 90, 0, LOG),             # the minute without seconds: another key than 07:00:05
    ("2026-11-09T07:00:05", 90, None, LOG),       # conflict: charging is known in the backup
]


def _as_queried(rows):
    """Rows as the golden's battery_log query gives them: ts, percent, typeof(percent), charging, source."""
    return [[ts, percent, "null" if percent is None else "integer", charging, source]
            for ts, percent, charging, source in sorted(rows, key=lambda r: (r[0], r[3]))]


def test_recovered_battery_rows_come_through_the_import_as_stored():
    """Battery rows to the second and rows without a level reach a phone only inside a backup. Into an
    empty phone every row of the backup arrives as stored. Into a phone that holds some of them, the
    phone's rows stay as they are: the same values are "present", other values a "conflict", and only
    keys the phone does not have are added."""
    golden = _tool().build()
    source = golden["sources"]["recovered_battery"]
    stored = next(t["rows"] for t in source["tables"] if t["name"] == "battery_log")
    assert sorted(map(tuple, stored), key=lambda r: (r[0], r[3])) == RECOVERED_BACKUP
    by_name = {s["name"]: s for s in golden["scenarios"]}

    (first,) = by_name["recovered battery rows, to the second and without a level"]["imports"]
    assert first["counts"]["battery_log"] == {"source": 10, "added": 10, "present": 0, "conflicts": 0, "skipped": 0}
    assert first["phone_after"]["battery_log"] == _as_queried(RECOVERED_BACKUP)
    assert sum(len(row[0]) == 19 for row in first["phone_after"]["battery_log"]) == 7     # to the second
    assert sum(row[2] == "null" for row in first["phone_after"]["battery_log"]) == 3       # without a level

    scenario = by_name["recovered battery rows into a phone that holds some of them"]
    before = next(t["rows"] for t in scenario["phone_before"] if t["name"] == "battery_log")
    assert sorted(map(tuple, before), key=lambda r: (r[0], r[3])) == PHONE_BATTERY
    once, again = scenario["imports"]
    assert once["counts"]["battery_log"] == {"source": 10, "added": 5, "present": 1, "conflicts": 4, "skipped": 0}
    assert again["already_imported"] is True and again["counts"] == {}
    held = {(ts, source) for ts, _, _, source in PHONE_BATTERY}
    added = [row for row in RECOVERED_BACKUP if (row[0], row[3]) not in held]
    assert [row[0] for row in added] == ["2026-11-08T08:00", "2026-11-08T08:00:00", "2026-11-08T08:02",
                                         "2026-11-09T07:00:55", "2026-11-09T12:00"]
    assert again["phone_after"]["battery_log"] == _as_queried(PHONE_BATTERY + added)


def _ring_file(path: Path, rows: int = 20) -> Path:
    db = store.connect(str(path))
    store.upsert_series(db, "hr", [(datetime(2026, 1, 1) + timedelta(minutes=30 * i), 50 + i)
                                   for i in range(rows)])
    db.close()
    return path


def _refused(tool, tmp_path, source: Path, kind: str):
    phone = tmp_path / "phone.db"
    before = source.read_bytes() if source.exists() else None
    listing = sorted(p.name for p in source.parent.iterdir())
    with pytest.raises(tool.ImportRefused) as refused:
        tool.reference_import(phone, source, "2026-11-16T07:30")
    assert refused.value.kind == kind
    if before is not None:
        assert source.read_bytes() == before
    assert sorted(p.name for p in source.parent.iterdir()) == listing
    db = sqlite3.connect(phone)
    assert db.execute("SELECT name FROM sqlite_master WHERE name='phone_imports'").fetchone() is None
    db.close()
    return refused.value


def test_reference_refuses_bad_files(tmp_path):
    tool = _tool()
    src = tmp_path / "src"
    src.mkdir()
    empty = src / "empty.db"
    empty.write_bytes(b"")
    assert _refused(tool, tmp_path, empty, "not_ring_database").detail == list(tool.REQUIRED)
    text = src / "text.db"
    text.write_text("not a database\n" * 100)
    _refused(tool, tmp_path, text, "not_sqlite")
    other = src / "other.db"
    db = sqlite3.connect(other)
    db.execute("CREATE TABLE notes (x TEXT)")
    db.commit()
    db.close()
    _refused(tool, tmp_path, other, "not_ring_database")
    broken = _ring_file(src / "broken.db", rows=600)
    data = bytearray(broken.read_bytes())
    data[4096:4096 + 64] = b"\x55" * 64
    broken.write_bytes(bytes(data))
    _refused(tool, tmp_path, broken, "damaged")
    mismatch = _ring_file(src / "mismatch.db")
    data = bytearray(mismatch.read_bytes())
    at = data.index(b"2026-01-01T03:30")
    data[at] = ord("9")
    mismatch.write_bytes(bytes(data))
    assert _refused(tool, tmp_path, mismatch, "damaged").detail != "ok"
    with pytest.raises(tool.ImportRefused) as missing:
        tool.reference_import(tmp_path / "phone.db", src / "missing.db", "2026-11-16T07:30")
    assert missing.value.kind == "cannot_read"
    newer = _ring_file(src / "newer.db")
    db = sqlite3.connect(newer)
    db.execute(f"PRAGMA user_version = {tool.store.FORMAT_VERSION + 1}")
    db.commit()
    db.close()
    assert _refused(tool, tmp_path, newer, "newer_format").detail == tool.store.FORMAT_VERSION + 1
    # Codex: the source is checked before the phone's database is opened, so a refused file neither
    # creates nor changes (numbers, migrates) the destination.
    absent = tmp_path / "absent" / "phone.db"
    absent.parent.mkdir()
    with pytest.raises(tool.ImportRefused):
        tool.reference_import(absent, newer, "2026-11-16T07:30")
    assert not absent.exists()
    old = tmp_path / "old-phone.db"
    sqlite3.connect(old).execute("CREATE TABLE t (x)").connection.close()
    old_before = old.read_bytes()
    with pytest.raises(tool.ImportRefused):
        tool.reference_import(old, newer, "2026-11-16T07:30")
    assert old.read_bytes() == old_before
    phone = _ring_file(tmp_path / "own.db")
    with pytest.raises(tool.ImportRefused) as same:
        tool.reference_import(phone, tmp_path / "." / "own.db", "2026-11-16T07:30")
    assert same.value.kind == "same_database"


def test_reference_import_is_idempotent_and_leaves_the_source_alone(tmp_path):
    tool = _tool()
    folder = tmp_path / "Colmi Ring Backups"
    folder.mkdir()
    source = folder / "ring-2026-11-10.db"
    tool.make_demo(source, tmp_path)
    digest = hashlib.sha256(source.read_bytes()).hexdigest()
    phone = tmp_path / "phone.db"
    first = tool.reference_import(phone, source, "2026-11-16T07:30")
    assert not first["already_imported"] and first["counts"]["samples"]["added"] > 0
    again = tool.reference_import(phone, source, "2026-11-16T07:31")
    assert again["already_imported"] and again["sha256"] == digest
    assert hashlib.sha256(source.read_bytes()).hexdigest() == digest
    assert sorted(p.name for p in folder.iterdir()) == ["ring-2026-11-10.db"]
    db = sqlite3.connect(phone)
    assert db.execute("SELECT sha256, source_name FROM phone_imports").fetchall() == [(digest, source.name)]
    db.close()


def test_ledger_table_is_the_same_text_in_swift():
    tool = _tool()
    text = (SOURCES / "RingStore" / "Schema.swift").read_text()
    literal = re.search(r'phoneImportsTable: SQL = """\n(.*?)\n"""', text, re.S)
    assert literal and literal.group(1) == tool.PHONE_IMPORTS_DDL
    # store.py does not have it yet: a new database keeps store.py's schema (golden f) until an import.
    assert "phone_imports" not in store.SCHEMA


def test_backup_names_follow_backup_db_sh():
    script = (ROOT / "scripts" / "backup_db.sh").read_text()
    assert 'DAY=$(date +%F)' in script
    assert 'TARGET="backups/daily/ring-$DAY.db.gz"' in script
    swift = (SOURCES / "RingStore" / "MacBackupName.swift").read_text()
    assert '"ring-\\(day.iso).db.gz"' in swift
    assert '"ring-\\(day.iso).db"' in swift
    assert 'folderName = "Colmi Ring Backups"' in swift   # the folder older Mac copies were put in


def test_swift_import_keeps_the_raw_rules():
    code = _swift(IMPORT_SWIFT)
    assert "SQLiteConnection.openReadOnly(path:" in code
    assert "SQLiteConnection(path:" not in code
    assert "withNoDeletes" in code
    assert re.search(r"(?i)\breplace\b", code) is None
    assert re.search(r"(?i)\bupdate\s+\w+\s+set\b", code) is None
    assert re.search(r"(?i)\bdelete\s+from\b", code) is None
    assert "INSERT INTO raw_packets (synced_at, label, hex, batch)" in code
    sqlite = (SOURCES / "RingStore" / "SQLite.swift").read_text()   # its "file://" is not a comment
    assert '"?mode=ro&immutable=1"' in sqlite
    assert "SQLITE_OPEN_READONLY | SQLITE_OPEN_URI" in sqlite
    facade = _swift(SOURCES / "RingKit" / "RingHistory.swift")
    body = facade[facade.index("public func importMacBackup"):]
    body = body[:body.index("\n    }\n")]
    assert "database.withNoDeletes" in body


def test_no_network_or_identifiers_in_the_import_code():
    for path in [IMPORT_SWIFT, SOURCES / "RingStore" / "MacBackupName.swift", SOURCES / "RingStore" / "SHA256.swift",
                 SOURCES / "RingStore" / "PhoneBackupName.swift", SOURCES / "RingStore" / "PhoneBackup.swift",
                 SOURCES / "RingStore" / "PhoneBackupFolder.swift", SOURCES / "RingStore" / "PhoneBackupSave.swift",
                 SOURCES / "RingStore" / "PhoneBackupComparison.swift", SOURCES / "RingStore" / "BackupGzip.swift"]:
        text = path.read_text()
        assert "URLSession" not in text
        assert re.search(r"(?i)([0-9a-f]{2}:){5}[0-9a-f]{2}", text) is None
        assert "/Us" + "ers/" not in text


def test_a_phone_backup_is_brought_back_under_no_deletes():
    # The phone's own backups come back by the same import as the Mac's, under the no-deletes guard,
    # recorded with their own kind in the ledger.
    facade = _swift(SOURCES / "RingKit" / "RingHistory.swift")
    body = facade[facade.index("public func importPhoneBackup"):]
    body = body[:body.index("\n    }\n")]
    assert "database.withNoDeletes" in body
    assert "kind: HistoryImport.phoneBackupKind" in body
    code = _swift(IMPORT_SWIFT)
    assert 'phoneBackupKind = "phone-backup"' in code
    assert 'kind = "mac-backup"' in code
    assert ".text(kind)" in code


def test_phone_backup_names_never_match_the_macs():
    phone = (SOURCES / "RingStore" / "PhoneBackupName.swift").read_text()
    assert '"ring-phone-\\(day.iso).db.gz"' in phone
    assert '"ring-phone-\\(day.iso).db"' in phone
    assert '".ring-phone-\\(day.iso)\\(ext).tmp"' in phone
    assert "core.utf8.count == 27" in phone
    assert "core.utf8.count == 24" in phone
    mac = (SOURCES / "RingStore" / "MacBackupName.swift").read_text()
    assert "core.utf8.count == 21" in mac
    assert "core.utf8.count == 18" in mac
