#!/bin/bash
# Screenshots of Raavu in the iOS Simulator, with sample data only (never a real ring).
# Runs on a Mac in the screenshots job of .github/workflows/ci.yml:
#     tools/ios_screenshots.sh OUTPUT_FOLDER
# With NIGHT_ENDS set (for example NIGHT_ENDS="06:10 06:30 06:50 07:10") it takes only the Last night
# screen, in the light look, once per time: night-end-0610.png and so on, each from its own sample files
# whose night ends at that time (tools/make_screenshot_data.py --night-end). No other shot is taken.
# With MOMENTS set (MOMENTS=1) it takes only Today at the four moments of the day (TodayMoment), dark
# and light: 15-moment-morning-dark.png and so on. The full run takes them too. ARRIVALS="1 3 4.5" chooses the moments of
# what flies into each one's first number, in seconds (15b-arrival-…).
set -euo pipefail
OUT="${1:-screenshots}"
mkdir -p "$OUT"
WORK_TMP=""
if [ -n "${RUNNER_TEMP:-}" ]; then
  WORK="$RUNNER_TEMP/ring-diary-shots"
else
  # An explicit template: macOS mktemp -d alone may ignore TMPDIR.
  WORK_TMP="$(mktemp -d "${TMPDIR:-/tmp}/ring-diary-shots.XXXXXX")"
  WORK="$WORK_TMP/ring-diary-shots"
  # "|| true": a folder that cannot be removed must not change how the script ends.
  trap '[ -z "$WORK_TMP" ] || rm -rf "$WORK_TMP" || true' EXIT
fi
mkdir -p "$WORK"

# The newest iOS runtime's largest iPhone, as far as its name tells. simctl names a device and gives no
# screen size, so the size is read from the name: a Max before a Plus, an Air, a Pro and a plain iPhone,
# and a mini or an SE last. Of two with the same word the newer generation is taken, so the pick never
# depends on the order of the list. (The word counts before the generation, so an older Pro is taken
# before a newer plain iPhone.)
UDID=$(xcrun simctl list devices available -j | python3 -c '
import json, re, sys
SIZES = ["Pro", "Air", "Plus", "Max"]   # from smaller to larger; a name with none of them is a plain iPhone
rows = []
for rt, devs in json.load(sys.stdin)["devices"].items():
    m = re.search(r"iOS-(\d+)-(\d+)", rt)
    if not m:
        continue
    for d in devs:
        if d["name"].startswith("iPhone"):
            words = re.findall(r"[A-Za-z]+|\d+", d["name"])
            size = max([SIZES.index(w) + 1 for w in words if w in SIZES] + [0])
            small = "mini" in words or "SE" in words
            gen = re.search(r"iPhone\s+(\d+)", d["name"])
            rank = (int(m[1]), int(m[2]), not small, size, int(gen[1]) if gen else 0, d["name"])
            rows.append((rank, d["udid"], d["name"], rt))
if not rows:
    sys.exit("no available iPhone simulator found")
rows.sort()
print(rows[-1][1]); print(rows[-1][2], rows[-1][3], file=sys.stderr)')
echo "simulator: $UDID"

xcodebuild -project ios/RingDiary/RingDiary.xcodeproj -scheme RingDiary -configuration Debug \
  -destination "id=$UDID" -derivedDataPath "$WORK/dd" CODE_SIGNING_ALLOWED=NO -quiet build
APP="$WORK/dd/Build/Products/Debug-iphonesimulator/RingDiary.app"
BUNDLE="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$APP/Info.plist")"   # as this Mac's settings make it
# The embedded widget first, then the app that holds it, so no nested code is left unsigned.
codesign --force --sign - "$APP/PlugIns/RingWidget.appex"
codesign --force --sign - "$APP"

