import asyncio, json, sqlite3
from datetime import date, datetime
import pytest
import store, ingest, scores

def mem():
    return store.connect(":memory:")

def test_migration_old_db(tmp_path):
    p = tmp_path / "old.db"
    c = sqlite3.connect(p)
    c.executescript("""CREATE TABLE sync_runs (synced_at TEXT PRIMARY KEY, battery INTEGER, notes TEXT);
    INSERT INTO sync_runs VALUES ('2026-11-13T18:10',13,'{}');
    CREATE TABLE sleep_stages (session TEXT, ts TEXT, stage TEXT, minutes INTEGER);""")
    c.commit(); c.close()
    db = store.connect(p)
    assert db.execute("select status from sync_runs").fetchone()[0] == "ok"
    assert store.synced_ok_since(db, datetime(2026, 11, 13))
    db2 = store.connect(p)  # idempotent
    assert db2

def test_failed_overwrites_ok_same_minute():
    db = mem(); t = datetime(2026, 11, 14, 7, 0, 5)
    store.record_run(db, t, "ok", 50, {})
    store.record_run(db, t.replace(second=40), "failed", None, {"error": "x"})
    assert store.synced_ok_since(db, datetime(2026, 11, 14))  # FAILS if ok run lost

def test_same_minute_hr_merge_loses_data():
    # a no-data reply (0xFF) from one batch wipes another batch merged into same (synced_at,label)
    db = mem()
    good = [bytes([0x15, 0, 1, 30] + [0] * 12), bytes([0x15, 1, 0, 0, 0, 0] + [70] * 9 + [0])]
    nodata = [bytes([0x15, 0xFF] + [0] * 14)]
    store.add_raw(db, datetime(2026, 11, 14, 8, 0), "hr:2026-11-14", good)
    store.add_raw(db, datetime(2026, 11, 14, 8, 0), "hr:2026-11-14", nodata)
    ingest.reparse(db)
    assert db.execute("select count(*) from samples where kind='hr'").fetchone()[0] > 0

def test_reparse_idempotent_with_garbage_and_bad_hex():
    db = mem()
    store.add_raw(db, datetime(2026, 11, 14, 8, 0), "big:spo2", [bytes([0xBC, 0x2A, 0xFF, 0xFF, 0, 0, 1, 2])])
    store.add_raw(db, datetime(2026, 11, 14, 8, 0), "weird", [b"\x01"])
    store.add_raw(db, datetime(2026, 11, 14, 8, 0), "hr:notadate", [bytes(16)])
    a = ingest.reparse(db); b = ingest.reparse(db)
    assert a == b

def test_baseline_nights():
    h = [{"resting_hr": 50, "hrv_night": None, "temp_night": None, "steps": 1}] * 2
    b = scores.baseline(h)
    assert b["nights"] == 2 and b["resting_hr"] is None
    r = scores.readiness_score({"resting_hr": 50}, b, 80, 100)
    assert r["calibrating"] and r["nights"] == 2
    # nights>=3 for hr but hrv only 2 -> calibrating False, no stale msg
    h = [{"resting_hr": 50, "hrv_night": 40, "temp_night": None, "steps": 1}] * 2 + [{"resting_hr": 51, "hrv_night": None, "temp_night": None, "steps": None}]
    b = scores.baseline(h)
    assert b["nights"] == 3 and b["hrv_night"] is None

def test_battery_history_none_and_sort(tmp_path, monkeypatch):
    # backfill reads store.LOG_BATTERY_FILE: point it at 7 synthetic readings
    log = tmp_path / "battery-history.json"
    log.write_text(json.dumps([[f"2026-11-13T{h:02d}:00", 90 - h, None if h % 2 else False]
                               for h in range(7)]))
    monkeypatch.setattr(store, "LOG_BATTERY_FILE", log)
    db = mem()
    store.add_battery(db, datetime(2026, 11, 14, 10, 0, 59), 5, None, "b")
    store.add_battery(db, datetime(2026, 11, 14, 9, 0), 7, True, "a")
    h = store.battery_history(db, datetime(2026, 11, 14, 9, 0, 30))
    assert [x[1] for x in h] == [7, 5]
    h = store.battery_history(db)
    assert [x[2] for x in h] == [True, None]
    assert store.backfill_battery_from_logs(db) == 7  # default path: the (synthetic) history file
    assert store.backfill_battery_from_logs(db) == 0  # running it again adds nothing
    # explicit readings: identical rows collapse into one, and a repeat adds nothing
    assert store.backfill_battery_from_logs(db, [["2026-01-01T09:00", 90, True]] * 7) == 1
    assert store.backfill_battery_from_logs(db, [["2026-01-01T09:00", 90, True]]) == 0

def test_realtime_hr_safe_propagates_and_stops():
    import read_connected as R
    sent = []
    class C:
        async def get_realtime_heart_rate(self): raise ValueError("real")
        async def send_packet(self, p): sent.append(p)
    with pytest.raises(ValueError, match="real"):
        asyncio.run(R.realtime_hr_safe(C()))
    assert sent == [R.STOP_REALTIME_HR]
    class D(C):
        async def get_realtime_heart_rate(self): await asyncio.sleep(5)
        async def send_packet(self, p): raise OSError("gone")
    with pytest.raises(asyncio.TimeoutError):
        asyncio.run(R.realtime_hr_safe(D(), 0.05))

def test_dashboard_last_sync_ignores_failed(tmp_path):
    import build_dashboard as B
    db = mem()
    store.record_run(db, datetime(2026, 11, 14, 7, 0), "ok", 40, {})
    store.record_run(db, datetime(2026, 11, 14, 8, 0), "failed", None, {})
    data = B.build_data(db, date(2026, 11, 14), link_csv=False, now=datetime(2026, 11, 14, 9, 0))
    assert (data["last_sync"], data["last_battery"]) == ("2026-11-14 07:00", 40)
