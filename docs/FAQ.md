# Frequently Asked Questions

Plain-English answers about Raavu: estimated storage growth over time, backups and recovery caveats, privacy, supported hardware, and how scores work.

---

## How big will my data grow on the iPhone?

Over **10 full years** of daily wear at default logging settings, the live database on your iPhone is estimated from synthetic protocol simulations to stay around **180 to 250 MB** (about **~18 to 25 MB/year**; smaller than a 1-minute 4K iPhone video, and under 0.2% of a 128 GB phone).

**Synthetic 1-year measurements (`store.py` / `reference/demo_data.py`):**
- **Full-slot synthetic year (30-minute HR):** filling every slot of every sensor (`504` sample rows/day: `96 × 3` 15-minute steps/calories/distance rows, `48` each for HR, HRV, stress, and skin temperature, plus `24` hourly SpO2 rows; `183,960` sample rows/year, plus 365 sleep sessions) gives a **5.83 MB** database after `VACUUM` (**0.57 MB** gzipped). Repeated syncs upsert the same `(kind, ts)` key rather than duplicating rows.
- **Full-slot synthetic year (5-minute HR):** adds `240` HR rows/day (`744` sample rows/day, `271,560` rows/year, ~48% more sample rows) and gives **8.01 MB** after `VACUUM` (**0.79 MB** gzipped).
- **Demo generator (`reference/demo_data.py`, 365 days):** `99,938` sample rows, `365` sleep sessions, and `7,052` stages gives **3.69 MB** after `VACUUM` (**0.61 MB** gzipped). Simulating a year of daily 7-day morning `.full` pulls plus 0 to 2 daytime `.todayOnly` and `.steps` syncs adds `210,970` to `294,190` synthetic binary `BLOB` rows to `raw_packets` (~578 to 806 packets/day at ~65 B/row including `idx_raw_batch`), bringing the 1-year synthetic database to **17.16 to 22.46 MB** after `VACUUM` (**3.03 to 3.84 MB** gzipped).

Separating decoded readings from raw packet storage (which depends on how often you sync), the table below gives synthetic **estimates** for steady daily use at default intervals:

| What is stored | Estimated / year | Estimated / 10 years | Notes |
|---|---:|---:|---|
| **Decoded readings (`samples`)** | ~3.7 to 5.8 MB | ~37 to 58 MB | Up to **504 rows/day** (183,960/year) with every slot filled at 30-minute HR (`3.69 MB` on the 365-day `demo_data.py` simulation). Stored in a `WITHOUT ROWID` table on `(kind, ts)`, so SQLite keeps no duplicate primary-key index and repeated syncs upsert in place. |
| **Raw Bluetooth replies (`raw_packets`)** | ~13.5 to 19 MB | ~135 to 190 MB | Separate from `samples`; grows with sync frequency. Every reply batch is saved verbatim as binary `BLOB`s before decoding (~65 B/row on disk including timestamp, label, batch number, and `idx_raw_batch`). One morning 7-day `.full` pull writes ~580 packet rows (re-reading the ring's 7-day window), and daytime `.todayOnly`/`.steps` syncs add ~100 to 230 rows/day. Raw-packet deduplication is not done: every raw reply is kept (`Promise D1`). |
| **Sleep, battery, sync logs, tags & check-ins** | ~1 MB | ~10 MB | Sleep sessions and stages (~4 MB/10 yr), plus small local JSON files (voice recordings in the dream diary come on top) and the Apple Health export ledger. |
| **Rolling / overwritten caches** | < 50 KB | < 50 KB | `score-revisions.json` keeps only the last 14 days; the widget cache overwrites in place. |
| **Estimated total live storage on iPhone** | **~18 to 25 MB** | **~180 to 250 MB** | Switching heart-rate logging from 30 min (48/day) to 5 min (288/day) adds 240 rows/day (**744 rows/day** total, ~8.0 MB/year for `samples`). Every raw reply is retained without deduplication so `reparse()` can replay history offline exactly as received. |

SQLite stays fast even after 10 years because Today and Trends read indexed date ranges via `(kind, ts)` instead of scanning every row.

---

## I lost my phone or deleted the app. How do I get my history back?

You need a backup from Ring tab > Settings > **Your backups** in a folder that is still there. Its key comes back with iCloud Keychain on the same Apple account; otherwise you need the recovery code you saved. The code opens the copies saved since you have it; earlier ones can still need the key.

1. Install Raavu and open it. On the first screen, tap **I've used Raavu before**.
2. Choose the folder your backups are in. Raavu opens the newest copy it can. If the key isn't on this iPhone, it asks for the recovery code.
3. It says from when to when that copy goes and how many nights are in it. Leave "Go on saving backups in this folder" on if you want new copies to go there too.
4. If the history is yours, tap **Yes, bring it back**. Then set up your ring.

The same is in Settings under **Your backups > Restore from a backup**. Dreams and settings aren't in a backup. Without a backup, the ring still holds its last few days: Raavu asks for about a week of activity, heart rate, HRV and sleep at the first sync, and gets less of temperature and stress. If you lost the phone and have neither the key nor the code, nobody can open the copies, also not the people who make Raavu.

---

## How much space do backups take, and what do they cover?

App folder backups are **separate from the live database** and **separate from Apple's own iPhone iCloud Backup** (which includes app data automatically if you have iCloud Backup turned on in iOS Settings). App folder backups are **off unless you choose a folder** (Ring tab > Settings > **Your backups**).

- **How each backup is made:** on iPhone, Raavu copies `ring.db` using SQLite's online backup API (`sqlite3_backup_init`), checks the copy, compresses it with gzip (~5 to 6x smaller), verifies the archive, and seals it on-device with AES-256-GCM before writing `ring-phone-YYYY-MM-DD.db.gz` into your chosen folder. (The spare Mac script `scripts/backup_db.sh` compacts with `VACUUM INTO` instead.)
- **Estimated size per file:** at the end of Year 1, a single locked backup is roughly **3 to 4 MB** (~30 to 40 MB at Year 10), matching the ~5 to 6x gzip ratio on the 1-year synthetic database with 7-day raw-packet pulls.
- **When backups run:** on iPhone, a backup is written when you first choose a folder, once a day after a sync, while Raavu is open (since 0.7.6, with **Back up once a day** on; after a sync that failed only when there was no backup the day before either), and whenever you tap **Back up now**. None starts in the background, and unchanged days are skipped. For a folder you chose before 0.7.6, the daily one is off until you turn it on, also when you choose the folder again or another one. When the last backup is more than 14 days old, Today says so.
- **Recovery caveats (read before deleting old copies):**
  1. **Requires its encryption key:** a locked `ring-phone-YYYY-MM-DD.db.gz` file opens only with its matching 256-bit key stored in your **iCloud Keychain**, or with the **recovery code** that Raavu shows you after the first copy (since 0.7.6). Save that code somewhere other than the iPhone. It opens the copies saved since you have it. Earlier ones can still need the key, or the earlier code, they were locked with. If iCloud Keychain is turned off, the key stays on that phone only; losing the phone then leaves the copies unreadable for anyone without the code.
  2. **Covers the readings and what you tapped, not everything:** each backup contains your ring database (raw replies, decoded readings, sleep sessions, battery history, and sync runs) and, since 0.7.1, your tags (`day-tags.json`), morning check-ins (`morning-checkins.json`) and experiments (`experiments.json`), and since 0.7.6 the sleep times you corrected (`sleep-times.json`). It does **not** include `dreams.json` and the dream recordings or app settings. Restoring one adds what the phone doesn't have and changes nothing that is there. Raavu 0.7.0 and older can restore the readings from such a backup, without the tags, check-ins and experiments.
  3. **A folder on the iPhone goes with the iPhone:** choose one that is also kept somewhere else. Your backups says when the last copy is still waiting to be uploaded to iCloud. It can say that for iCloud only, not for other services.
- **Old copies:** with **Back up once a day** on, Raavu clears out its own old copies after a backup (since 0.7.6). The newest 7 stay, and one a week for the 8 weeks before them. That is about 15 files, so roughly 45 to 60 MB at the end of Year 1. It deletes a copy only if this phone made it, nobody has changed the file, and a newer copy that stays has everything in it, apart from answers you have changed since, and opens with the same key. In iCloud Drive that newer copy has to be uploaded first; other services don't tell Raavu, so look into their app now and then. Copies from before a restore, from another phone or an earlier install, and the ones kept as `set-aside` stay, and so does everything else in the folder.
- **With the switch off, Raavu deletes nothing there.** Because each file is a full copy of `ring.db` whose size grows with your history, total folder size then depends on how often you tap **Back up now**:
  - **Weekly backups (~52/year):** estimated ~80 to 105 MB in Year 1, ~2.0 to 2.6 GB over 5 years.
  - **Daily backups (365/year):** estimated ~550 to 730 MB in Year 1, ~14 to 18 GB over 5 years (which can outgrow Apple's free 5 GB iCloud tier).

Managing or deleting older snapshots in the Files app is your own choice; keep the key and scope caveats above in mind before removing copies.

---

## Why does Raavu keep raw Bluetooth packets?

The ring itself only holds about **7 days** of history. Saving every raw reply unchanged in `raw_packets` before decoding means that if a future app update improves sleep-stage parsing or adds support for a previously unknown sensor code, Raavu can re-decode your entire history offline (`RingHistory.reparse()` on iPhone or `reference/ring_sync.py --reparse` on the spare Mac sync) with no Bluetooth needed.

---

## Does any of my data leave my iPhone?

No by default. There is no account, no cloud server, and no analytics, and the iPhone app makes no network requests. Data leaves the app only if you explicitly enable or trigger an opt-in feature (aside from iOS's own iCloud Backup if enabled in iOS Settings):

1. **Your backups (off by default):** saves AES-256-GCM-encrypted `ring-phone-YYYY-MM-DD.db.gz` copies of `ring.db`, with your tags, morning check-ins, experiments and corrected sleep times, to a folder you choose, sealed with a 256-bit key stored in your iCloud Keychain. A recovery code that you keep opens the ones saved since you have it, too.
2. **Apple Health (off by default):** writes sleep stages and/or 15-minute steps to Apple Health on the same iPhone when authorized. A second switch, **Show Apple Watch workouts**, also off by default, lets Raavu read from Health. When you open a day's Activity card, it reads that day's workouts with their average and highest heart rate, and shows the ones recorded on an Apple Watch. They stay on the iPhone and Raavu keeps no copy.
3. **Report for your doctor, Share plain data & All your days in one file (manual share only):** generates PDF/FHIR R4 or JSON/CSV files locally and hands them to the iOS share sheet only when you tap **Share report**, **Share plain data** or the button on the **All your days in one file** page.

The morning note the phone writes is always the plain one, from fixed rules (its Apple Intelligence wording was retired in 0.6.0).

Full file-by-file details live in [docs/PRIVACY.md](PRIVACY.md).

---

## Do I need a Mac to use Raavu?

No for daily use. The iPhone app handles Bluetooth sync, scoring, widgets, Apple Health export, encrypted backups, and doctor/plain-data exports completely on its own. Building the iPhone app from source currently requires Xcode on a Mac. The Python code in `reference/` stays in the repository as the executable reference copy that Swift is tested against, plus a frozen spare manual sync (`./raavu pin`, `./raavu sync`).

---

## What happens if I switch to a new ring?

Choosing a different ring in the Ring tab resets device-specific sync state (last sync time, battery reading, and logging confirmation) while keeping all of your historical wellness readings intact, so the next sync performs a fresh full pull from the new ring.

---

## Which smart rings are supported?

- **Colmi R09** (`RT09_V3.1` / `RT09_3.10.22`): tested for daily iPhone sync and the spare Mac sync (sleep, HR, HRV, SpO2, skin temperature, stress, steps, battery).
- **Colmi R02 / R06 / R10 / R12 and compatible Yawell clones**: share the same Colmi UART/V2 protocol family, but are not yet verified on physical hardware.

---

## Are the scores medical advice or Oura's algorithm?

Neither. Raavu is a personal wellness project, not a medical device. Its scores are simple, open, documented estimates. Resting heart rate, HRV, skin temperature, and sleep timing compare against **your own history**, never against population averages. Sleep duration (7 to 9 hours asleep), stage shares (deep and REM), and Activity (10,000 steps) still use fixed targets today and are on the roadmap to move to your own history. Every formula is documented in [docs/SCORES.md](SCORES.md), accuracy limits are in [docs/ACCURACY.md](ACCURACY.md), and the invariants every release must preserve are in [docs/PROMISES.md](PROMISES.md).