xcrun simctl boot "$UDID" || true
xcrun simctl bootstatus "$UDID" -b
# Sets the status-bar clock for a moment shot. simctl refused "3:00" in one run and a full ISO time with
# an offset in the next ("Invalid, non-ISO date/time string"), so try several spellings, say which one
# worked, and carry on without a clock rather than lose the rest of the pictures.
bar_clock() {
  local h="${1%%:*}" m="${1#*:}" day
  day="$(date +%F)"
  for t in "$1" "$(printf '%02d:%s' "$((10#$h))" "$m")" "$(printf '%sT%02d:%s:00Z' "$day" "$((10#$h))" "$m")" \
           "$(printf '%sT%02d:%s:00.000Z' "$day" "$((10#$h))" "$m")"; do
    if xcrun simctl status_bar "$UDID" override --time "$t" 2>/dev/null; then echo "status bar clock: $t"; return 0; fi
  done
  echo "warning: simctl took no spelling of $1 for the status bar clock" >&2
}
# 08:15: the app's sample mode pretends it is 08:15 too (DashboardDates.fixedNow), so the "now" line and
# "In progress" agree with the clock in the status bar.
xcrun simctl status_bar "$UDID" override --time "8:15" --batteryState charged --batteryLevel 100 \
  --cellularMode active --cellularBars 4 --wifiMode active --wifiBars 3
xcrun simctl install "$UDID" "$APP"
# A freshly booted Simulator shows a system notification banner for a few seconds: let it go first.
sleep 30

shot() {   # shot NAME [SCREEN] [ARGUMENTS]: launch, wait for it to settle, take a picture
  if [ -n "${DEMO:-}" ]; then
    SIMCTL_CHILD_RING_DIARY_DEMO_FILE="$DEMO" SIMCTL_CHILD_RING_DIARY_DEMO_SCREEN="${2:-}" \
      SIMCTL_CHILD_RING_DIARY_DEMO_DB="${DEMO_DB:-}" \
      xcrun simctl launch --terminate-running-process "$UDID" "$BUNDLE" "${@:3}" >/dev/null
  else
    xcrun simctl launch --terminate-running-process "$UDID" "$BUNDLE" >/dev/null
  fi
  sleep 6
  xcrun simctl io "$UDID" screenshot "$OUT/$1.png"
  # A shot taken before the app's first frame is blank (07 light and 15 night light in run 657): wait and
  # take it again, twice at most, then say so and carry on with the rest.
  # Each picture is checked once: a good first shot costs one check.
  local tries=0
  while python3 -I tools/blank_shot.py "$OUT/$1.png"; do
    if [ "$tries" -ge 2 ]; then echo "warning: $1 is still blank" >&2; break; fi
    tries=$((tries + 1))
    echo "$1 was blank, taking it again ($tries)"
    sleep 6
    xcrun simctl io "$UDID" screenshot "$OUT/$1.png"
  done
}

# moment_shots LOOK: Today at the four moments of the day (TodayMoment). The afternoon and the evening
# have their own sample database, synced at 14:02 and 20:18 (the same times as RingSyncModel.loadDemo
# for these screens), so their steps are that hour's and not the morning's. The evening's night also ends
# at 07:42, so last night's bedtime is late and the "Tonight" card shows (TonightBedtime.line hides it
# when the note says "earlier" and the time is not earlier than last night's). Needs DATA, PY and DEMO.
moment_shots() {
  local day="$(date +%F)"
  if [ ! -e "$DATA/sample-moment-day.db" ]; then
    "$PY" tools/make_screenshot_data.py --day "$day" --out "$DATA/sample-moment-day.json" \
      --db "$DATA/sample-moment-day.db" --sync 14:02
    "$PY" tools/make_screenshot_data.py --day "$day" --out "$DATA/sample-moment-evening.json" \
      --db "$DATA/sample-moment-evening.db" --sync 20:18 --night-end 07:42
  fi
  for pair in morning=8:15 day=14:10 evening=20:30 night=3:00; do
    bar_clock "${pair#*=}"
    local held seconds
    case "${pair%%=*}" in
      morning) DEMO_DB="$DATA/sample-ring.db"; seconds=3.2 ;;
      day) DEMO_DB="$DATA/sample-moment-day.db"; seconds=3.4 ;;
      evening) DEMO_DB="$DATA/sample-moment-evening.db"; seconds=3.8 ;;
      *) DEMO_DB="$DATA/sample-ring.db"; seconds=12 ;;
    esac
    shot "15-moment-${pair%%=*}-$1" "moment-${pair%%=*}"
    # What flies into its first number (Arrival), held still a while after it began.
    for held in ${ARRIVALS:-$seconds}; do
      shot "15b-arrival-${pair%%=*}-$held-$1" "moment-${pair%%=*}" -demo.arrival "$held"
    done
  done
}

