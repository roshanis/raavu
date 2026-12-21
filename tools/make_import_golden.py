"""Write the RingKit history-import golden: what importing a Mac backup into the phone's database must do.

  .venv/bin/python tools/make_import_golden.py          # writes ios/RingKit/Tests/Golden/import_history.json
  .venv/bin/python tools/make_import_golden.py --check  # exits 1 if the file is out of date

Synthetic data only. The backups are made by store.py and demo_data.py (seed 7) with a fixed "today",
plus made-up raw packets, link log rows, a morning note and sync runs. One backup holds battery rows
recovered from early logs (store.backfill_battery_from_logs, source 'log-backfill'): the only rows
whose time is kept to the second, some of them without a level. Such rows reach a phone only inside
a backup. Nothing here comes from a real ring or person, and this tool never opens ring.db, backups/
or exports/.

The file holds:
- each synthetic backup as its sqlite_master DDL and rows, so the Swift test can build the same file;
- scenarios: a phone database (empty, or with rows of its own), then one or more imports, each with the
  report (rows per table: source, added, present, conflicts, skipped) and every phone table afterwards;
- the phone-only ledger table's DDL (PHONE_IMPORTS_DDL), which RingStore must use character for character;
- SHA-256 test vectors from hashlib, for RingStore's own SHA-256 (RingKit is Foundation-only).

The expected results come from `reference_import` below, a second, independent statement of the rules
that RingStore's `RingDatabase.importHistory(fromBackupAt:now:)` follows:

1. The source is opened read-only and immutable (SQLite URI mode=ro&immutable=1) and never changed.
   It must pass PRAGMA integrity_check and have store.py's tables and columns: samples, sleep_sessions,
   sleep_stages, raw_packets and sync_runs are required; battery_log, link_log and morning_notes may be
   missing (older backups); sync_runs.status, link_log.hid_devices and raw_packets.batch may be missing
   (store.py's additive migrations) and then read as 'ok', NULL and NULL, as store.connect() would.
2. The file's SHA-256 is the key of the phone-only ledger phone_imports. A file already in the ledger
   is not imported again ("already imported", nothing written). The file is checked (rule 1, format
   first) before that is said, so a file this version can't read is refused even when it is listed.
3. Keyed tables use store.py's primary keys: samples (kind, ts), sync_runs (synced_at),
   battery_log (ts, source), link_log (ts), morning_notes (day). A source row whose key is not in the
   phone database is added with a plain INSERT; one whose key is there with the same values is
   "present"; one whose key is there with other values is a "conflict" and the phone's row is kept.
   A row with a NULL key column is "skipped". Nothing is replaced, updated or deleted.
4. Nights follow store.upsert_sleep's overlap rule without its delete: a source night is added only
   when the phone has no night with the same start and none that overlaps it (start < end and
   end > start); otherwise the phone's night is kept (present when identical, else a conflict).
   A stage is added only with its night; a stage of a night that was not added is present when the
   phone has the same row and a conflict otherwise; a stage whose night is not in the backup at all is
   skipped.
5. raw_packets are copied as reply batches, grouped like ingest.reparse (contiguous rows in id order
   with the same batch number, or for rows without one the same (synced_at, label)). A batch is the
   same as a phone batch when synced_at, label and every packet's hex match in order; each phone batch
   matches at most one source batch, so two identical batches in the backup stay two. New batches go
   in with plain INSERTs, local ids and a new local batch number each (one more than the largest).
6. Everything, including the ledger row, is written in one transaction under store.no_deletes.
"""
import argparse
import hashlib
import json
import shutil
import sqlite3
import sys
import tempfile
from datetime import date, datetime, timedelta
from pathlib import Path
from urllib.parse import quote

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "reference"))
import demo_data  # noqa: E402
import store  # noqa: E402

OUT = ROOT / "ios" / "RingKit" / "Tests" / "Golden" / "import_history.json"
TODAY = date(2026, 11, 10)
DEMO_DAYS = 3
SEED = 7
ABOUT = ("Synthetic data only, made by tools/make_import_golden.py from store.py and demo_data.py "
         "(seed 7). Nothing here comes from a real ring or person. Do not edit.")

# The phone-only ledger (IPHONE-PLAN.md, Storage: phone_imports(sha256 PK)). store.py does not have it
# yet; when the Mac's Phase A migrations add it, they use this text, so both hosts keep one schema.
PHONE_IMPORTS_DDL = """\
CREATE TABLE IF NOT EXISTS phone_imports (
  sha256 TEXT PRIMARY KEY,             -- SHA-256 of the imported file, lower-case hex
  imported_at TEXT NOT NULL,           -- local time of the import, YYYY-MM-DDTHH:MM
  kind TEXT NOT NULL,                  -- what was imported: 'mac-backup'
  source_name TEXT NOT NULL,           -- the file's name only (ring-YYYY-MM-DD.db), never a path
  counts TEXT NOT NULL                 -- JSON: rows per table (source, added, present, conflicts, skipped)
);"""
IMPORT_KIND = "mac-backup"

