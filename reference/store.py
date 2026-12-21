"""SQLite store for ring history (local time, naive ISO timestamps)."""
import json
import math
import os
import time as _time
import sqlite3
import urllib.parse
from pathlib import Path
from datetime import date, datetime, time, timedelta

SCHEMA = """
CREATE TABLE IF NOT EXISTS samples (kind TEXT, ts TEXT, value REAL, PRIMARY KEY (kind, ts)) WITHOUT ROWID;
CREATE TABLE IF NOT EXISTS sleep_sessions (start TEXT PRIMARY KEY, end TEXT, wake_day TEXT);
CREATE TABLE IF NOT EXISTS sleep_stages (session TEXT, ts TEXT, stage TEXT, minutes INTEGER, PRIMARY KEY (session, ts));
CREATE TABLE IF NOT EXISTS raw_packets (id INTEGER PRIMARY KEY, synced_at TEXT, label TEXT, hex TEXT);
CREATE TABLE IF NOT EXISTS sync_runs (synced_at TEXT PRIMARY KEY, battery INTEGER, notes TEXT);
CREATE TABLE IF NOT EXISTS battery_log (ts TEXT, percent INTEGER, charging INTEGER, source TEXT,
                                        PRIMARY KEY (ts, source));
CREATE TABLE IF NOT EXISTS link_log (ts TEXT PRIMARY KEY, linked INTEGER, hid_devices INTEGER);
CREATE TABLE IF NOT EXISTS morning_notes (
  day TEXT PRIMARY KEY,                -- wake day, YYYY-MM-DD
  created_at TEXT NOT NULL,            -- local time of the last write, YYYY-MM-DDTHH:MM
  facts TEXT NOT NULL,                 -- JSON: the "facts" part of the bundle
  note_values TEXT NOT NULL,           -- JSON: {"values": ..., "local": ...}
  plain TEXT NOT NULL,                 -- plain_text(bundle)
  fixed TEXT NOT NULL DEFAULT '',      -- fixed_sentence(bundle), shown under either note
  source TEXT NOT NULL CHECK (source IN ('plain','ai')),
  ai_text TEXT,                        -- accepted reply with values put in; NULL unless source = 'ai'
  reason TEXT NOT NULL,                -- reason code; 'ok' when source = 'ai'
  sent TEXT,                           -- exact stdin handed to the tool, written right BEFORE the child starts
  sent_instructions TEXT,              -- exact note_prompt.txt content handed with it; NULL if none
  sent_at TEXT                         -- local time the child was started, YYYY-MM-DDTHH:MM; NULL if none
);
CREATE TABLE IF NOT EXISTS past_samples (
  kind TEXT, ts TEXT, value REAL,      -- a reading that is no longer the one shown for (kind, ts)
  why TEXT NOT NULL,                   -- 'replaced' (a later sync), 'rebuild' (a re-parse)
  PRIMARY KEY (kind, ts, value)        -- each value once; rows are only ever added
);
CREATE TABLE IF NOT EXISTS past_sleep (
  start TEXT, end TEXT, wake_day TEXT, -- a night that is no longer the one shown
  stages TEXT NOT NULL,                -- its stages as ts|stage|minutes, joined by ';'
  why TEXT NOT NULL,                   -- 'replaced', 'refused' (worse than the stored night), 'rebuild'
  PRIMARY KEY (start, end, stages)
);
"""

INDEXES = """
CREATE INDEX IF NOT EXISTS idx_sleep_wake_day ON sleep_sessions(wake_day);
CREATE INDEX IF NOT EXISTS idx_raw_batch ON raw_packets(batch);
"""

# Battery readings recovered from early text logs live in a LOCAL, git-ignored file
# (archive/battery-history.json: [[iso_ts, percent, charging|null], ...]).
LOG_BATTERY_FILE = Path(__file__).resolve().parent.parent / "archive" / "battery-history.json"


# The database format this code writes and reads, kept in PRAGMA user_version (the phone's
# RingSchema.formatVersion). 0 is every file from before formats were numbered; connect() brings those
# to 1. Raise it here and in Schema.swift together, only with a migration an older version could misread.
FORMAT_VERSION = 1


class NewerFormatError(sqlite3.DatabaseError):
    """The file was saved by a newer version, in a format this code does not know. It was not changed."""

    def __init__(self, found: int):
        super().__init__(f"the ring history was saved by a newer version (format {found}; this version "
                         f"reads up to {FORMAT_VERSION}); nothing was changed")
        self.found = found


