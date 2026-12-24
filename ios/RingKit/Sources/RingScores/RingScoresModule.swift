// RingScores: daily scores, insights, the vitals baseline, the battery projection and the plain
// morning note. Source of truth: scores.py (with build_dashboard.day_baseline, battery_stats.py and
// note_facts.py for those parts). Pure functions over plain structs: the app reads `DayMetrics`
// from its database and passes them in. No network, no clock, no database access here.