TABLES = ["samples", "sleep_sessions", "sleep_stages", "raw_packets", "sync_runs",
          "battery_log", "link_log", "morning_notes"]
REQUIRED = {
    "samples": ["kind", "ts", "value"],
    "sleep_sessions": ["start", "end", "wake_day"],
    "sleep_stages": ["session", "ts", "stage", "minutes"],
    "raw_packets": ["id", "synced_at", "label", "hex"],
    "sync_runs": ["synced_at", "battery", "notes"],
}
OPTIONAL = {
    "battery_log": ["ts", "percent", "charging", "source"],
    "link_log": ["ts", "linked"],
    "morning_notes": list(store.NOTE_COLUMNS),
}

# Every phone table after an import, the same queries in the Swift test.
PHONE_QUERIES = [
    ("samples", "SELECT kind, ts, value, typeof(value) FROM samples ORDER BY kind, ts"),
    ("sleep_sessions", "SELECT start, end, wake_day FROM sleep_sessions ORDER BY start"),
    ("sleep_stages", "SELECT session, ts, stage, minutes FROM sleep_stages ORDER BY session, ts"),
    ("raw_packets", "SELECT id, synced_at, label, hex, batch FROM raw_packets ORDER BY id"),
    ("sync_runs", "SELECT synced_at, battery, notes, status FROM sync_runs ORDER BY synced_at"),
    ("battery_log", "SELECT ts, percent, typeof(percent), charging, source FROM battery_log ORDER BY ts, source"),
    ("link_log", "SELECT ts, linked, hid_devices FROM link_log ORDER BY ts"),
    ("morning_notes", "SELECT " + ", ".join(store.NOTE_COLUMNS) + " FROM morning_notes ORDER BY day"),
    ("phone_imports", "SELECT imported_at, kind, source_name, counts FROM phone_imports "
                      "ORDER BY imported_at, source_name"),
]


class ImportRefused(Exception):
    """The file is not imported: kind is cannot_read, not_sqlite, newer_format (saved by a
    newer version; detail = its format number), damaged, not_ring_database or same_database (the phone's
    own file)."""

    def __init__(self, kind: str, detail=None):
        super().__init__(kind, detail)
        self.kind, self.detail = kind, detail


# ---------------------------------------------------------------- the reference import

def open_read_only(path) -> sqlite3.Connection:
    uri = "file:" + quote(str(Path(path).resolve())) + "?mode=ro&immutable=1"
    try:
        return sqlite3.connect(uri, uri=True)
    except sqlite3.Error as e:
        raise ImportRefused("cannot_read", str(e)) from e


def _columns(src, table) -> list[str] | None:
    rows = src.execute("SELECT name FROM pragma_table_info(?)", (table,)).fetchall()
    return [r[0] for r in rows] or None


def check_source(src) -> dict:
    """The source's columns per table (None for a missing optional table). Raises ImportRefused."""
    try:
        # The format number first: it is read from the file's header alone, so a newer file is named as
        # newer even if an older SQLite can't read its tables.
        fmt = src.execute("PRAGMA user_version").fetchone()[0]
        if fmt > store.FORMAT_VERSION:
            raise ImportRefused("newer_format", fmt)
        first = src.execute("PRAGMA integrity_check").fetchone()[0]
        if first != "ok":
            raise ImportRefused("damaged", first)
        found = {t: _columns(src, t) for t in TABLES}
    except sqlite3.DatabaseError as e:
        code = getattr(e, "sqlite_errorcode", 0) & 0xFF
        raise ImportRefused("not_sqlite" if code == 26 else "damaged", str(e)) from e
    missing = []
    for table, needed in {**REQUIRED, **OPTIONAL}.items():
        cols = found[table]
        if cols is None:
            if table in REQUIRED:
                missing.append(table)
            continue
        missing += [f"{table}.{c}" for c in needed if c not in cols]
    if missing:
        raise ImportRefused("not_ring_database", missing)
    return found


def sha256_file(path) -> str:
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def _counts() -> dict:
    return {"source": 0, "added": 0, "present": 0, "conflicts": 0, "skipped": 0}


