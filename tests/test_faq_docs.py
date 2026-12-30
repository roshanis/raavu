# SPDX-License-Identifier: MIT
"""Checks for docs/FAQ.md: linked from README, covers storage estimates, backup recovery caveats,
privacy, fixed vs. own-history score scope, and every local markdown link resolves to a real file."""
import re
from datetime import datetime, timedelta
from pathlib import Path

import store

ROOT = Path(__file__).resolve().parent.parent
FAQ = ROOT / "docs" / "FAQ.md"


def test_faq_exists_and_is_linked_from_readme():
    assert FAQ.is_file()
    readme = (ROOT / "README.md").read_text(encoding="utf-8")
    assert "[docs/FAQ.md](docs/FAQ.md)" in readme


def test_faq_covers_storage_backups_privacy_and_scope():
    text = FAQ.read_text(encoding="utf-8")
    lower = text.lower()
    assert "without rowid" in lower
    assert "raw_packets" in text
    assert "sqlite3_backup_init" in text
    assert "ring-phone-YYYY-MM-DD.db.gz" in text
    assert "AES-256-GCM" in text
    # Which old copies Raavu clears out since 0.7.6, and that it is off with the switch (promise D10).
    assert "it deletes a copy only if this phone made it" in lower and "newest 7 stay, and one a week for the 8 weeks" in lower
    assert "with the switch off, raavu deletes nothing there" in lower
    assert "not a medical device" in lower
    assert "your own history" in lower
    # Recovery caveats and accurate scope (Codex & Claude review on PR 69).
    assert "icloud keychain" in lower
    assert "losing the phone then leaves the copies unreadable for anyone without the code" in lower
    assert "recovery code" in lower and "i've used raavu before" in lower and "sleep-times.json" in text
    assert "day-tags.json" in text and "morning-checkins.json" in text and "experiments.json" in text
    assert "icloud backup" in lower
    assert "fixed targets" in lower and "10,000 steps" in lower
    assert "makes no network requests" in lower
    assert "no network code" not in lower
    assert "\u2014" not in text  # repo prose avoids em-dashes


def test_faq_daily_slot_counts_match_store(tmp_path):
    """Fill every sensor slot for one synthetic day through store.upsert_steps / upsert_series
    and verify docs/FAQ.md cites the exact resulting row counts (504 at 30-min HR, 744 at 5-min HR)."""
    def full_day_samples(hr_interval_min: int) -> int:
        db = store.connect(tmp_path / f"day-{hr_interval_min}.db")
        day0 = datetime(2026, 1, 1, 0, 0)
        slots = [(day0 + timedelta(minutes=15 * i), 50 + i, 5, 35) for i in range(96)]
        store.upsert_steps(db, slots)
        hr_rows = [(day0 + timedelta(minutes=hr_interval_min * i), 60 + (i % 20)) for i in range(1440 // hr_interval_min)]
        store.upsert_series(db, "hr", hr_rows)
        for kind, val in (("hrv", 40.0), ("stress", 30.0), ("temp", 36.2)):
            store.upsert_series(db, kind, [(day0 + timedelta(minutes=30 * i), val) for i in range(48)])
        store.upsert_series(db, "spo2", [(day0 + timedelta(hours=i), 97.0) for i in range(24)])
        # Repeated syncs upsert the same (kind, ts) key without adding duplicate rows.
        store.upsert_series(db, "hr", hr_rows)
        count = db.execute("SELECT COUNT(*) FROM samples").fetchone()[0]
        db.close()
        return count

    count_30m = full_day_samples(30)
    count_5m = full_day_samples(5)
    assert count_30m == 504
    assert count_5m == 744

    text = FAQ.read_text(encoding="utf-8")
    assert f"{count_30m} rows/day" in text
    assert f"{count_5m} rows/day" in text
    assert "740 rows/day" not in text and "980 rows/day" not in text


def test_faq_links_resolve():
    text = FAQ.read_text(encoding="utf-8")
    links = re.findall(r"\[[^\]]+\]\(([^)]+)\)", text)
    assert links, "expected doc links in docs/FAQ.md"
    for target in links:
        if target.startswith(("http://", "https://", "#")):
            continue
        rel = target.split("#", 1)[0]
        assert (FAQ.parent / rel).exists(), target
