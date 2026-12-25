# Plain data export

The iPhone app can make two plain files of your daily numbers for a spreadsheet or an AI tool you choose. They are made on the phone from the same days as the report for your doctor, and they leave
the phone only if you share them yourself. The app sends them nowhere.

Code: `ios/RingKit/Sources/RingReport/DataExport.swift`. Tests: `DataExportTests`.

## What is never in them

- No name (the name you can type for the doctor's report is not written).
- No ring name, Bluetooth address, device identifier or file identifier.
- No raw readings: one row per day only.

## Limits

- At most **90 days** (the longest report), oldest first, one row per calendar day, with or without data.
- Each file is refused above **256 KB** (a 90-day file is about 25 KB).

## Format, version 1

Two files with the same rows: `Ring data <first day> to <last day>.json` and `... .csv`.

The JSON file:

| Key | Meaning |
|---|---|
| `format` | Always `"raavu-daily-export"` |
| `version` | `1`. A change that renames, removes or changes the meaning of a field gets a new version; a field added at the end of a row does not |
| `made` | When the file was made, phone's local time, `YYYY-MM-DDTHH:MM` |
| `first_day`, `last_day` | The days covered, `YYYY-MM-DD` |
| `notes` | Short sentences on what the numbers are |
| `units` | The unit of each number field |
| `days` | One object per day, with the fields below in this order |

The CSV file has a header row with the same field names, then one line per day. A missing reading is `null`
in JSON and an empty cell in CSV. It never means zero.

| Field | Unit | Meaning |
|---|---|---|
| `date` | | The calendar day, `YYYY-MM-DD`. Night values belong to the night that ended on this day |
| `bed_start`, `bed_end` | | The night's start and end, local time `YYYY-MM-DDTHH:MM`: the ring's sleep record, or the times you corrected (`docs/SCORES.md`, "Corrected sleep times"); only for a night of 3 to 16 hours |
| `time_in_bed_min` | min | Minutes from `bed_start` to `bed_end`, including time awake |
| `resting_hr_bpm` | beats/minute | Resting heart rate for the night: the median of its lowest 3 valid readings (`docs/SCORES.md`), whole number |
| `hrv_ms` | ms | Mean of the ring's own night HRV values, 1 decimal |
| `spo2_pct` | % | Mean of the ring's own night SpO2 estimates, 1 decimal |
| `skin_temp_c` | °C | Mean night skin temperature, 2 decimals |
| `steps` | steps/day | Steps from midnight to midnight |

These are wellness estimates from a consumer ring, not medical measurements (see `docs/ACCURACY.md`).

# All your days in one file

Ring tab > Settings > Your data > **All your days in one file** makes one CSV file with a row for every calendar day from the
first day with a reading to today. Any spreadsheet opens it, and it can be read as plain text without Raavu. It has no limit of
days or size, unlike the plain data export above: ten years are about half a megabyte (promise D6 in `docs/PROMISES.md`).

Code: `ios/RingKit/Sources/RingReport/AllDaysExport.swift` (the file), `ios/RingDiary/RingDiary/AllDaysPage.swift` (the page).
Tests: `AllDaysExportTests`, `FirstDayTests`, `AllDaysWordingTests`, `tests/test_all_days_export.py`.

## What stays true

- **It stays readable without the app.** It is plain text, and the meaning of every column is written in the file itself.
- **Old files keep opening.** Columns are never renamed, removed, moved or given another meaning. New ones go at the end of the row. `AllDaysExportTests.testTheColumnsStayAndOnlyGrowAtTheEnd` holds the list.
- **It leaves the phone only when you share it.** The app asks for Face ID, Touch ID or the passcode, makes the file, opens the share sheet and removes its copy when the sheet closes. Privacy mode has to be off.

## The file, layout 1

`Raavu all days to <last day>.csv`: ASCII text (a tag from a newer Raavu that this one doesn't know is written as it is, in UTF-8), commas between cells, CRLF line ends. First the column names, then one row per day (oldest first, days without a reading too), then one empty line, then the explanation. A program reads up to the empty line. An empty cell means no reading or no score, never zero. A night under 3 hours or over 16 hours has no sleep times and no minutes in it; its other readings and its scores are there.

The columns `date` to `steps` that are also in the plain data export above have the same names, rounding and rules, except that `bed_start` and `bed_end` have a space where the plain data export has a `T` (`YYYY-MM-DD HH:MM`), so that a spreadsheet reads them as times. The others:

| Column | Meaning |
|---|---|
| `asleep_min`, `light_min`, `deep_min`, `rem_min`, `awake_min` | Minutes per sleep stage as the ring estimates them; `asleep_min` is light, deep and REM together |
| `stress` | The ring's own stress value over the day, 1 to 100; empty when the ring gave none |
| `distance_m` | Distance walked, in metres |
| `active_hours` | Hours of the day with at least 250 steps |
| `sleep_score`, `readiness_score`, `activity_score` | Raavu's scores (`docs/SCORES.md`), worked out again by the version that makes the file |
| `tags` | The Daily tags tapped for the day, with `; ` between them ("Late meal; Alcohol"); "Nothing to tag" when that was tapped; a tag this Raavu doesn't know by its stored name |
| `felt` | The answer to the Morning check-in |
| `tag_amounts` | Since 0.7.1: how much or how late, for a tag that a personal experiment asked about, with `; ` between them ("Alcohol: 3 or more; Late meal: No") |

## What is not in it

- No name, ring name, Bluetooth address or identifier.
- The single readings through the day (heart rate every few minutes and the like). They are in the phone's backups: `ring.db`, an SQLite database.
- Dreams. They stay on the Dream diary page.
- Days before 2020: they come from a ring whose clock was never set.