def _keyed(db, counts, key, values, same_sql, insert_sql, row):
    """One row of a keyed table: skipped (NULL key), added, present or conflict."""
    counts["source"] += 1
    if any(v is None for v in key):
        counts["skipped"] += 1
        return
    got = db.execute(same_sql, (*values, *key)).fetchone()
    if got is None:
        db.execute(insert_sql, row)
        counts["added"] += 1
    elif got[0]:
        counts["present"] += 1
    else:
        counts["conflicts"] += 1


def _raw_groups(rows):
    """Reply batches in id order, grouped like ingest.reparse: (synced_at, label, [hex, ...])."""
    groups, last = [], None
    for synced_at, label, hexstr, batch in rows:
        key = (batch if batch is not None else ("legacy",), synced_at, label)
        if not groups or key != last:
            groups.append((synced_at, label, []))
            last = key
        if isinstance(hexstr, (bytes, bytearray)):
            canon = bytes(hexstr)
        elif isinstance(hexstr, str):
            try:
                canon = bytes.fromhex(hexstr)
            except ValueError:
                canon = hexstr
        else:
            canon = hexstr
        groups[-1][2].append(canon)
    return groups


def merge(db, src, cols) -> dict:
    out = {t: _counts() for t in TABLES}

    c = out["samples"]
    for kind, ts, value in src.execute("SELECT kind, ts, value FROM samples ORDER BY kind, ts"):
        _keyed(db, c, (kind, ts), (value,), "SELECT value IS ? FROM samples WHERE kind=? AND ts=?",
               "INSERT INTO samples (kind, ts, value) VALUES (?,?,?)", (kind, ts, value))

    c = out["sleep_sessions"]
    added, in_source = set(), set()
    for start, end, wake_day in src.execute("SELECT start, end, wake_day FROM sleep_sessions ORDER BY start"):
        c["source"] += 1
        if start is None:
            c["skipped"] += 1
            continue
        in_source.add(start)
        same = db.execute("SELECT end IS ? AND wake_day IS ? FROM sleep_sessions WHERE start=?",
                          (end, wake_day, start)).fetchone()
        if same is not None:
            c["present" if same[0] else "conflicts"] += 1
        elif db.execute("SELECT COUNT(*) FROM sleep_sessions WHERE start < ? AND end > ?",
                        (end, start)).fetchone()[0]:
            c["conflicts"] += 1
        else:
            db.execute("INSERT INTO sleep_sessions (start, end, wake_day) VALUES (?,?,?)", (start, end, wake_day))
            added.add(start)
            c["added"] += 1

    c = out["sleep_stages"]
    for session, ts, stage, minutes in src.execute(
            "SELECT session, ts, stage, minutes FROM sleep_stages ORDER BY session, ts, rowid"):
        c["source"] += 1
        if session is None or ts is None:
            c["skipped"] += 1
            continue
        same = db.execute("SELECT stage IS ? AND minutes IS ? FROM sleep_stages WHERE session=? AND ts=?",
                          (stage, minutes, session, ts)).fetchone()
        if same is not None:
            c["present" if same[0] else "conflicts"] += 1
        elif session in added:
            db.execute("INSERT INTO sleep_stages (session, ts, stage, minutes) VALUES (?,?,?,?)",
                       (session, ts, stage, minutes))
            c["added"] += 1
        elif session in in_source:
            c["conflicts"] += 1
        else:
            c["skipped"] += 1

    c = out["raw_packets"]
    batch_sql = ("SELECT synced_at, label, hex, batch FROM raw_packets ORDER BY id" if "batch" in cols["raw_packets"]
                 else "SELECT synced_at, label, hex, NULL FROM raw_packets ORDER BY id")
    have: dict = {}
    for synced_at, label, hexes in _raw_groups(
            db.execute("SELECT synced_at, label, hex, batch FROM raw_packets ORDER BY id").fetchall()):
        sig = (synced_at, label, tuple(hexes))
        have[sig] = have.get(sig, 0) + 1
    for synced_at, label, hexes in _raw_groups(src.execute(batch_sql).fetchall()):
        c["source"] += len(hexes)
        sig = (synced_at, label, tuple(hexes))
        if have.get(sig, 0) > 0:
            have[sig] -= 1
            c["present"] += len(hexes)
            continue
        batch = db.execute("SELECT COALESCE(MAX(batch), 0) + 1 FROM raw_packets").fetchone()[0]
        for h in hexes:
            db.execute("INSERT INTO raw_packets (synced_at, label, hex, batch) VALUES (?,?,?,?)",
                       (synced_at, label, h, batch))
        c["added"] += len(hexes)

    c = out["sync_runs"]
    runs_sql = ("SELECT synced_at, battery, notes, status FROM sync_runs ORDER BY synced_at"
                if "status" in cols["sync_runs"] else
                "SELECT synced_at, battery, notes, 'ok' FROM sync_runs ORDER BY synced_at")
    for synced_at, battery, notes, status in src.execute(runs_sql):
        _keyed(db, c, (synced_at,), (battery, notes, status),
               "SELECT battery IS ? AND notes IS ? AND status IS ? FROM sync_runs WHERE synced_at=?",
               "INSERT INTO sync_runs (synced_at, battery, notes, status) VALUES (?,?,?,?)",
               (synced_at, battery, notes, status))

    c = out["battery_log"]
    if cols["battery_log"] is not None:
        for ts, percent, charging, source in src.execute(
                "SELECT ts, percent, charging, source FROM battery_log ORDER BY ts, source"):
            _keyed(db, c, (ts, source), (percent, charging),
                   "SELECT percent IS ? AND charging IS ? FROM battery_log WHERE ts=? AND source=?",
                   "INSERT INTO battery_log (ts, percent, charging, source) VALUES (?,?,?,?)",
                   (ts, percent, charging, source))

    c = out["link_log"]
    if cols["link_log"] is not None:
        link_sql = ("SELECT ts, linked, hid_devices FROM link_log ORDER BY ts" if "hid_devices" in cols["link_log"]
                    else "SELECT ts, linked, NULL FROM link_log ORDER BY ts")
        for ts, linked, hid in src.execute(link_sql):
            _keyed(db, c, (ts,), (linked, hid),
                   "SELECT linked IS ? AND hid_devices IS ? FROM link_log WHERE ts=?",
                   "INSERT INTO link_log (ts, linked, hid_devices) VALUES (?,?,?)", (ts, linked, hid))

    c = out["morning_notes"]
    if cols["morning_notes"] is not None:
        names = list(store.NOTE_COLUMNS)
        same_sql = ("SELECT " + " AND ".join(f"{n} IS ?" for n in names[1:]) + " FROM morning_notes WHERE day=?")
        insert_sql = f"INSERT INTO morning_notes ({', '.join(names)}) VALUES ({','.join('?' * len(names))})"
        for row in src.execute(f"SELECT {', '.join(names)} FROM morning_notes ORDER BY day"):
            _keyed(db, c, (row[0],), row[1:], same_sql, insert_sql, row)
    return out


