"""Pull all history from the ring into ring.db.

Fetches (last 7 days where the ring keeps them): steps, HR log, HRV, stress
(today), SpO2, sleep stages, skin temperature. Raw packets are kept in
raw_packets so parsers can be fixed and re-run later (`--reparse`).

The ring clock is set to local wall time, so all ring timestamps are local.

Run from Terminal.app (Bluetooth): .venv/bin/python reference/ring_sync.py
"""
import argparse
import asyncio
import calendar
import contextlib
import itertools
import os
import tempfile
import struct
import sys
from datetime import date, datetime, time, timedelta, timezone
from pathlib import Path
from typing import NamedTuple

import json

import ingest
import settings
import parsers as P
import store
from ring_client import make_packet
from read_connected import HR_INTERVALS_OK, PREFS, Tap, connected_ring, make_client, read_prefs, ts, write_prefs

# The logging profile lives in settings.py: its defaults there, a person's own choice in
# settings.local.json, changed with ./raavu settings (README "Mac settings"). A settings file that
# breaks the rules is not used: the sync says so, leaves the ring's settings as they are and still
# reads the history. PROFILE is the default, kept under its old name.
PROFILE = settings.DEFAULT_LOGGING
profile_problems = settings.profile_problems
LOW_BATTERY = 20
# The exit status when ring.db is in a newer format: scripts/ring_sync.sh then says to update Raavu,
# not to put the ring on and try again.
NEWER_FORMAT_EXIT = 3
# The exit status when part of the activity history did not arrive: scripts/ring_sync.sh then says to
# sync again and makes no backup.
INCOMPLETE_EXIT = 4


def profile_drift(current: dict, profile: dict) -> list[str]:
    """Settings whose on/off state differs from the profile, and heart rate when its interval
    differs while it is on."""
    out = []
    for k, want in profile.items():
        have = current.get(k, {})
        if have.get("enabled") != want["enabled"] or (
                k == "heart_rate" and want["enabled"] and "interval_min" in want
                and have.get("interval_min") != want["interval_min"]):
            out.append(k)
    return out

HERE = Path(__file__).resolve().parent.parent
DB = HERE / "ring.db"
V2_WRITE = "de5bf72a-d711-4e47-af26-65e3012a5dc7"
V2_NOTIFY = "de5bf729-d711-4e47-af26-65e3012a5dc7"
DAYS = 7
BIG = {  # label: (type, request payload after type)
    "spo2": bytes([0xBC, 0x2A, 0x01, 0x00, 0xFF, 0x00, 0xFF]),
    "sleep": bytes([0xBC, 0x27, 0x01, 0x00, 0xFF, 0x00, 0xFF]),
    "temp": bytes([0xBC, 0x25, 0x01, 0x00, 0x3E, 0x81, 0x02]),
}


async def uart(client, tap, cmd, sub, settle=1.5, max_wait=6.0):
    """Send a UART request, collect replies with first byte == cmd until quiet."""
    cursor = len(tap.packets)
    got: list[bytes] = []
    await client.send_packet(make_packet(cmd, bytearray(sub)))
    loop = asyncio.get_running_loop()
    t_end = loop.time() + max_wait
    t_last = t_end + 2 * max_wait  # a reply still coming in may take this long
    quiet_since = loop.time()
    wanted = (cmd, cmd | 0x80)
    while loop.time() < t_end:
        if len(tap.packets) > cursor:
            added = False
            for _, p in tap.packets[cursor:]:
                if p and p[0] in wanted:
                    got.append(p)
                    added = True
            cursor = len(tap.packets)
            if added:
                quiet_since = loop.time()
                t_end = min(t_last, max(t_end, quiet_since + settle + 0.5))
        if got and loop.time() - quiet_since > settle:
            break
        await asyncio.sleep(0.1)
    if len(tap.packets) > cursor:
        for _, p in tap.packets[cursor:]:
            if p and p[0] in wanted:
                got.append(p)
    return got