class FormatUnknownError(sqlite3.DatabaseError):
    """The file needs recovery and its format could not be read from a private copy (no room for the
    copy, say). It was not opened for writing, so nothing was changed."""

    def __init__(self, reason: str):
        super().__init__(f"the ring history's format could not be read ({reason}); nothing was changed")


def stored_format(db) -> int:
    return db.execute("PRAGMA user_version").fetchone()[0]


def connect(path) -> sqlite3.Connection:
    """Open (and create or bring up to date) the ring database. A file in a newer format is refused
    before it is written to: by _preflight's format check and its look (see there), then again under the
    write lock. Every
    migration and the format number go in one BEGIN IMMEDIATE transaction: a failure leaves the file as
    it was, and a newer version that got there first is never numbered down."""
    # Two opens at once, each holding its look's read lock while it waits for the write lock, would wait for
    # each other. So while the look is held the write lock is asked for without waiting; when it is taken,
    # both connections let go and the whole open starts again, within the 30-second busy timeout.
    deadline = _time.monotonic() + 30.0
    while True:
        look = None
        try:
            look = _preflight(path)
            return _open(path, look)
        except _Retry:
            if _time.monotonic() >= deadline:
                raise sqlite3.OperationalError("database is locked") from None
        finally:
            # Only now: after the read/write connection has closed or stays open. A look that refused a newer
            # file is kept, never closed (see _preflight).
            if look is not None and not any(kept is look for kept in _REFUSED_KEPT):
                look.close()
        _time.sleep(0.05)


class _Retry(Exception):
    """Start the open again: another connection held the write lock while this open held its look's read
    lock, or a -journal appeared or changed between the format check and the look."""


# Read/write connections that refused a newer file and could not be closed safely (no read-only connection
# could be opened beside them): kept, never closed, so closing can't checkpoint or remove a -wal file a newer
# version left. Rare; each holds no lock between statements.
_REFUSED_KEPT: list = []


def _open(path, look=None) -> sqlite3.Connection:
    """`look` is _preflight's read-only connection, inside its read transaction: its read lock is let go only
    once this connection holds the write lock and has checked the format again, so no other writer gets in
    between the two (and none can leave a journal this connection would recover in place)."""
    db = sqlite3.connect(path, timeout=30.0)
    try:
        if db.in_transaction:
            db.commit()
        if look is not None:
            db.execute("PRAGMA busy_timeout = 0")
            try:
                db.execute("BEGIN IMMEDIATE")
            except sqlite3.OperationalError as e:
                if "locked" not in str(e) and "busy" not in str(e):
                    raise
                db.close()  # nothing was written, and the look is still open: no checkpoint
                raise _Retry() from None
            db.execute("PRAGMA busy_timeout = 30000")
        else:
            db.execute("BEGIN IMMEDIATE")
        try:
            _check_format(db)
            if look is not None:
                look.commit()  # the write lock is held and the format passed: the look's read lock can go
            old = db.execute("SELECT sql FROM sqlite_master WHERE name='sleep_stages'").fetchone()
            if old and "PRIMARY KEY (session, ts)" not in old[0]:  # pre-2026-11-14 schema
                db.execute("ALTER TABLE sleep_stages RENAME TO sleep_stages_v1")
            _samples_without_rowid(db, in_transaction=True)
            _run_script(db, SCHEMA)
            cols = [r[1] for r in db.execute("PRAGMA table_info(sync_runs)")]
            if "status" not in cols:  # pre-2026-11-15: only successful runs were recorded
                db.execute("ALTER TABLE sync_runs ADD COLUMN status TEXT DEFAULT 'ok'")
            if "hid_devices" not in [r[1] for r in db.execute("PRAGMA table_info(link_log)")]:
                db.execute("ALTER TABLE link_log ADD COLUMN hid_devices INTEGER")  # pre-positive-control table
            if "batch" not in [r[1] for r in db.execute("PRAGMA table_info(raw_packets)")]:
                db.execute("ALTER TABLE raw_packets ADD COLUMN batch INTEGER")  # NULL for pre-2026-11-15 rows
            _run_script(db, INDEXES)
            if stored_format(db) < FORMAT_VERSION:
                db.execute(f"PRAGMA user_version = {FORMAT_VERSION}")
            db.commit()
        except BaseException:
            db.rollback()
            raise
    except NewerFormatError:
        if look is not None:
            db.close()  # the look is still open, so this is never the last close: no checkpoint
            _REFUSED_KEPT.append(look)  # and the look is never closed
        else:
            _close_without_checkpoint(path, db)
        raise
    except BaseException:
        db.close()
        raise
    return db