finish() {   # stop the app, then smaller copies, easy to send on
  xcrun simctl terminate "$UDID" "$BUNDLE" || true
  mkdir -p "$OUT/small"
  for f in "$OUT"/*.png; do
    [ -e "$f" ] || continue
    sips -Z 1200 "$f" --out "$OUT/small/$(basename "$f")" >/dev/null
  done
  ls -l "$OUT" "$OUT/small"
}

if [ -n "${DOCTOR_REPORT:-}" ]; then
  # Only the Report for your doctor page (sample mode opens the Ring tab, scrolls to the row and opens the
  # page in a sheet), light and dark. The page then scrolls down by itself after 4 s, so each "-later" shot
  # shows Share report and the note under it.
  PY="${PYTHON:-$(command -v python || command -v python3)}"
  DATA="$(xcrun simctl get_app_container "$UDID" "$BUNDLE" data)/Documents"
  mkdir -p "$DATA"
  "$PY" tools/make_screenshot_data.py --day "$(date +%F)" --out "$DATA/sample-today.json" --db "$DATA/sample-ring.db"
  for look in light dark; do
    xcrun simctl ui "$UDID" appearance "$look"
    DEMO="$DATA/sample-today.json" DEMO_DB="$DATA/sample-ring.db" shot "11d-doctor-report-$look" doctor-report
    sleep 10
    xcrun simctl io "$UDID" screenshot "$OUT/11d-doctor-report-$look-later.png"
  done
  finish
  exit 0
fi

if [ -n "${MOMENTS:-}" ]; then
  # Today at the four moments of the day (TodayMoment), in both appearances: MOMENTS=1 tools/ios_screenshots.sh
  PY="${PYTHON:-$(command -v python || command -v python3)}"
  DATA="$(xcrun simctl get_app_container "$UDID" "$BUNDLE" data)/Documents"
  mkdir -p "$DATA"
  "$PY" tools/make_screenshot_data.py --day "$(date +%F)" --out "$DATA/sample-today.json" --db "$DATA/sample-ring.db"
  DEMO="$DATA/sample-today.json"
  for look in dark light; do
    xcrun simctl ui "$UDID" appearance "$look"
    moment_shots "$look"
  done
  finish
  exit 0
fi

if [ -n "${NIGHT_ENDS:-}" ]; then
  # The night charts' time axis at several wake-up times: the Last night screen only, light look.
  PY="${PYTHON:-$(command -v python || command -v python3)}"
  xcrun simctl ui "$UDID" appearance light
  DATA="$(xcrun simctl get_app_container "$UDID" "$BUNDLE" data)/Documents"
  mkdir -p "$DATA"
  for end in $NIGHT_ENDS; do
    name="${end/:/}"   # 06:10 -> 0610; make_screenshot_data.py refuses anything that is not HH:MM
    "$PY" tools/make_screenshot_data.py --day "$(date +%F)" --night-end "$end" \
      --out "$DATA/sample-night-$name.json" --db "$DATA/sample-night-$name.db"
    DEMO="$DATA/sample-night-$name.json" DEMO_DB="$DATA/sample-night-$name.db" shot "night-end-$name" night
  done
  finish
  exit 0
fi

# First start: "Do you have a ring?".
xcrun simctl ui "$UDID" appearance light
DEMO="" shot 01-setup
# Its next screens, with a made-up ring (RingSyncModel.loadDemoSetup).
for look in light dark; do
  xcrun simctl ui "$UDID" appearance "$look"
  for page in ready looking nothing refused ring another lookalikes connecting failed syncing unfinished clock-pending settings-pending synced example tour tour-2 tour-3 tour-4 today-no-ring today-first-day; do
    DEMO="" SIMCTL_CHILD_RING_DIARY_DEMO_SETUP="$page" shot "01-setup-$page-$look"
  done
done
xcrun simctl ui "$UDID" content_size accessibility-extra-extra-extra-large
for page in ready ring another refused connecting unfinished synced example tour tour-4 today-no-ring; do
  DEMO="" SIMCTL_CHILD_RING_DIARY_DEMO_SETUP="$page" shot "01b-setup-$page-largest"
done
DEMO="" shot 01b-setup-largest
xcrun simctl ui "$UDID" content_size large
xcrun simctl ui "$UDID" appearance light

# Sample data for today, inside the app's own container: a short summary and a synthetic phone database.
DATA="$(xcrun simctl get_app_container "$UDID" "$BUNDLE" data)/Documents"
mkdir -p "$DATA"
TODAY="$(date +%F)"
# `python` on the CI runner, `python3` on a Mac without a plain `python`.
PY="${PYTHON:-$(command -v python || command -v python3)}"
"$PY" tools/make_screenshot_data.py --day "$TODAY" --out "$DATA/sample-today.json" --db "$DATA/sample-ring.db"
# A late night, so "Tonight's bedtime" shows on the Last night card too (as in moment_shots' evening).
"$PY" tools/make_screenshot_data.py --day "$TODAY" --out "$DATA/sample-late-night.json" \
  --db "$DATA/sample-late-night.db" --night-end 07:42
# Someone new: the third morning and the third week. And a night when everything was off, under a high Readiness.
for sample in "first-days --nights 3" "third-week --nights 20" "off-night --off-night"; do
  name="${sample%% *}"
  # shellcheck disable=SC2086  # the options are words of their own
  "$PY" tools/make_screenshot_data.py --day "$TODAY" --out "$DATA/sample-$name.json" --db "$DATA/sample-$name.db" ${sample#* }
done
DEMO="$DATA/sample-today.json"
DEMO_DB="$DATA/sample-ring.db"

for look in light dark; do
  xcrun simctl ui "$UDID" appearance "$look"
  DEMO="$DATA/sample-today.json" DEMO_DB="$DATA/sample-ring.db"
  # Today tab
  shot "02a-new-in-raavu-$look" whats-new   # "New in Raavu", once after an update, over Today
  shot "02-today-$look"                     # the day header, the three score rings, the vitals strip and the morning note
  # The nights learned so far, alone and under "Compared with you", and what held the score up on an off night.
  for name in first-days third-week off-night; do
    DEMO_DB="$DATA/sample-$name.db" shot "02b-$name-$look"
  done
  shot "03-score-cards-$look" scores        # the Readiness, Sleep and Activity cards with their contributors
  shot "04-last-night-$look" night          # hypnogram, stage totals, overnight heart rate
  shot "04b-sleep-need-$look" sleep-need    # Sleep debt, Regularity and the last 14 nights picture
  # The same with "Same order all day" on (TodayMoment.sameOrderKey, for this launch only): "Before you go to bed" is here.
  DEMO_DB="$DATA/sample-late-night.db" shot "04d-same-order-night-$look" sleep-need -display.same-order-all-day YES
  shot "05-vitals-$look" vitals             # vitals against the 14-day baseline
  shot "06-activity-$look" activity         # yesterday (a whole day): the small bird, steps per hour, calories estimate
  # The workouts from an Apple Watch, with the switch on for this launch only (WatchWorkout.settingKey).
  shot "06a-watch-workouts-$look" workouts -health.watch-workouts YES
  shot "06c-activity-birds-$look" activity-birds   # the same, 3 s after the starlings rose from the bar (held still)
  # Today so far at 10:15 (the app's sample "now" for this screen too): "As of 07:42", and 07:42 to 10:15
  # shaded as not synced yet, wide enough to see.
  xcrun simctl status_bar "$UDID" override --time "10:15"
  shot "06b-activity-today-$look" activity-today
  xcrun simctl status_bar "$UDID" override --time "8:15"
  shot "07-through-the-day-$look" day       # yesterday: stress, HRV, skin temperature
  shot "07a-daily-timeline-$look" timeline   # yesterday: heart rate, steps and stress on one clock, then the events
  # Explainer cards, opened by the app itself 0.8 s after the hero appears; the sheet's ~0.4 s
  # animation is long done within shot's 6 s.
  shot "13-card-readiness-$look" card-readiness   # the Readiness card, as a tap on its ring opens it
  shot "13a-why-readiness-$look" why-readiness    # "Why this score?", with the starlings around the score
  shot "13b-card-hrv-$look" card-hrv              # the HRV card, as a tap on the vitals strip opens it
  shot "04c-dream-question-$look" dream-question  # "What were you dreaming?", above the scores
  # Nobody tapped it for 30 seconds: it has left, and the page has moved up. One look is enough to see that.
  if [ "$look" = light ]; then sleep 30; xcrun simctl io "$UDID" screenshot "$OUT/04c3-dream-question-left-$look.png"; fi
  shot "10-today-bottom-$look" end
  shot "10a-all-tags-$look" all-tags        # Daily tags with "More" open: every tag, and the whole rule
  # The same at 20:30: a running experiment asks how much, or how late, under Daily tags from 18:00 on.
  bar_clock 20:30
  shot "10b-evening-tags-$look" evening-tags
  xcrun simctl status_bar "$UDID" override --time "8:15"
  shot "11-folded-cards-$look" folded        # under the scores, every card folded to one line (FoldCard)
  shot "11b-checkin-first-$look" checkin-first   # "Check in before the score": numbers covered until an answer or Skip
  # Today at the four moments of the day (TodayMoment): what comes first follows the clock.
  moment_shots "$look"
  DEMO_DB="$DATA/sample-ring.db"
  xcrun simctl status_bar "$UDID" override --time "8:15"
  # Trends tab
  shot "08-trends-$look" trends             # the Last week card (closed) and the top of the 7-day scores
  shot "08a-trends-week-$look" trends-week  # the Last week card with "More about last week" open
  shot "08a2-trends-week-more-$look" trends-week-more  # the same card scrolled to "More about last week", open
  shot "08a3-trends-scores-$look" trends-scores  # the three score rows: both ends of each scale, today's Activity apart
  shot "08a4-trends-scores-low-$look" trends-scores-low  # Activity 80, 5, 70, today 1: the hollow dot inside the row
  shot "08b-trends-stress-steps-$look" trends-day   # the lower card: stress and steps
  shot "08c-trends-recovery-$look" trends-recovery  # Recovery's lower half: skin temperature, blood oxygen
  shot "08h-experiments-$look" experiments   # Experiments and habits: a running one, and a finished one in three steps
  shot "08h2-experiments-numbers-$look" experiments-numbers   # the finished one with "Show the numbers" open
  shot "08h4-experiments-past-$look" experiments-past   # a habit, two weeks against two weeks, under "Past experiments"
  shot "08h5-experiments-start-$look" experiments-start   # none started: the list, with one tag's first look open
  shot "08g-dream-diary-$look" dream-diary   # the dream diary with two made-up dreams, opened from its card on Trends
  shot "08d-trends-30-$look" trends-30          # the same on 30 days: four dates under each chart, never all 30
  # The same at the largest text size: fewer dates, none touching another or the y axis numbers.
  xcrun simctl ui "$UDID" content_size accessibility-extra-extra-extra-large
  shot "08e-trends-30-largest-$look" trends-30
  DEMO_DB="$DATA/sample-third-week.db" shot "02c-third-week-largest-$look"
  shot "08e2-trends-scores-largest-$look" trends-scores
  shot "08h3-experiments-largest-$look" experiments
  shot "08g2-dream-diary-largest-$look" dream-diary
  shot "04c2-dream-question-largest-$look" dream-question
  shot "10a2-tags-largest-$look" tags      # Daily tags from its title down: the prompt and the first tags
  shot "13c-ask-largest-$look" ask                     # Ask Raavu: the ready questions, wrapped (issue 183)
  shot "13d-ask-declined-largest-$look" ask-declined   # a question off the list: the suggestion and the examples
  shot "13e-ask-numbers-largest-$look" ask-numbers     # a comparison with its numbers open (issue 151)
  shot "08e3-trends-scores-low-largest-$look" trends-scores-low   # the Activity row with its lower axis label
  # The other charts at the same size (issue 182): y numbers whole, clock and date labels thinned, never
  # running together or cut off, the sleep need ("7 h 28 m") shrunk to fit its column. Each shot scrolls to
  # the chart itself, so its whole plot and axes are in view.
  for page in chart-stages chart-overnight-hr chart-sleep-need chart-steps day; do
    shot "08f-$page-largest-$look" "$page"
  done
  xcrun simctl ui "$UDID" content_size large
  # Ring tab
  shot "09-battery-$look" battery           # the ring's status, battery level, drain and time left
  shot "11-ring-section-$look" ring-section  # the Ring section, filled with made-up values
  shot "11-settings-$look" settings         # the Settings page: Mornings and Notifications
  shot "11a-settings-display-$look" settings-display   # its Display section, with a note under a switch
  shot "11g-settings-about-$look" settings-about   # About: the version, its date and what's new
  shot "11i-features-$look" features   # What Raavu can do: the whole list
  xcrun simctl ui "$UDID" content_size accessibility-extra-extra-extra-large
  shot "11e-settings-largest-$look" settings
  shot "11f-ring-section-largest-$look" ring-section
  shot "11h-settings-about-largest-$look" settings-about
  xcrun simctl ui "$UDID" content_size large
  shot "11b-ring-mac-$look" ring-mac        # Settings: Your Mac and the sections under it
  shot "11c-ring-backups-$look" ring-backups  # Your backups (sample mode: a fixed folder name and last backup)
  shot "11d-ring-delete-$look" ring-delete    # the Delete all my data page
  # The widget: every state, drawn in the app from made-up samples (WidgetSamples in RingDiaryCore), small
  # (3 pages), medium (4 pages) and the three Lock Screen sizes side by side (4 pages), at the default text
  # size and at Accessibility Extra Large.
  DEMO="$DATA/sample-today.json"
  for size in large accessibility-extra-large; do
    xcrun simctl ui "$UDID" content_size "$size"
    for page in widget widget-2 widget-3 widget-medium widget-medium-2 widget-medium-3 widget-medium-4 \
        widget-lock widget-lock-2 widget-lock-3 widget-lock-4; do
      shot "14-$page-$size-$look" "$page"
    done
  done
  xcrun simctl ui "$UDID" content_size large
done
finish