def counts_json(counts: dict) -> str:
    return json.dumps(counts, sort_keys=True, separators=(",", ":"))


def reference_import(phone_path, source_path, now: str) -> dict:
    """Imports the backup at source_path into the phone database at phone_path (store.py schema)."""
    if Path(source_path).resolve() == Path(phone_path).resolve():
        raise ImportRefused("same_database")
    try:
        digest = sha256_file(source_path)
    except OSError as e:
        raise ImportRefused("cannot_read", str(e)) from e
    name = Path(source_path).name
    # The file is checked (format first) before the phone's database is even opened: a refused file
    # leaves it exactly as it was (or absent), and one this version can't read is refused even if its
    # digest is in the ledger.
    src = open_read_only(source_path)
    try:
        cols = check_source(src)
    except BaseException:
        src.close()
        raise
    try:
        db = store.connect(str(phone_path))
    except BaseException:
        src.close()
        raise
    try:
        try:
            ledger = db.execute("SELECT name FROM sqlite_master WHERE name='phone_imports'").fetchone()
            if ledger and db.execute("SELECT 1 FROM phone_imports WHERE sha256=?", (digest,)).fetchone():
                return {"already_imported": True, "sha256": digest, "counts": {}, "missing_tables": []}
            with store.no_deletes(db):
                with db:
                    db.execute(PHONE_IMPORTS_DDL)
                    counts = merge(db, src, cols)
                    db.execute("INSERT INTO phone_imports (sha256, imported_at, kind, source_name, counts) "
                               "VALUES (?,?,?,?,?)", (digest, now, IMPORT_KIND, name, counts_json(counts)))
        finally:
            src.close()
        missing = [t for t in OPTIONAL if cols[t] is None]
        return {"already_imported": False, "sha256": digest, "counts": counts, "missing_tables": missing}
    finally:
        db.close()


# ---------------------------------------------------------------- synthetic backups

def packet(*data: int) -> bytes:
    """A made-up 16-byte reply (id, payload, checksum). Never decoded here, never sent anywhere."""
    body = bytes(data) + bytes(15 - len(data))
    return body + bytes([sum(body) & 0xFF])


def at(text: str) -> datetime:
    return datetime.fromisoformat(text)