def _close_without_checkpoint(path, db) -> None:
    """Close a read/write connection that refused a newer file without checkpointing into the main file or
    removing the -wal file a newer version left (Codex: one that switched the file to WAL after this
    version's look). A read-only connection is opened first, so the read/write one is never the last to
    close; the read-only one can't checkpoint or remove anything when it closes. If that connection can't be
    opened or can't read, `db` is never closed: it is kept in _REFUSED_KEPT for the life of the process."""
    try:
        guard = sqlite3.connect(f"file:{urllib.parse.quote(os.path.abspath(path))}?mode=ro", uri=True, timeout=30.0)
    except sqlite3.Error:
        _REFUSED_KEPT.append(db)
        return
    try:
        guard.execute("PRAGMA user_version").fetchone()
    except sqlite3.Error:
        guard.close()
        _REFUSED_KEPT.append(db)
        return
    db.close()
    guard.close()


def _run_script(db, script: str) -> None:
    """Each statement of `script` with execute(), so none of them commits (executescript would)."""
    statement = ""
    for line in script.splitlines(keepends=True):
        statement += line
        if sqlite3.complete_statement(statement):
            if statement.strip():
                db.execute(statement)
            statement = ""
    if statement.strip():
        db.execute(statement)


def _journal_stamp(path):
    """Whether the -journal exists, and its size and time, to see whether it changed."""
    try:
        st = os.stat(f"{path}-journal")
    except OSError:
        return None
    return (st.st_size, st.st_mtime_ns, st.st_ino)


def _preflight(path):
    """Refuse a newer file before any read/write connection exists, without changing the file.

    1. The format is read without touching the file: a file with no -wal and no -journal beside it (cleanly
       closed) is whole on its own and is read with an immutable open, which creates nothing beside it. A file
       with a -wal or -journal, or a clean one the immutable open can't read, is read from a recovered private
       copy (_probe_copy). A newer file is refused here with nothing new beside it.
    2. The look opens the file, starts a read transaction and checks the format again under the read lock, in
       case another writer got in after step 1. It is returned inside that transaction: _open lets the read
       lock go only once it holds the write lock. The look is a read/write connection with query_only on, as
       in the iPhone app (Apple's SQLite fails another connection's write lock while a read-only one holds the
       read lock). Its first read would recover a hot journal, so just before it the -journal is compared with
       the one step 1 saw: one that appeared or changed starts the open again (_Retry). A look that can't be
       opened is refused (FormatUnknownError).
    3. A look that refuses a newer file is kept, never closed (_REFUSED_KEPT): as a read/write connection,
       its close could checkpoint or remove a -wal file a newer version left. A look that can't read the file
       is closed unread, the private copy is checked again and None is returned."""
    if str(path) == ":memory:" or not os.path.exists(path):
        return None
    real = os.path.realpath(path)  # SQLite names the -wal and -journal after the file a link points to
    journal = _journal_stamp(real)
    checked = False
    if journal is None and not os.path.exists(f"{real}-wal"):
        try:
            whole = sqlite3.connect(f"file:{urllib.parse.quote(real)}?mode=ro&immutable=1", uri=True)
        except sqlite3.Error:
            whole = None
        if whole is not None:
            try:
                _check_format(whole)
                checked = True
            except NewerFormatError:
                raise
            except sqlite3.Error:
                pass  # not readable this way: the private copy decides
            finally:
                whole.close()
    if not checked:
        _probe_copy(path)
    try:
        look = sqlite3.connect(f"file:{urllib.parse.quote(os.path.abspath(path))}?mode=rw", uri=True,
                               timeout=30.0, isolation_level=None)
        look.execute("PRAGMA query_only = ON")
    except sqlite3.Error as e:
        raise FormatUnknownError(type(e).__name__) from e
    if _journal_stamp(real) != journal:
        look.close()  # nothing read yet, so closing changes nothing
        raise _Retry()
    try:
        look.execute("BEGIN")
        _check_format(look)  # the first read takes the read lock, held until _open commits the look
        return look
    except NewerFormatError:
        _REFUSED_KEPT.append(look)
        raise
    except sqlite3.Error:
        look.close()
        _probe_copy(path)
        return None