class IncompleteSync(RuntimeError):
    """The sync ran to its end, but not all the activity history is in ring.db. The run is already
    recorded as "incomplete"."""


def _safe(counts, errors, label, fn) -> bool:
    """Parse+store one batch; a corrupt packet must not abort the whole sync. False when it failed."""
    try:
        for k, v in fn().items():
            counts[k] = counts.get(k, 0) + v
        return True
    except Exception as e:  # noqa: BLE001 - raw packets are kept for --reparse
        errors.append(f"{label}: {type(e).__name__}: {e}")
        return False


def _keep(db, counts, errors, label, packets, at: datetime | None = None) -> bool:
    """Store raw first (source of truth), then parse. Dated by arrival time. False when the parsed
    readings could not be stored (a raw packet that can't be stored ends the sync)."""
    at = at or datetime.now()
    store.add_raw(db, at, label, packets)
    return _safe(counts, errors, label, lambda: ingest.ingest(db, label, packets, at))


async def _battery(client, db, source):
    bat = await client.get_battery()
    store.add_battery(db, datetime.now(), bat.battery_level, bat.charging, source)
    return bat


async def keep_profile(client, tap, started: datetime) -> None:
    """Re-assert the logging profile every sync (a dead battery can reset it).
    A profile that must not be written is reported and the ring's settings are left
    as they are. The sync goes on, so a mistake in PROFILE costs no history."""
    try:
        profile = settings.logging_profile()
    except settings.SettingsProblem as e:
        print(f"[{ts()}] the logging settings were not used: {e}. "
              "The ring's logging settings were left as they are. Fix with ./raavu settings reset")
        return
    before = await read_prefs(client, tap)
    drift = profile_drift(before, profile)
    if not drift:
        print(f"[{ts()}] logging profile OK")
        return
    backup = HERE / f"settings-backup-{started:%Y%m%d-%H%M%S}.json"
    backup.write_text(json.dumps(before, indent=2))
    await write_prefs(client, tap, profile)
    bad = profile_drift(await read_prefs(client, tap), profile)  # on/off state and the heart-rate interval
    print(f"[{ts()}] logging profile re-applied ({', '.join(drift)}); backup {backup.name}"
          + (f"; NOT accepted: {bad}" if bad else "; verified"))


CLOCK_FILE = HERE / ".ring-clock.local.json"  # the time zone the ring's clock was last set in (git-ignored)