def make_demo(path: Path, tmp: Path) -> None:
    db = demo_data.build(path, days=DEMO_DAYS, today=TODAY, seed=SEED)
    # Rows from before batches were numbered (batch NULL): two runs, then one with the same
    # (synced_at, label) as the numbered batch that follows it.
    legacy = [("2026-11-06T08:00", "steps:0", packet(0x43, 0x26, 0x11, 0x06, 0x00, 0, 2)),
              ("2026-11-06T08:00", "steps:0", packet(0x43, 0x26, 0x11, 0x06, 0x24, 1, 2)),
              ("2026-11-06T08:00", "hr:2026-11-06", packet(0x15, 0xFF)),
              ("2026-11-07T08:00", "steps:0", packet(0x43, 0xFF))]
    db.executemany("INSERT INTO raw_packets (synced_at, label, hex, batch) VALUES (?,?,?,NULL)",
                   [(t, lab, p.hex(" ")) for t, lab, p in legacy])
    db.commit()
    retry = [packet(0x43, 0x26, 0x11, 0x07, 0x20, 0, 1)]
    store.add_raw(db, at("2026-11-07T08:00"), "steps:0", retry)
    store.add_raw(db, at("2026-11-07T08:00"), "steps:0", retry)          # the same reply twice: two batches
    store.add_raw(db, at("2026-11-08T08:00"), "big:sleep", [bytes([0xBC, 0x27, 4, 0, 1, 2, 3, 4, 5, 6])])
    store.add_raw(db, at("2026-11-10T08:00"), "hr:2026-11-10", [packet(0x15, 0, 24), packet(0x15, 1, 60, 61)])
    store.record_run(db, at("2026-11-09T08:00"), "failed", None, {"error": "no reply"})
    store.add_battery(db, at("2026-11-10T08:01"), 87, False, "sync")
    csv = tmp / "link.csv"
    csv.write_text("2026-11-09T10:00,1,2\n2026-11-09T10:05,0,\n2026-11-09T10:10,,0\n")
    store.import_link_csv(db, csv)
    store.save_note(db, {"day": TODAY, "created_at": "2026-11-10T08:05", "facts": {"slept_min": 430},
                         "note_values": {"values": {}, "local": {}}, "plain": "You slept 7 h 10 min.",
                         "fixed": "Wellness trends only.", "source": "plain", "reason": "off"})
    db.close()


def make_demo_plus(path: Path, demo: Path) -> None:
    """The next day's backup: everything in demo plus one more morning."""
    shutil.copyfile(demo, path)
    db = store.connect(str(path))
    store.upsert_series(db, "hr", [(at("2026-11-11T00:00") + timedelta(minutes=30 * k), 55 + k % 3)
                                   for k in range(6)])
    t = at("2026-11-10T23:40")
    store.upsert_sleep(db, [{"start": t, "end": t + timedelta(minutes=95),
                             "stages": [(t, "light", 50), (None, "deep", 25), (None, "rem", 20)]}])
    store.add_raw(db, at("2026-11-11T08:00"), "steps:0", [packet(0x43, 0x26, 0x11, 0x11, 0x20, 0, 1)])
    store.record_run(db, at("2026-11-11T08:00"), "ok", 79, {"demo": True})
    store.add_battery(db, at("2026-11-11T08:00"), 79, False, "sync")
    db.close()


def make_same_rows(path: Path, demo: Path) -> None:
    """The same rows as demo in a file with other bytes: an unnumbered copy (user_version 0, from before
    formats were numbered), which the import still reads."""
    shutil.copyfile(demo, path)
    db = sqlite3.connect(path)
    db.execute("PRAGMA user_version = 0")
    db.commit()
    db.close()