def _probe_copy(path) -> None:
    """The format of a file that needs recovery, read from a recovered private copy of it and its -wal or
    -journal (regular files, copied by content, so a link never leads back to the original). Raises
    NewerFormatError, or FormatUnknownError when the copy can't be made, opened or read: the original is
    then never opened for writing."""
    import shutil
    import tempfile

    real = os.path.realpath(path)
    try:
        folder = tempfile.TemporaryDirectory(prefix="ring-format-probe-")
    except OSError as e:   # no temporary folder (full, or not a folder)
        raise FormatUnknownError(type(e).__name__) from e
    with folder as tmp:
        copy = os.path.join(tmp, "probe.db")
        try:
            shutil.copyfile(real, copy)
            for side in ("-wal", "-journal"):
                if os.path.exists(f"{real}{side}"):
                    shutil.copyfile(f"{real}{side}", f"{copy}{side}")
            probe = sqlite3.connect(copy, timeout=30.0)
        except (OSError, sqlite3.Error) as e:
            raise FormatUnknownError(type(e).__name__) from e
        try:
            _check_format(probe)
        except NewerFormatError:
            raise
        except sqlite3.Error as e:
            raise FormatUnknownError(type(e).__name__) from e
        finally:
            probe.close()


def _check_format(db) -> None:
    found = stored_format(db)
    if found > FORMAT_VERSION:
        raise NewerFormatError(found)


def _samples_without_rowid(db, in_transaction: bool = False) -> None:
    """Rebuild a samples table from before 2026-12 as WITHOUT ROWID (about a third smaller).

    One transaction: copy, check that every keyed row arrived, then swap. If anything fails the
    old table stays exactly as it was. Rows with a NULL kind or ts (only possible in the old
    table, and never read) are the only ones left out. A samples_v2 left by an older copy of
    this step that stopped part way is empty scaffolding and is replaced."""
    old = db.execute("SELECT sql FROM sqlite_master WHERE type='table' AND name='samples'").fetchone()
    if not old or "WITHOUT ROWID" in old[0].upper():
        return
    if in_transaction:  # connect(): part of its one transaction, which rolls back on any error
        _rebuild_samples(db)
        return
    if db.in_transaction:
        db.commit()
    db.execute("BEGIN IMMEDIATE")
    try:
        _rebuild_samples(db)
        db.commit()
    except BaseException:
        db.rollback()
        raise


def _rebuild_samples(db) -> None:
    db.execute("DROP TABLE IF EXISTS samples_v2")
    db.execute("CREATE TABLE samples_v2 (kind TEXT, ts TEXT, value REAL, PRIMARY KEY (kind, ts)) WITHOUT ROWID")
    db.execute("INSERT INTO samples_v2 (kind, ts, value) "
               "SELECT kind, ts, value FROM samples WHERE kind IS NOT NULL AND ts IS NOT NULL")
    want = db.execute("SELECT COUNT(*) FROM samples WHERE kind IS NOT NULL AND ts IS NOT NULL").fetchone()[0]
    got = db.execute("SELECT COUNT(*) FROM samples_v2").fetchone()[0]
    if want != got:
        raise sqlite3.DatabaseError(f"samples rebuild copied {got} of {want} rows; left as it was")
    db.execute("DROP TABLE samples")
    db.execute("ALTER TABLE samples_v2 RENAME TO samples")


def add_battery(db, ts: datetime, percent: int, charging, source: str) -> None:
    db.execute("INSERT OR REPLACE INTO battery_log VALUES (?,?,?,?)",
               (_iso(ts), percent, None if charging is None else int(bool(charging)), source))
    db.commit()


# Connections that ingest.reparse is replaying into: their writers leave the commit to reparse, so the
# delete and the whole replay are one transaction. Each writer call is a savepoint inside it, so a call
# that fails part way leaves nothing behind, as a live call (its own transaction) and the phone do.
_IN_REPARSE: set[int] = set()


def _reparse_call(db, write) -> int:
    db.execute("SAVEPOINT store_call")
    try:
        n = write()
    except BaseException:
        if db.in_transaction:  # else SQLite already rolled the whole rebuild back
            db.execute("ROLLBACK TO store_call")
            db.execute("RELEASE store_call")
        raise
    db.execute("RELEASE store_call")
    return n


def battery_history(db, since: datetime | None = None):
    rows = db.execute("SELECT ts, percent, charging, source FROM battery_log WHERE ts >= ? ORDER BY ts, source",
                      (_iso(since) if since else "",)).fetchall()
    return [(datetime.fromisoformat(t), p, None if c is None else bool(c), s) for t, p, c, s in rows]


