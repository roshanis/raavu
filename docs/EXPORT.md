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