def utc_offset_min(now: datetime | None = None) -> int:
    """This Mac's offset from UTC right now, in minutes (e.g. -360 for US Central in winter)."""
    off = (now or datetime.now().astimezone()).utcoffset()
    return int(off.total_seconds() // 60) if off is not None else 0


def _clock_note(path: Path | None = None) -> dict:
    path = CLOCK_FILE if path is None else path
    if path.is_symlink():  # never read through a link
        return {}
    try:
        note = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return {}
    return note if isinstance(note, dict) else {}


def clock_moved_back(offset_min: int, path: Path | None = None) -> int:
    """Minutes the ring's clock goes back compared with the last time the sync set it, because this
    Mac's time zone moved west or daylight saving ended; 0 when it does not go back or nothing is known."""
    before = _clock_note(path).get("utc_offset_min")
    return before - offset_min if type(before) is int and before > offset_min else 0


def clock_is_due(path: Path | None = None) -> bool:
    """Whether an earlier sync got as far as the clock but did not set it."""
    return _clock_note(path).get("due") is True


def clock_is_known(path: Path | None = None) -> bool:
    """Whether this Mac last set the ring's clock in the time zone it is in now (and on the same side of daylight
    saving), and no sync since got as far as the clock without setting it. Otherwise the ring can be on another date."""
    before = _clock_note(path).get("utc_offset_min")
    return type(before) is int and before == utc_offset_min() and not clock_is_due(path)


def _write_clock_note(note: dict, path: Path | None = None) -> None:
    """Through a temp file of its own (mode 0600) and a rename, so a link put in its place is replaced,
    never followed."""
    path = CLOCK_FILE if path is None else path
    tmp = None
    try:
        fd, tmp = tempfile.mkstemp(dir=path.parent, prefix=".tmp-clock-", suffix=".local.json")
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            f.write(json.dumps(note))
        os.replace(tmp, path)
    except OSError as e:  # only the notes above depend on it; the sync goes on
        if tmp:
            with contextlib.suppress(OSError):
                os.unlink(tmp)
        print(f"[{ts()}] could not write the note about the ring's clock ({e}). Make sure "
              f"{path.name} and its folder can be written, then sync again")


def remember_clock_due(path: Path | None = None) -> None:
    """Noted before the last requests ahead of the clock, so it holds even if the link drops or the sync is
    stopped there. Setting the clock takes it away."""
    _write_clock_note({**_clock_note(path), "due": True}, path)


def remember_clock(offset_min: int, path: Path | None = None) -> None:
    _write_clock_note({"utc_offset_min": offset_min, "set_at": datetime.now().isoformat(timespec="seconds")}, path)


async def set_clock(client) -> None:
    """Set the ring's clock to local wall time, written as if UTC so the library doesn't convert it.
    Called only after all history has been read and the activity it could cost is stored. When the clock goes back (travel west, end of daylight
    saving), says so: this was seen to make the ring drop that day's activity, which the sync has
    already saved by then. Same command as before; this only adds the note."""
    offset = utc_offset_min()
    back = clock_moved_back(offset)
    if back:
        print(f"[{ts()}] NOTE: the ring's clock goes back {back // 60} h {back % 60:02d} min (new time zone or end "
              "of daylight saving). Its history was read first and is saved in ring.db. The ring may drop "
              "today's activity it counted so far, so today's steps on the ring can start again from a lower number.")
    await client.set_time(datetime.now().replace(tzinfo=timezone.utc))
    remember_clock(offset)
    print(f"[{ts()}] clock set to local time")


class ActivityAnswer(NamedTuple):
    """What one answer about activity can tell about the ring's own date. Its activity is all the ring dates itself."""
    days_ago: int     # as asked, on the ring's calendar
    whole: bool
    dates: set[date]  # none in a "no data" answer
    early: bool       # a whole answer that has activity from before 23:00
    on: date          # the Mac's date when it was in


async def read_activity(client, tap, db, counts, errors, answers: list[ActivityAnswer], days_ago: int,
                        again=False) -> tuple[bool, set[date]]:
    """Ask for one day's activity, store it and add it to `answers`. Returns whether the whole day arrived and
    was stored, and the ring's dates seen in the reply (none in a "no data" answer).

    When the day is asked for `again`, the answer is first kept raw only, under a `held:` label (ingest.py), and
    stored once more when it turns out to be whole. So a damaged one can't replace a good value read before."""
    packets = await uart(client, tap, 0x43, [days_ago, 0x0F, 0x00, 0x5F, 0x01])
    at = datetime.now()
    label = f"steps:{days_ago}"
    stored = _keep(db, counts, errors, f"held:{label}" if again else label, packets, at)
    # Only now that the raw reply is safe is it looked at.
    whole = P.steps_reply_complete(packets)
    dates = P.steps_dates(packets)
    if again and whole:
        stored = _keep(db, counts, errors, label, packets, at)
    early = whole and any(when.hour < 23 for when, *_ in P.parse_steps(packets))
    answers.append(ActivityAnswer(days_ago, whole, dates, early, at.date()))
    return whole and stored, dates


async def ask_missing_again(client, tap, db, counts, errors, heard: list[ActivityAnswer],
                            missing: dict[int, set[date]]) -> list[int]:
    """Ask once more for the days (as days ago, with the dates seen in the first answer) that did not arrive
    in full. Returns those still missing. The day after each in the count is asked for too: that is where it
    went if the ring began a new day."""
    answers = {}
    for n in sorted({m for n in missing for m in (n, n + 1) if m < DAYS}):
        answers[n] = await read_activity(client, tap, db, counts, errors, heard, n, again=True)
    still = []
    for n, dates in missing.items():
        both = [answers[m] for m in (n, n + 1) if m in answers]
        # A "no data" answer doesn't count for a day whose first answer had activity.
        if not all(whole for whole, _ in both) or not dates <= set().union(*(seen for _, seen in both)):
            still.append(n)
    return still


def ring_dates(answers: list[ActivityAnswer]) -> list[date | None]:
    """The ring's own date at each of its answers about activity, None where that isn't certain. All None when the
    answers contradict each other: a date never goes back, and a sync passes one midnight at most."""
    # Answers that can belong to the request before, so they tell nothing. When that one was not whole, this can be its
    # answer, late. When it had the same date, or both are "no data", this can be that one again. (Or the ring began a
    # new day in between; the next answers tell.)
    late = {i for i, (last, a) in enumerate(itertools.pairwise(answers), start=1)
            if not last.whole or a.dates == last.dates and a.days_ago != last.days_ago}
    told = [min(a.dates) + timedelta(days=a.days_ago) if a.whole and a.dates and i not in late else None
            for i, a in enumerate(answers)]

    def could_be_empty(i: int, today: date) -> bool:
        """Whether answer `i` can be "no data" with the ring on `today`: not when that day is known to have activity."""
        days_ago = answers[i].days_ago
        for j, other in enumerate(answers):
            if today - timedelta(days=days_ago) in other.dates and (
                    # Only today can have got its first steps since. If it is over by now, the answer came minutes
                    # before midnight, and activity from before 23:00 was there already.
                    j < i or days_ago > 0 or other.days_ago > 0 and other.early):
                return False
        return True

    one_day = timedelta(days=1)
    dates = list(told)
    for i, a in enumerate(answers):
        before, after = last_date(told[:i]), first_date(told[i:])
        if a.whole and not a.dates and i not in late and (before or after):
            fits = [day for day in {before or after - one_day, after or before + one_day} if could_be_empty(i, day)]
            dates[i] = fits[0] if len(fits) == 1 else None
    known = [day for day in dates if day]
    if known != sorted(known) or known and known[-1] - known[0] > one_day:
        return [None] * len(answers)
    return dates


def first_date(dates) -> date | None:
    return next(filter(None, dates), None)


def last_date(dates) -> date | None:
    return first_date(reversed(dates))


def relative_label(kind: str, days_ago: int, at: datetime, today: date | None = None) -> str | None:
    """The label (ingest.py) that files a reply about `days_ago`, counted back from `today`, the ring's own date,
    or from the Mac's when that is not given. None when the two are more than a day apart: the label can't say
    that, and nearly always the ring's clock was never set."""
    ahead = (today - at.date()).days if today else 0
    if abs(ahead) > 1:
        return None
    day = at.date() + timedelta(days=ahead - days_ago)
    return (kind if kind.startswith("big:") else f"{kind}:{day}") + (f"@ring{ahead * 24 * 60:+d}" if ahead else "")


RELATIVE_KINDS = {"big:sleep": "sleep", "hrv": "HRV", "stress": "stress", "big:spo2": "SpO2", "big:temp": "temperature"}
# The type of a big-data frame, and what it is about.
BIG_TYPES = {request[1]: RELATIVE_KINDS[f"big:{name}"] for name, request in BIG.items()}


def readings_in(kind: str, packets: list[bytes]) -> set[str]:
    """Which of RELATIVE_KINDS a reply has anything of for the history. "No data" has nothing, and a big-data reply
    can have a late frame of another kind."""
    day = date(2026, 1, 1)  # any day will do
    if kind == "hrv":
        return {kind} if P.parse_hrv(packets, day) else set()
    if kind == "stress":
        return {kind} if P.parse_stress(packets, day) else set()
    parsers = {"big:sleep": P.parse_sleep, "big:spo2": P.parse_spo2, "big:temp": P.parse_temperature}
    frames = P.reassemble_bigdata(packets)
    return {name for name, parse in parsers.items() if any(parse(frame, day) for frame in frames)}


def not_filed(kinds: list[str]) -> str:
    """What to tell about readings that RelativeReadings.file() could not date."""
    return ("the ring's date was not certain while it was read, so some readings are not in your history yet "
            f"({', '.join(kinds)}). The next sync reads again what the ring still has"
            + (". Sync again before midnight: the ring only gives today's stress" if "stress" in kinds else ""))


class RelativeReadings:
    """Sleep, HRV, stress, SpO2 and temperature. The ring gives them as "days ago" on its own calendar, and it can
    be on another date than the Mac: after a flight, after a sync that did not get to set the clock, or for the
    minutes between the two midnights. So a reply is first kept raw, under a `held:` label. It is filed at the end
    of the sync, by the ring's own date, when the ring's activity shows the same date before and after it.

    It also collects what the sync has to tell. Used as a context, so when the link drops or the sync is stopped, what
    is certain is filed and the rest is named. It goes around the ring's connection, which can still fail at its end,
    and once more inside it, to file before that end."""

    def __init__(self, db, counts, errors):
        self.db, self.counts, self.errors = db, counts, errors
        self.clock_known = clock_is_known()
        self.answers: list[ActivityAnswer] = []
        self.waiting: list[tuple[str, int, list[bytes], datetime, int]] = []
        self.gaps: list[str] = []  # why the history isn't complete
        self.silent: dict[str, None] = {}  # what got no answer when it was asked for, not even "no data"; in order

    async def __aenter__(self):
        return self

    async def __aexit__(self, error, *_):
        if error:
            with contextlib.suppress(Exception):  # what ended the sync is told, not what follows from it
                self.file()
            if self.gaps:
                print(f"[{ts()}] {'. Also, '.join(self.gaps)}")
                self.gaps = []
        if self.silent:
            today = ", but the ring only gives the current day's stress" if "stress" in self.silent else ""
            print(f"[{ts()}] the ring did not answer in time about {', '.join(self.silent)}. "
                  f"The next sync asks again{today}. (A ring that can't measure it may never answer.)")
            self.silent = {}

    def keep(self, kind: str, days_ago: int, packets: list[bytes]) -> None:
        at = datetime.now()
        _keep(self.db, self.counts, self.errors, f"held:{relative_label(kind, days_ago, at)}", packets, at)
        if kind.startswith("big:"):
            self.silent[RELATIVE_KINDS[kind]] = None
            # A frame can come during a later request, so its own type says what it answers, also when it was cut
            # off: the zeros fill it up.
            for frame in P.reassemble_bigdata([*packets, bytes(P.FRAME_HEADER_LEN + 0xFFFF)]):
                self.silent.pop(BIG_TYPES.get(frame[1]), None)
        elif not packets:
            self.silent[RELATIVE_KINDS[kind]] = None
        if packets:
            self.waiting.append((kind, days_ago, packets, at, len(self.answers)))

    def file(self) -> None:
        """File what is certain, and note in `gaps` what isn't."""
        dates = ring_dates(self.answers)
        # Whether every date in the answers, whole or not, fits the Mac's.
        same_date = all(day + timedelta(days=a.days_ago) == a.on for a in self.answers for day in a.dates)
        unsure = set()
        waiting, self.waiting = self.waiting, []
        for kind, days_ago, packets, at, heard in waiting:
            before, after = last_date(dates[:heard]), first_date(dates[heard:])
            today = before if before == after else None
            if not (before and after) and self.clock_known and same_date:
                # Its activity doesn't tell (the ring was not worn, or an answer is missing), and nothing speaks
                # against its clock: the Mac's date, but not within an hour of midnight.
                today = at.date() if time(1) < at.time() < time(23) else None
            label = relative_label(kind, days_ago, at, today) if today else None
            if label:
                _keep(self.db, self.counts, self.errors, label, packets, at)
            else:
                unsure |= readings_in(kind, packets)
        if unsure:
            self.gaps.append(not_filed([name for kind, name in RELATIVE_KINDS.items() if kind in unsure]))


async def activity_at_risk_is_stored(client, tap, db, errors, answers: list[ActivityAnswer], seen_today: set[date],
                                     seen_yesterday: set[date]) -> bool:
    """Read today's and yesterday's activity once more, right before the clock is set, trying twice.

    These are the ring's own days, and the ones a clock that goes back can cost. The first read is a minute
    old by now: steps were added since, and the ring's midnight, which the Mac can't see, may have passed.
    Today goes first: if midnight passes between the two, both answers are about the day that just ended, so
    no day is skipped, and the second try sorts it out. The dates seen in the earlier answers must be in the
    whole ones, so a stray "no data" can't stand in for a day known to have activity."""
    for _ in range(2):
        today_whole, today = await read_activity(client, tap, db, {}, errors, answers, 0, again=True)
        yesterday_whole, yesterday = await read_activity(client, tap, db, {}, errors, answers, 1, again=True)
        # When what was today is yesterday now, midnight has passed and the older day is out of danger.
        covered = seen_today & yesterday or seen_today | seen_yesterday <= today | yesterday
        if today_whole and yesterday_whole and not today & yesterday and covered:
            return True
        seen_today, seen_yesterday = seen_today | today, seen_yesterday | yesterday
    return False


async def sync(db, started: datetime) -> dict:
    counts, errors = {}, []
    dev = await connected_ring()
    if dev is None:
        raise RuntimeError("ring not found: is it charged and near the Mac?")
    client = make_client(dev)
    tap = Tap(client)
    relative = RelativeReadings(db, counts, errors)
    async with relative, client, relative:
        print(f"[{ts()}] connected to {dev.name}")
        bat = await _battery(client, db, "sync-start")
        print(f"[{ts()}] battery {bat.battery_level}%"
              + (" (charging)" if bat.charging else ""))
        if bat.battery_level < LOW_BATTERY and not bat.charging:
            print(f"\n  BATTERY LOW ({bat.battery_level}%): put the ring on its charger now.\n")

        await keep_profile(client, tap, started)

        # The days (as days ago) whose activity is not stored in whole.
        activity_missing: dict[int, set[date]] = {}
        seen: set[date] = set()
        recent: list[set[date]] = []  # the dates in the first answers about today and yesterday
        for n in range(DAYS):
            # Each day is computed at request time, so crossing midnight mid-sync is safe.
            day = ingest.day_for(n, datetime.now())
            whole, dates = await read_activity(client, tap, db, counts, errors, relative.answers, n)
            if not whole or dates & seen:  # a date that came before is another day's answer
                activity_missing[n] = set() if whole else dates
            seen |= dates
            if n < 2:
                recent.append(dates)
            day = ingest.day_for(n, datetime.now())
            heart_rate = await uart(client, tap, 0x15, list(struct.pack("<L", calendar.timegm(day.timetuple()))))
            _keep(db, counts, errors, f"hr:{day.date()}", heart_rate)
            if not heart_rate:
                relative.silent["heart rate"] = None
            relative.keep("hrv", n, await uart(client, tap, 0x39, list(struct.pack("<L", n))))

        relative.keep("stress", 0, await uart(client, tap, 0x37, []))

        # Big-data V2 channel
        chunks: list[bytes] = []
        bc = client.bleak_client
        await bc.start_notify(V2_NOTIFY, lambda _c, d: chunks.append(bytes(d)))
        props = bc.services.get_characteristic(V2_WRITE).properties
        loop = asyncio.get_running_loop()
        for name, req in BIG.items():
            chunks.clear()
            await bc.write_gatt_char(V2_WRITE, req, response="write" in props)
            last_count = 0
            quiet_since = loop.time()
            for _ in range(60):  # up to 6 s
                await asyncio.sleep(0.1)
                if len(chunks) != last_count:
                    last_count = len(chunks)
                    quiet_since = loop.time()
                frames = P.reassemble_bigdata(chunks)
                if frames:
                    if name == "temp":
                        # R09 sends one V2 frame per day (days_ago 2, 1, 0): wait for today's frame or quiet gap.
                        if any(len(f) > P.FRAME_HEADER_LEN and f[P.FRAME_HEADER_LEN] == 0 for f in frames):
                            await asyncio.sleep(0.3)
                            break
                        if loop.time() - quiet_since >= 1.5:
                            break
                    else:
                        await asyncio.sleep(0.5)
                        break
            relative.keep(f"big:{name}", 0, list(chunks))
        # Set the ring's clock ONLY after pulling history so stepping the clock backward
        # (traveling west or DST fall-back) never discards today's unsynced activity data. An older
        # day that is still missing doesn't hold the clock back: a clock left wrong would put the next sync's
        # readings on the wrong day.
        # Today is left to the last read: it is one of the two days there even when midnight has passed.
        activity_missing.pop(0, None)
        remember_clock_due()
        still_missing, stored = list(activity_missing), None  # until it is known
        try:
            still_missing = await ask_missing_again(client, tap, db, counts, errors, relative.answers, activity_missing)
            stored = await activity_at_risk_is_stored(client, tap, db, errors, relative.answers, *recent)
        finally:  # told also when the link drops in there
            if days := ["yesterday" if n == 1 else f"{n} days ago" for n in still_missing
                        if stored is not False or n > 1]:
                relative.gaps.append(f"activity did not arrive in full for {', '.join(days)}")
        if not stored:
            relative.gaps.append("today's and yesterday's activity did not arrive in full, so the ring's clock was not set")
        relative.file()
        if stored:
            await set_clock(client)
        bat_end = await _battery(client, db, "sync-end")
    notes = {**counts, "errors": errors}
    gap = ". Also, ".join(relative.gaps) or None
    if gap is not None:
        notes["incomplete"] = gap
    store.record_run(db, started, "ok" if gap is None else "incomplete", bat_end.battery_level, notes)
    if errors:
        print(f"[{ts()}] parse errors (raw packets kept in ring.db; fix parser then --reparse): {errors}")
    if gap is not None:
        print(f"[{ts()}] stored: {counts}")
        raise IncompleteSync(gap)
    return counts


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--db", default=str(DB))
    ap.add_argument("--reparse", action="store_true", help="rebuild derived data from raw_packets (no Bluetooth)")
    ap.add_argument("--backfill-battery", action="store_true", help="add the 7 pre-battery_log readings (no Bluetooth)")
    a = ap.parse_args()
    try:
        opened = store.connect(a.db)
    except store.NewerFormatError:
        print("Your ring history was saved by a newer version of Raavu. Update Raavu to open it. "
              "Nothing was synced, and no row was written.")
        sys.exit(NEWER_FORMAT_EXIT)
    with contextlib.closing(opened) as db:
        if a.backfill_battery:
            print(f"backfilled {store.backfill_battery_from_logs(db)} battery readings from logs")
        if a.reparse:
            print(f"reparsed: {ingest.reparse(db)}")
        if a.reparse or a.backfill_battery:
            return
        started = datetime.now()
        try:
            with store.no_deletes(db):  # the sync can only add or update, never delete
                counts = asyncio.run(sync(db, started))
        except IncompleteSync as e:  # already recorded, with what did arrive
            print(f"[{ts()}] SYNC INCOMPLETE: {e}. What arrived is saved.")
            raise SystemExit(INCOMPLETE_EXIT) from None
        except Exception as e:  # record failures too, then exit non-zero for ring_sync.sh
            store.record_run(db, started, "failed", None, {"error": f"{type(e).__name__}: {e}"})
            print(f"[{ts()}] SYNC FAILED: {type(e).__name__}: {e}")
            raise SystemExit(1)
        print(f"[{ts()}] stored: {counts}")


if __name__ == "__main__":
    main()