def backfill_battery_from_logs(db, readings=None) -> int:
    """Insert historical readings once (default: the local LOG_BATTERY_FILE);
    returns how many were new."""
    if readings is None:
        readings = json.loads(LOG_BATTERY_FILE.read_text()) if LOG_BATTERY_FILE.exists() else []
    before = db.execute("SELECT COUNT(*) FROM battery_log WHERE source='log-backfill'").fetchone()[0]
    for ts, pct, chg in readings:
        db.execute("INSERT OR IGNORE INTO battery_log VALUES (?,?,?,?)",
                   (ts, pct, None if chg is None else int(chg), "log-backfill"))
    db.commit()
    return db.execute("SELECT COUNT(*) FROM battery_log WHERE source='log-backfill'").fetchone()[0] - before


def record_run(db, ts: datetime, status: str, battery, notes: dict) -> None:
    # Same-minute runs share a key: a failed run must never overwrite a successful one.
    db.execute("INSERT INTO sync_runs (synced_at, battery, notes, status) VALUES (?,?,?,?) "
               "ON CONFLICT(synced_at) DO UPDATE SET battery=excluded.battery, notes=excluded.notes, "
               "status=excluded.status WHERE COALESCE(sync_runs.status,'ok') != 'ok' OR excluded.status = 'ok'",
               (_iso(ts), battery, json.dumps(notes, default=str), status))
    db.commit()


def synced_ok_since(db, since: datetime) -> bool:
    return db.execute("SELECT COUNT(*) FROM sync_runs WHERE synced_at >= ? AND COALESCE(status,'ok')='ok'",
                      (_iso(since),)).fetchone()[0] > 0


def _iso(t: datetime) -> str:
    return t.isoformat(timespec="minutes")


# A newer value for a stored (kind, ts) replaces it, except that a blank (NULL) or zero never replaces
# a real reading: a bad reply must not erase one. A real reading it replaces goes to past_samples.
_KEEP_REPLACED_SQL = ("INSERT OR IGNORE INTO past_samples SELECT kind, ts, value, 'replaced' FROM samples "
                      "WHERE kind = ? AND ts = ? AND COALESCE(value, 0) <> 0 AND COALESCE(?, 0) <> 0 "
                      "AND value IS NOT ?")
_UPSERT_SAMPLE_SQL = ("INSERT INTO samples VALUES (?,?,?) ON CONFLICT (kind, ts) DO UPDATE "
                      "SET value = excluded.value "
                      "WHERE COALESCE(excluded.value, 0) <> 0 OR COALESCE(samples.value, 0) = 0")


def _series_rows(db, kind: str, rows) -> int:
    if not rows:
        return 0
    norm = [(_iso(t), v) for t, v in rows]
    if len({ts for ts, _ in norm}) == len(norm):
        db.executemany(_KEEP_REPLACED_SQL, [(kind, ts, v, v) for ts, v in norm])
        db.executemany(_UPSERT_SAMPLE_SQL, [(kind, ts, v) for ts, v in norm])
    else:
        for ts, v in norm:
            db.execute(_KEEP_REPLACED_SQL, (kind, ts, v, v))
            db.execute(_UPSERT_SAMPLE_SQL, (kind, ts, v))
    return len(rows)


def upsert_series(db, kind: str, rows, commit=True) -> int:
    if id(db) in _IN_REPARSE:
        return _reparse_call(db, lambda: _series_rows(db, kind, rows))
    if not commit:  # part of the caller's own transaction
        return _series_rows(db, kind, rows)
    with db:  # one transaction: a reply that fails part way leaves none of its readings behind
        return _series_rows(db, kind, rows)


def _steps_rows(db, rows) -> int:
    for k, idx in (("steps", 1), ("calories", 2), ("distance", 3)):
        # Calories is None when the reply's header was lost: leave the slot's stored calories alone.
        _series_rows(db, k, [(r[0], r[idx]) for r in rows if r[idx] is not None])
    return len(rows)


def upsert_steps(db, rows) -> int:
    if id(db) in _IN_REPARSE:
        return _reparse_call(db, lambda: _steps_rows(db, rows))
    with db:  # one transaction for all three kinds
        return _steps_rows(db, rows)