OLDER_DDL = """\
CREATE TABLE samples (kind TEXT, ts TEXT, value REAL, PRIMARY KEY (kind, ts));
CREATE TABLE sleep_sessions (start TEXT PRIMARY KEY, end TEXT, wake_day TEXT);
CREATE TABLE sleep_stages (session TEXT, ts TEXT, stage TEXT, minutes INTEGER);
CREATE TABLE raw_packets (id INTEGER PRIMARY KEY, synced_at TEXT, label TEXT, hex TEXT);
CREATE TABLE sync_runs (synced_at TEXT PRIMARY KEY, battery INTEGER, notes TEXT);
CREATE TABLE link_log (ts TEXT PRIMARY KEY, linked INTEGER);
INSERT INTO samples VALUES ('hr', '2026-01-04T23:30', 58), ('hr', '2026-01-05T00:00', 55.5), ('steps', NULL, 3);
INSERT INTO sleep_sessions VALUES ('2026-01-04T23:00', '2026-01-05T00:00', '2026-01-05');
INSERT INTO sleep_stages VALUES ('2026-01-04T23:00', '2026-01-04T23:00', 'light', 30),
  ('2026-01-04T23:00', '2026-01-04T23:30', 'deep', 30), ('2026-01-04T23:00', '2026-01-04T23:30', 'deep', 30),
  ('2026-01-03T22:00', '2026-01-03T22:00', 'light', 20);
INSERT INTO raw_packets VALUES (1, '2026-01-05T08:00', 'steps:0', '43 ff'), (2, '2026-01-05T08:00', 'steps:0', '43 fe'),
  (3, '2026-01-05T08:00', 'hr:2026-01-05', '15 ff');
INSERT INTO sync_runs VALUES ('2026-01-05T08:00', 80, '{}');
INSERT INTO link_log VALUES ('2026-01-05T08:00', 1);
"""


def make_older(path: Path) -> None:
    """The oldest table shapes (no status, hid_devices or batch; no battery_log or morning_notes;
    sleep_stages without its primary key, holding a repeated row and a stage without a night)."""
    db = sqlite3.connect(path)
    db.executescript(OLDER_DDL)
    db.commit()
    db.close()


def make_empty(path: Path) -> None:
    store.connect(str(path)).close()


# Battery rows as early logs gave them: (time as written, level or None, charging or None).
RECOVERED_BATTERY = [
    ("2026-11-08T08:00:00", 92, False),     # the instant of the sync's own row, written to the second: another key
    ("2026-11-08T08:00:40", None, False),   # no level, later in the sync's minute
    ("2026-11-08T13:15:07", 84, None),      # charging not known
    ("2026-11-08T21:30:30", None, True),    # no level, on the charger
    ("2026-11-08T22:00:29", 99, False),
    ("2026-11-09T07:00:05", 90, False),
    ("2026-11-09T07:00:55", None, None),    # nothing known but the time
    ("2026-11-09T12:00", 88, False),        # a line that had no seconds
]


def make_recovered_battery(path: Path) -> None:
    """A backup whose battery log holds rows recovered from early logs next to the sync's own rows.
    The recovered rows keep their time as written, to the second, and three have no level."""
    db = store.connect(str(path))
    store.add_battery(db, at("2026-11-08T08:00"), 91, False, "sync-start")
    store.add_battery(db, at("2026-11-08T08:02"), 90, False, "sync-end")
    assert store.backfill_battery_from_logs(db, RECOVERED_BATTERY) == len(RECOVERED_BATTERY)
    store.record_run(db, at("2026-11-08T08:00"), "ok", 91, {})
    db.close()


def make_phone_with_rows(path: Path, demo: Path) -> None:
    """A phone database with rows of its own, some equal to the backup's and some not."""
    src = sqlite3.connect(demo)
    db = store.connect(str(path))
    s = src.execute("SELECT kind, ts, value FROM samples ORDER BY kind, ts").fetchall()
    db.executemany("INSERT INTO samples VALUES (?,?,?)", s[:3])                      # present
    db.executemany("INSERT INTO samples VALUES (?,?,?)", [(k, t, v + 1) for k, t, v in s[3:5]])   # conflicts
    store.upsert_series(db, "hr", [(at("2026-11-11T07:00"), 51)])                   # the phone's own
    nights = src.execute("SELECT start, end, wake_day FROM sleep_sessions ORDER BY start").fetchall()
    same = nights[1]
    db.execute("INSERT INTO sleep_sessions VALUES (?,?,?)", same)                  # present
    db.executemany("INSERT INTO sleep_stages VALUES (?,?,?,?)",
                   src.execute("SELECT * FROM sleep_stages WHERE session=?", (same[0],)).fetchall())
    other = nights[2]                                                              # overlapping, later start
    start = at(other[0]) + timedelta(minutes=10)
    store.upsert_sleep(db, [{"start": start, "end": at(other[1]),
                             "stages": [(start, "light", 40), (None, "deep", 30)]}])
    big = src.execute("SELECT synced_at, label, hex FROM raw_packets WHERE label='big:sleep'").fetchall()
    store.add_raw(db, at("2026-11-11T07:00"), "steps:0", [packet(0x43, 0x26, 0x11, 0x11, 0x1C, 0, 1)])
    store.add_raw(db, at(big[0][0]), big[0][1],
                  [h if isinstance(h, (bytes, bytearray)) else bytes.fromhex(h) for _, _, h in big])   # present
    store.record_run(db, at("2026-11-10T08:00"), "ok", 90, {"host": "iphone"})    # conflict with the Mac's
    b = src.execute("SELECT ts, percent, charging, source FROM battery_log WHERE source='demo' ORDER BY ts").fetchone()
    db.execute("INSERT INTO battery_log VALUES (?,?,?,?)", b)                      # present
    db.execute("INSERT INTO link_log VALUES ('2026-11-09T10:00', 0, 1)")           # conflict
    store.save_note(db, {"day": TODAY, "created_at": "2026-11-10T07:50", "facts": {}, "note_values": {},
                         "plain": "The phone's note.", "source": "plain", "reason": "off"})
    db.commit()
    db.close()
    src.close()


def make_phone_with_battery_rows(path: Path, _demo: Path) -> None:
    """A phone that holds battery rows already: a reading of its own, and recovered rows (from an
    earlier backup, say) that are the backup's, with the same values or with others."""
    db = store.connect(str(path))
    store.add_battery(db, at("2026-11-08T08:00"), 89, False, "sync")     # its own reading in the sync's minute
    db.executemany("INSERT INTO battery_log VALUES (?,?,?,'log-backfill')", [
        ("2026-11-08T08:00:40", None, 0),     # present: the same row, no level on either side
        ("2026-11-08T13:15:07", 80, None),    # conflict: another level
        ("2026-11-08T21:30:30", 100, 1),      # conflict: a level here, none in the backup
        ("2026-11-08T22:00:29", None, 0),     # conflict: no level here, one in the backup
        ("2026-11-09T07:00:05", 90, None),    # conflict: the same level, charging not known here
        ("2026-11-09T07:00", 90, 0),          # the same minute without seconds: a key of its own
    ])
    db.commit()
    db.close()


# ---------------------------------------------------------------- dumping

def dump_source(path: Path, file_name: str) -> dict:
    db = sqlite3.connect(path)
    ddl = [r[0] for r in db.execute("SELECT sql FROM sqlite_master WHERE sql IS NOT NULL ORDER BY rowid")]
    tables = []
    for name, table_sql in db.execute(
            "SELECT name, sql FROM sqlite_master WHERE type='table' ORDER BY rowid").fetchall():
        cols = [[r[1], r[2]] for r in db.execute("SELECT * FROM pragma_table_info(?)", (name,))]
        names = ", ".join(c[0] for c in cols)
        if table_sql and "WITHOUT ROWID" in table_sql.upper():
            pk_cols = [r[1] for r in sorted(
                (r for r in db.execute("SELECT * FROM pragma_table_info(?)", (name,)) if r[5] > 0),
                key=lambda r: r[5],
            )]
            order = ", ".join(pk_cols) if pk_cols else names
        else:
            order = "rowid"
        rows = [[{"blob": v.hex(" ")} if isinstance(v, (bytes, bytearray)) else v for v in r]
                for r in db.execute(f"SELECT {names} FROM {name} ORDER BY {order}")]
        tables.append({"name": name, "columns": cols, "rows": rows})
    version = db.execute("PRAGMA user_version").fetchone()[0]
    db.close()
    return {"file_name": file_name, "ddl": ddl, "user_version": version, "tables": tables}


def dump_phone(path: Path) -> dict:
    db = sqlite3.connect(path)
    have = {r[0] for r in db.execute("SELECT name FROM sqlite_master WHERE type='table'")}
    out = {
        name: [[v.hex(" ") if isinstance(v, (bytes, bytearray)) else v for v in r] for r in db.execute(q)]
        for name, q in PHONE_QUERIES if name in have
    }
    db.close()
    return out


def phone_rows(path: Path) -> dict:
    """The phone database's rows per table, in the layout of dump_source (for the scenario's start)."""
    return dump_source(path, "")["tables"]


# ---------------------------------------------------------------- the golden

SHA_INPUTS = [b"", b"abc", b"a" * 55, b"a" * 56, b"a" * 63, b"a" * 64, b"a" * 65, b"a" * 119, b"a" * 120,
              b"abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq", bytes(range(256)) * 5]


def derived(full: dict, base: dict) -> dict:
    """A source written as its base plus the rows the base does not have (table by table)."""
    tables = []
    for t in full["tables"]:
        old = next((b["rows"] for b in base["tables"] if b["name"] == t["name"]), [])
        extra = [r for r in t["rows"] if r not in old]
        if extra:
            tables.append({"name": t["name"], "columns": t["columns"], "rows": extra})
    return {"file_name": full["file_name"], "from": "demo", "user_version": full["user_version"],
            "extra": tables}