def night_stages_text(db, start: str) -> str:
    """A stored night's stages as one text (past_sleep.stages): ts|stage|minutes, joined by ';'."""
    return ";".join(f"{ts}|{stage}|{mins}" for ts, stage, mins in db.execute(
        "SELECT ts, stage, minutes FROM sleep_stages WHERE session=? ORDER BY ts", (start,)))


def stored_night(db, start: str):
    """(start, end, wake_day, stages text) of a stored night, or None."""
    row = db.execute("SELECT start, end, wake_day FROM sleep_sessions WHERE start=?", (start,)).fetchone()
    return None if row is None else (*row, night_stages_text(db, start))


# A night sent again replaces the stored nights it overlaps, unless it is more than this many minutes
# shorter than the longest of them: then it is a cut-off copy, the stored nights stay, and the new
# copy goes to past_sleep as 'refused'.
NIGHT_DROP_LIMIT_MINUTES = 30


def _night_minutes(start: str, end: str, db) -> int:
    if len(start) == 16 and len(end) == 16:
        try:
            dt_s = datetime.fromisoformat(start)
            dt_e = datetime.fromisoformat(end)
            if dt_s.tzinfo is None and dt_e.tzinfo is None:
                return int((dt_e - dt_s).total_seconds() // 60)
        except ValueError:
            pass
    return db.execute("SELECT CAST(ROUND((julianday(?) - julianday(?)) * 1440) AS INTEGER)", (end, start)).fetchone()[0]


def _new_night(sid: str, s) -> tuple:
    """The new night as stored_night would read it back: stage starts filled in, last copy of a start wins."""
    stages, t = {}, s["start"]
    for ts, stage, mins in s["stages"]:
        ts = ts or t
        stages[_iso(ts)] = (stage, mins)
        t = ts + timedelta(minutes=mins)
    text = ";".join(f"{ts}|{stage}|{mins}" for ts, (stage, mins) in sorted(stages.items()))
    return (sid, _iso(s["end"]), s["end"].date().isoformat(), text)


def keep_past_night(db, night, why: str) -> None:
    """Adds a night (stored_night's tuple) to past_sleep; a night already there keeps its first reason."""
    db.execute("INSERT OR IGNORE INTO past_sleep VALUES (?,?,?,?,?)", (*night, why))


def _upsert_sleep_rows(db, sessions) -> int:
    for s in sessions:
        sid = _iso(s["start"])
        end_iso = _iso(s["end"])
        stale = [r[0] for r in db.execute(
            "SELECT start FROM sleep_sessions WHERE start = ? OR (start < ? AND end > ?)",
            (sid, end_iso, sid))]
        replaced = [stored_night(db, old) for old in stale]
        incoming = _new_night(sid, s)
        if len(stale) == 1 and replaced == [incoming]:
            continue
        new_len = _night_minutes(sid, end_iso, db)
        if any(_night_minutes(n[0], n[1], db) - new_len > NIGHT_DROP_LIMIT_MINUTES for n in replaced):
            keep_past_night(db, incoming, "refused")
            continue
        for old in stale:
            db.execute("DELETE FROM sleep_stages WHERE session=?", (old,))
            db.execute("DELETE FROM sleep_sessions WHERE start=?", (old,))
        db.execute("INSERT OR REPLACE INTO sleep_sessions VALUES (?,?,?)",
                   (sid, end_iso, s["end"].date().isoformat()))
        stage_rows = []
        t = s["start"]
        for ts, stage, mins in s["stages"]:
            ts = ts or t
            stage_rows.append((sid, _iso(ts), stage, mins))
            t = ts + timedelta(minutes=mins)
        if stage_rows:
            db.executemany("INSERT OR REPLACE INTO sleep_stages VALUES (?,?,?,?)", stage_rows)
        # Each night it replaced is kept in past_sleep, unless the new copy is the same night again.
        now = stored_night(db, sid)
        for night in replaced:
            if night != now:
                keep_past_night(db, night, "replaced")
    return len(sessions)


def upsert_sleep(db, sessions) -> int:
    """The ring re-sends recent nights on every sync, sometimes with a revised
    start/end, so a new session replaces any stored session it overlaps or that has
    the same start, with all of that session's stages. Each night it replaces is
    kept in past_sleep, unless the new copy is the same night again. A copy more than
    NIGHT_DROP_LIMIT_MINUTES shorter than a night it would replace is refused (kept
    in past_sleep only), so a cut-off copy never erases a whole night."""
    if id(db) in _IN_REPARSE:
        return _reparse_call(db, lambda: _upsert_sleep_rows(db, sessions))
    with db:
        return _upsert_sleep_rows(db, sessions)


def add_raw(db, synced_at: datetime, label: str, packets) -> int:
    """Store one reply batch verbatim, every time, as binary BLOBs (half the size of the
    spaced hex text older rows hold; readers take both). Each call gets its own batch
    number so --reparse replays batches exactly as they were received. A reply identical
    to the one before is stored too: when the ring said it, and how often, is part of the record."""
    raw_bytes = [bytes(p) for p in packets]
    if not db.in_transaction:
        db.execute("BEGIN IMMEDIATE")
    with db:
        batch = db.execute("SELECT COALESCE(MAX(batch), 0) + 1 FROM raw_packets").fetchone()[0]
        db.executemany("INSERT INTO raw_packets (synced_at,label,hex,batch) VALUES (?,?,?,?)",
                       [(_iso(synced_at), label, sqlite3.Binary(p), batch) for p in raw_bytes])
    return batch


def series(db, kind: str, start: datetime, end: datetime):
    rows = db.execute("SELECT ts, value FROM samples WHERE kind=? AND ts>=? AND ts<? ORDER BY ts",
                      (kind, _iso(start), _iso(end))).fetchall()
    return [(datetime.fromisoformat(t), v) for t, v in rows]


def sleep_window_for_day(db, d: date):
    """(start, end) of the longest sleep session that ended on day d, without reading stages."""
    row = db.execute("SELECT start, end FROM sleep_sessions WHERE wake_day=? "
                     "ORDER BY julianday(end)-julianday(start) DESC LIMIT 1", (d.isoformat(),)).fetchone()
    if not row:
        return None
    return datetime.fromisoformat(row[0]), datetime.fromisoformat(row[1])


def sleep_for_day(db, d: date):
    """Longest sleep session that ended on day d."""
    row = db.execute("SELECT start, end FROM sleep_sessions WHERE wake_day=? "
                     "ORDER BY julianday(end)-julianday(start) DESC LIMIT 1", (d.isoformat(),)).fetchone()
    if not row:
        return None
    st = db.execute("SELECT ts, stage, minutes FROM sleep_stages WHERE session=? ORDER BY ts", (row[0],)).fetchall()
    return {"start": datetime.fromisoformat(row[0]), "end": datetime.fromisoformat(row[1]),
            "stages": [(datetime.fromisoformat(t), s, m) for t, s, m in st]}


def _mean(xs):
    return sum(xs) / len(xs) if xs else None


def _body(xs):
    """The readings a night's average may use: real numbers above 0 (promise S6). A 0, a negative or a
    not-a-number reading is a missing one, so it can never pull the night's average down."""
    return [v for v in xs if isinstance(v, (int, float)) and not isinstance(v, bool) and math.isfinite(v) and v > 0]


def _robust_resting_hr(values: list[float]) -> float | None:
    """Overnight resting heart rate: median of the lowest 3 valid readings (protects against a
    single loose-fit low spike), falling back to the mean of 2 or the sole reading when fewer."""
    valid = sorted(_body(values))
    if not valid:
        return None
    if len(valid) >= 3:
        return valid[1]
    if len(valid) == 2:
        return (valid[0] + valid[1]) / 2.0
    return valid[0]


def day_metrics(db, d: date) -> dict:
    day0 = datetime.combine(d, time())
    sl = sleep_for_day(db, d)
    n0, n1 = (sl["start"], sl["end"]) if sl else (day0, day0 + timedelta(hours=7))
    steps = series(db, "steps", day0, day0 + timedelta(days=1))
    per_hour: dict[int, float] = {}
    for t, v in steps:
        per_hour[t.hour] = per_hour.get(t.hour, 0) + v
    night_hr = [v for _, v in series(db, "hr", n0, n1)]
    dist = series(db, "distance", day0, day0 + timedelta(days=1))
    return {  # None = no data (not zero)
        "date": d.isoformat(),
        "steps": int(sum(v for _, v in steps)) if steps else None,
        "distance_m": int(sum(v for _, v in dist)) if dist else None,
        "active_hours": sum(1 for v in per_hour.values() if v >= 250) if steps else None,
        "resting_hr": _robust_resting_hr(night_hr),
        "hrv_night": _mean(_body([v for _, v in series(db, "hrv", n0, n1)])),
        "temp_night": _mean(_body([v for _, v in series(db, "temp", n0, n1)])),
        "spo2_night": _mean(_body([v for _, v in series(db, "spo2", n0, n1)])),
        "stress_day": _mean([v for _, v in series(db, "stress", day0, day0 + timedelta(days=1))]),
        "sleep": sl,
    }


NOTE_COLUMNS = ("day", "created_at", "facts", "note_values", "plain", "fixed", "source",
                "ai_text", "reason", "sent", "sent_instructions", "sent_at")
_NOTE_JSON = ("facts", "note_values")


def save_note(db, row: dict) -> None:
    """INSERT OR REPLACE today's morning note with every column, then commit.
    facts and note_values may be dicts (stored as JSON) or JSON text. day may be a
    date. created_at defaults to the local time now. Missing optional columns are NULL
    (fixed: ""). Rejected replies and tool output are never passed here."""
    unknown = set(row) - set(NOTE_COLUMNS)
    if unknown:
        raise ValueError(f"unknown morning_notes columns: {sorted(unknown)}")
    r = {c: row.get(c) for c in NOTE_COLUMNS}
    if isinstance(r["day"], date):
        r["day"] = r["day"].isoformat()
    if r["created_at"] is None:
        r["created_at"] = _iso(datetime.now())
    if r["fixed"] is None:
        r["fixed"] = ""
    for c in _NOTE_JSON:
        if r[c] is not None and not isinstance(r[c], str):
            r[c] = json.dumps(r[c])
    with db:
        db.execute(f"INSERT OR REPLACE INTO morning_notes ({','.join(NOTE_COLUMNS)}) "
                   f"VALUES ({','.join('?' * len(NOTE_COLUMNS))})", [r[c] for c in NOTE_COLUMNS])


def note_for_day(db, day: date) -> dict | None:
    """The morning_notes row for `day` as a dict (facts and note_values parsed from JSON), or None."""
    got = db.execute(f"SELECT {','.join(NOTE_COLUMNS)} FROM morning_notes WHERE day=?",
                     (day.isoformat() if isinstance(day, date) else day,)).fetchone()
    if got is None:
        return None
    r = dict(zip(NOTE_COLUMNS, got))
    for c in _NOTE_JSON:
        r[c] = json.loads(r[c])
    return r


class no_deletes:
    """While active, any DELETE on samples or raw_packets aborts (TEMP triggers,
    this connection only). Upserts on the same (kind, ts) still work: REPLACE
    conflict resolution doesn't fire delete triggers (recursive_triggers is off).
    The live sync runs inside this, so it can only ever add or update data."""

    TABLES = ("samples", "raw_packets")

    def __init__(self, db):
        self.db = db

    def __enter__(self):
        self.db.execute("PRAGMA recursive_triggers = OFF")
        for t in self.TABLES:
            self.db.execute(f"CREATE TEMP TRIGGER IF NOT EXISTS guard_{t} BEFORE DELETE ON main.{t} "
                            f"BEGIN SELECT RAISE(ABORT, 'sync may not delete from {t}'); END")
        return self.db

    def __exit__(self, *exc):
        for t in self.TABLES:
            self.db.execute(f"DROP TRIGGER IF EXISTS temp.guard_{t}")
        return False


def integrity_ok(db) -> bool:
    return db.execute("PRAGMA integrity_check").fetchone()[0] == "ok"


LINK_CSV = Path.home() / "Library" / "Application Support" / "colmi-ring" / "link_log.csv"


def import_link_csv(db, path=None) -> int:
    """Copy the link logger's CSV (ts,linked) into link_log; idempotent."""
    path = Path(path or globals()["LINK_CSV"])  # looked up at call time (tests patch it)
    if not path.exists():
        return 0
    rows = []
    for line in path.read_text().splitlines():
        parts = [x.strip() for x in line.split(",")]
        if len(parts) < 2 or parts[1] not in ("0", "1", ""):
            continue
        try:
            datetime.fromisoformat(parts[0])
        except ValueError:
            continue
        devices = int(parts[2]) if len(parts) > 2 and parts[2].isdigit() else None
        rows.append((parts[0], int(parts[1]) if parts[1] else None, devices))
    with db:
        db.executemany("INSERT OR IGNORE INTO link_log VALUES (?,?,?)", rows)
    return len(rows)


def link_samples(db, since: datetime):
    return [(datetime.fromisoformat(t), v) for t, v in
            db.execute("SELECT ts, linked FROM link_log WHERE ts >= ? ORDER BY ts", (_iso(since),))]