def build() -> dict:
    with tempfile.TemporaryDirectory() as t:
        tmp = Path(t)
        files = {"demo": "ring-2026-11-10.db", "demo_plus": "ring-2026-11-11.db",
                 "demo_same_rows": "ring-2026-11-10-copy.db", "older": "ring-2026-01-05.db",
                 "empty": "ring-2026-11-01.db", "recovered_battery": "ring-2026-11-09.db"}
        paths = {k: tmp / "src" / k / name for k, name in files.items()}
        for p in paths.values():
            p.parent.mkdir(parents=True)
        make_demo(paths["demo"], tmp)
        make_demo_plus(paths["demo_plus"], paths["demo"])
        make_same_rows(paths["demo_same_rows"], paths["demo"])
        make_older(paths["older"])
        make_empty(paths["empty"])
        make_recovered_battery(paths["recovered_battery"])
        full = {k: dump_source(p, files[k]) for k, p in paths.items()}
        sources = {k: full[k] for k in ("demo", "older", "empty", "recovered_battery")}
        sources["demo_plus"] = derived(full["demo_plus"], full["demo"])
        sources["demo_same_rows"] = derived(full["demo_same_rows"], full["demo"])
        assert sources["demo_same_rows"]["extra"] == [] and sources["demo_same_rows"]["user_version"] == 0

        def run(name: str, phone_setup, steps) -> dict:
            phone = tmp / f"phone-{name}.db"
            if phone_setup:
                phone_setup(phone, paths["demo"])
            else:
                store.connect(str(phone)).close()
            before = phone_rows(phone)
            out = []
            for source, now in steps:
                digest_before = sha256_file(paths[source])
                result = reference_import(phone, paths[source], now)
                assert sha256_file(paths[source]) == digest_before, "the source changed"
                after = dump_phone(phone)
                out.append({"source": source, "now": now, "already_imported": result["already_imported"],
                            "counts": result["counts"], "missing_tables": result["missing_tables"],
                            "row_counts": {k: len(v) for k, v in after.items()},
                            "ledger": after["phone_imports"]})
            out[-1]["phone_after"] = after
            return {"name": name, "phone_before": before, "imports": out}

        scenarios = [
            run("empty phone", None, [("demo", "2026-11-16T07:30"), ("demo", "2026-11-16T07:31"),
                                      ("demo_same_rows", "2026-11-16T07:32"), ("demo_plus", "2026-11-16T07:33")]),
            run("phone with rows of its own", make_phone_with_rows,
                [("demo", "2026-11-16T07:30"), ("demo_plus", "2026-11-16T07:40")]),
            run("older schema", None, [("older", "2026-11-16T07:30"), ("older", "2026-11-16T07:31")]),
            run("empty backup", None, [("empty", "2026-11-16T07:30")]),
            run("recovered battery rows, to the second and without a level", None,
                [("recovered_battery", "2026-11-16T07:30")]),
            run("recovered battery rows into a phone that holds some of them", make_phone_with_battery_rows,
                [("recovered_battery", "2026-11-16T07:30"), ("recovered_battery", "2026-11-16T07:31")]),
        ]
    return {
        "about": ABOUT,
        "phone_imports_ddl": PHONE_IMPORTS_DDL,
        "import_kind": IMPORT_KIND,
        "tables": TABLES,
        "required": REQUIRED,
        "optional": OPTIONAL,
        "phone_queries": [[n, q] for n, q in PHONE_QUERIES],
        "sha256_vectors": [[b.hex(), hashlib.sha256(b).hexdigest()] for b in SHA_INPUTS],
        "sources": sources,
        "scenarios": scenarios,
    }


def render(value, indent: int = 0) -> str:
    """JSON with one table row (a list of plain values) per line, keys sorted."""
    pad = " " * indent
    if isinstance(value, dict) and value:
        items = [f'{pad} {json.dumps(k)}: {render(value[k], indent + 1).lstrip()}' for k in sorted(value)]
        out = "{\n" + ",\n".join(items) + "\n" + pad + "}"
    elif isinstance(value, list) and value and not all(isinstance(v, (str, int, float, type(None))) for v in value):
        out = "[\n" + ",\n".join(render(v, indent + 1) for v in value) + "\n" + pad + "]"
    else:
        out = json.dumps(value)
    out = pad + out
    return out + "\n" if indent == 0 else out


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--check", action="store_true", help="exit 1 if the stored golden is out of date")
    args = ap.parse_args()
    text = render(build())
    if args.check:
        return 0 if OUT.read_text() == text else 1
    OUT.parent.mkdir(parents=True, exist_ok=True)
    OUT.write_text(text)
    print(f"wrote {OUT.relative_to(ROOT)}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
