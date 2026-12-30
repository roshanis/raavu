"""The Daily tags rules in docs/SCORES.md "Daily tags" match the constants of DailyTags.swift (with the number of
damaged copies), and so do the counts, the floors and the 30 days in the card's progress line and docs/IPHONE.md;
the 30 days are the trend days'; the tag
list there and in docs/IPHONE.md is the card's own, in its order, and the card draws it in that order; the
nights left out are Sleep debt's; the tags are kept only in day-tags.json, which docs/PRIVACY.md lists, never in
the app's settings storage; the card writes only through DayTagFile.save, never in sample mode or from the
dimmed copy of the previous day, and in sample mode does not read the file either; and the card's texts have no
em dash."""
import re
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
CORE = ROOT / "ios" / "RingDiaryCore" / "Sources" / "RingDiaryCore"
TAGS = CORE / "DailyTags.swift"
APP = ROOT / "ios" / "RingDiary" / "RingDiary"
CARDS = APP / "DashboardCards.swift"
SHORT = CORE / "TagShortList.swift"


def _flat(text):
    return " ".join(text.split())


def _section(doc, title):
    """One section of a doc, on one line, so a phrase is found however it is wrapped."""
    text = (ROOT / "docs" / doc).read_text()
    start = text.index(f"\n## {title}\n")
    end = text.index("\n## ", start + 1)
    return _flat(text[start:end])


def _constants():
    """{"minTagged": 7, "noiseFactor": 3.5, "nightMinutes": (180, 960), ...}: the numbers of TagComparison."""
    text = TAGS.read_text()
    body = text[text.index("public enum TagComparison"):]
    found = {}
    for name, value in re.findall(r"public static let (\w+) = ([0-9_.]+)\s*$", body, re.M):
        value = value.replace("_", "")
        if "..." in value:
            low, high = value.split("...")
            found[name] = (int(low), int(high))
        else:
            found[name] = float(value) if "." in value else int(value)
    return found


def _labels():
    """The tags' labels, in the order the cases are declared (the card's order)."""
    text = TAGS.read_text()
    kind = text[text.index("public enum TagKind"):text.index("public var label: String")]
    cases = re.findall(r"^    case (\w+) = \"\w+\"$", kind, re.M)
    labels = dict(re.findall(r"case \.(\w+): return \"([^\"]+)\"", text[text.index("public var label: String"):
                                                                          text.index("public var symbol: String")]))
    assert set(cases) == set(labels)
    return [labels[c] for c in cases]


def _card():
    """DayTagStore, DailyTagsCard, TagButton and TagFlow: DashboardCards.swift from "// MARK: - Daily tags" to the
    next card."""
    text = CARDS.read_text()
    start = text.index("// MARK: - Daily tags")
    return text[start:text.index("/// One series through time", start)]


def test_the_daily_tags_rules_in_scores_md_match_the_code():
    c = _constants()
    assert set(c) == {"minTagged", "minOther", "windowDays", "noiseFactor", "inBedFloor", "restingHRFloor",
                      "nightMinutes"}, c
    section = _section("SCORES.md", "Daily tags")
    low, high = c["nightMinutes"]
    assert low % 60 == 0 and high % 60 == 0
    for phrase in [
        f"{c['minTagged']} nights after the tag's days and {c['minOther']} other nights",
        f"{c['noiseFactor']:g} × s × √(1/a + 1/b)",
        f"The floors are {c['inBedFloor']} minutes and {c['restingHRFloor']} bpm",
        f"shorter than {low // 60} hours or longer than {high // 60} hours are left out",
        "a rough allowance chosen for this project, not a statistical test",
        "They are not advice.",
        f"Only the nights that ended in the last {c['windowDays']} days count (the trend days)",
        '"not clearly" longer (shorter, higher, lower)',
        "Your other nights vary enough that a gap this size can happen by chance.",
        "One unusual night among the other nights",
        "The night that ended today counts once a full pull today has read it, by the rule the widget uses",
        "A full pull in the night (after a day without one) or during a lie-in can read a night that is cut short",
        "The card reads the clock again every minute, so a page that was today's before midnight keeps its own day",
        'only days with a tap count (a tag, or "Nothing to tag")',
        "from midnight to the wake-up time, the card is for yesterday",
        "`day-tags.json`",
        "`day-tags.json.damaged`",
        # The short message before "More": a tag's days and the others together, then each on its own.
        f"comparisons need at least {c['minTagged'] + c['minOther']} of the last {c['windowDays']} days with a tap and a night after them",
        f"From {c['minTagged'] + c['minOther']} on it says that a comparison needs {c['minTagged']} days with a tag and {c['minOther']} without it",
    ]:
        assert phrase in section, f"{phrase!r} is not in docs/SCORES.md \"Daily tags\""
    # The allowance is the weekly summary's, with a larger factor.
    week = (CORE / "WeekReview.swift").read_text()
    factor = float(re.search(r"public static let noiseFactor = ([0-9.]+)", week).group(1))
    assert f"rather than the weekly summary's {factor:g}" in section
    assert c["noiseFactor"] > factor
    # The nights left out are Sleep debt's: 3 to 16 hours, start to end.
    balance = (ROOT / "ios" / "RingKit" / "Sources" / "RingScores" / "SleepBalance.swift").read_text()
    assert f"public static let shortestNight = {low}" in balance
    assert f"n.lengthMinutes <= {high // 60} * 60" in balance
    # The progress line, the footer and docs/IPHONE.md give the same counts and the same 30 days; the 30 days
    # are the trend days the card is given.
    tags = TAGS.read_text()
    for phrase in ("Comparisons use the nights of the last \\(windowDays) days.",
                   "Only days with a tap count (a tag, or \\(DayTagLog.nothingLabel)). ",
                   "once a tag has \\(minTagged) such days with a night after them", "and there are \\(minOther) other such days.",
                   "These compare your own nights of the last \\(windowDays) days.",
                   "Your other nights vary enough that a gap this size can happen by chance."):
        assert phrase in tags, phrase
    iphone = _flat((ROOT / "docs" / "IPHONE.md").read_text())
    for phrase in (f"Comparisons use the nights of the last {c['windowDays']} days, and only days with a tap count",
                   f"once a tag has {c['minTagged']} such days with a night after them, and there are {c['minOther']} "
                   "other such days",
                   f'"about the same" (under {c["inBedFloor"]} minutes or {c["restingHRFloor"]} bpm)',
                   "Everything on Today follows the chosen day, except the Daily tags comparisons"):
        assert phrase in iphone, phrase
    changelog = _flat((ROOT / "CHANGELOG.md").read_text())
    assert (f"Comparisons use the nights of the last {c['windowDays']} days, and only days with a tap count (a tag, "
            f'or "Nothing to tag"): once a tag has {c["minTagged"]} such days with a night after them, and there are '
            f"{c['minOther']} other such days") in changelog
    # The numbered copies of a damaged file: as many as the code makes, in SCORES.md and docs/PRIVACY.md.
    copies = int(re.search(r"public static let maxDamagedCopies = (\d+)", tags).group(1))
    assert f"up to `-{copies}`" in section
    assert "`day-tags.json.damaged-2`" in _flat((ROOT / "docs" / "PRIVACY.md").read_text())
    dashboard = (ROOT / "ios" / "RingKit" / "Sources" / "RingScores" / "Dashboard.swift").read_text()
    assert f"public static let defaultDays = {c['windowDays']}" in dashboard


def test_the_tag_list_in_the_docs_is_the_cards():
    labels = _labels()
    assert len(labels) == 15
    scores = _section("SCORES.md", "Daily tags")
    assert ", ".join(labels[:-1]) + " and " + labels[-1] in scores
    assert '"Nothing to tag"' in scores and 'nothingLabel = "Nothing to tag"' in TAGS.read_text()
    iphone = _flat((ROOT / "docs" / "IPHONE.md").read_text())
    assert "(" + ", ".join(labels) + ")" in iphone


def test_the_tags_before_more():
    """How many tags stand before "More", and the first ones on a new phone, are the same in the code and the guides, and
    the card gets them from TagShortList with a running experiment's tags."""
    code = SHORT.read_text()
    count = int(re.search(r"public static let count = (\d+)$", code, re.M).group(1))
    window = int(re.search(r"static let windowDays = (\d+)$", code, re.M).group(1))
    cases = re.search(r"static let start: \[TagKind\] = \[(.+)\]$", code, re.M).group(1)
    names = re.findall(r"\.(\w+)", cases)
    labels = dict(re.findall(r"case \.(\w+): return \"([^\"]+)\"", TAGS.read_text()[:TAGS.read_text().index("public var symbol")]))
    first = [labels[n] for n in names]
    assert len(first) == count
    listed = ", ".join(first[:-1]) + " and " + first[-1]
    scores = _section("SCORES.md", "Daily tags")
    assert f"First the {count} tags tapped on the most of the last {window} days" in scores
    assert f"While fewer than {count} different tags were tapped in that time, {listed} fill the places that are left" in scores
    assert f'"More" shows all {len(_labels())} tags' in scores
    iphone = _flat((ROOT / "docs" / "IPHONE.md").read_text())
    assert f"The card shows the {count} you tapped most in the last {window} days" in iphone and f"it starts with {listed}." in iphone
    # The feature tour names no tag: which ones stand before "More" is each person's own.
    tour = re.search(r'Feature\(id: "your-tags".+?line: "([^"]+)"', (CORE / "FeatureTour.swift").read_text(), re.S).group(1)
    assert "under More" in tour and not [label for label in _labels() if label.lower() in tour.lower()]
    card = _flat(_card())
    assert "let short = TagShortList.tags(log, on: day, today: today, always: tapped.union(asks.map(\\.tag)))" in card
    # A tag that isn't tapped counts as not happened, so the card says that the ones behind "More" do too.
    assert "Once one is on, the tags you leave out count as no, also those under More. " in TAGS.read_text()
    assert 'the tags you leave out count as no, also those behind "More", and the card says so' in iphone
    # "More" stays away when it has neither tags nor the rule to show.
    assert "if more || hidesTags || rows.isEmpty { MoreTagsButton(isOpen: $more, hidesTags: hidesTags) }" in card
    # What was tapped here stays on the card until its day changes.
    assert "tapped.formUnion(previous.tags(on: day).union(log.tags(on: day)))" in card
    assert ".onChange(of: day) { _, _ in saveFailed = false undo = nil tapped = [] }" in card
    # Its pictures: every tag with "More" open, and the card from its title down at the largest text size.
    shots = (ROOT / "tools" / "ios_screenshots.sh").read_text()
    assert 'shot "10a-all-tags-$look" all-tags ' in shots and 'shot "10a2-tags-largest-$look" tags ' in shots
    today = (APP / "TodayView.swift").read_text()
    assert '"tags", "end", "evening-tags", "all-tags",' in today and 'screen == "tags"' in today


def test_the_tags_are_kept_in_their_own_file_next_to_ring_db():
    assert 'public static let name = "day-tags.json"' in TAGS.read_text()
    privacy = _flat((ROOT / "docs" / "PRIVACY.md").read_text())
    assert "`Library/Application Support/Ring/day-tags.json` in the app" in privacy
    assert "`day-tags.json.damaged`" in privacy
    assert "The copies Your backups saves hold the tags, the morning check-ins and the personal experiments since 0.7.1." in privacy
    card = _card()
    # The folder ring.db is in, made as ring.db's is.
    store = card[card.index("enum DayTagStore"):card.index("struct DailyTagsCard")]
    assert "try RingFolder.file(DayTagFile.name)" in store
    # Never the settings storage: not in the card, and no line of the app that uses the settings storage
    # mentions a tag.
    for word in ("UserDefaults", "@AppStorage", "@SceneStorage", "JSONEncoder"):
        assert word not in card, word
    storage = re.compile(r"UserDefaults|@AppStorage|@SceneStorage|forKey:|defaults\.(set|object|removeObject)")
    for path in sorted((ROOT / "ios" / "RingDiary").rglob("*.swift")):
        for line in path.read_text().splitlines():
            if storage.search(line):
                assert "tag" not in line.lower(), f"{path.name}: {line.strip()}"


def test_the_card_saves_only_through_the_file_and_never_in_sample_mode():
    card = _card()
    assert card.count("DayTagFile.save(") == 1
    # No other write: the folder is made only by RingFolder, as ring.db's is.
    for word in (".write(", "createDirectory(", "FileHandle", "createFile", "removeItem", "moveItem", "copyItem"):
        assert word not in card, word
    # The card draws the tags in the order of TagKind, never sorted: all of them, or TagShortList's.
    assert "ForEach(more ? TagKind.allCases : short, id:" in card
    assert "return TagKind.allCases.filter(shown.contains)" in SHORT.read_text()
    assert ".sorted" not in card and "sorted(" not in card
    change = card[card.index("private func change("):]
    change = change[:change.index("\n    }\n")]
    # The change is made to what the file has now (a restored backup may have added days since the card read it). The
    # screen changes only after a save that worked, and not at all from a file that could not be read.
    assert "guard let was = saves ? DayTagStore.read() : contents, var log = was.shownLog else { return failed() }" in change
    assert change.index("guard saves else") < change.index("DayTagFile.save(")
    assert change.index("DayTagFile.save(") < change.rindex("(contents, undo) = (.log(log), next)")
    # Undo puts back this day alone, and goes away once a restored backup has changed the day.
    assert "change({ undo.apply(to: &$0) }, recordUndo: false)" in card
    assert "if let log = read.shownLog, undo?.holds(in: log) == false { undo = nil }" in card
    assert "if let notice = contents.notice { ChartCaption(notice) }" in " ".join(card.split())
    # In sample mode the file is not read either (and no folder is made): the card starts from no file.
    assert card.count("DayTagStore.read()") == 2
    load = card[card.index("private func load() {"):]
    load = load[:load.index("\n    }\n")]
    assert load.index("guard readsFile else {") < load.index("return") < load.index("DayTagStore.read()")
    assert "contents = contents ?? DayTagFile.Contents.none" in load
    # Read when the card appears and when a restored backup added entries.
    assert ".onAppear { load() if opensMore { more = true } }" in _flat(card)
    assert ".onChange(of: version) { _, _ in load() }" in card
    retry = card[card.index("} else if contents == .unreadable {"):]
    retry = retry[:retry.index('Text("Try again")')]
    assert "Button { load() } label: {" in retry
    # The button's whole 44-point frame takes the tap, not only its text.
    label = card[card.index('Text("Try again")'):]
    label = label[:label.index("\n                    }")]
    assert ".frame(minWidth: 44, minHeight: 44)" in label and ".contentShape(Rectangle())" in label
    today = _flat((APP / "TodayView.swift").read_text())
    assert today.count("DailyTagsCard(") == 1
    # The card's day, its nights and whether last night is in come from one reading of the clock, taken again every
    # minute, never from the day the day list was last read on.
    # The card sits in a FoldCard (folded cards on Today), which only wraps it; the clock is the page's own
    # TimelineView, read again every minute (it also picks the moment of the day, TodayMoment).
    assert ("TimelineView(.everyMinute) { context in let now = DashboardDates.fixedNow ?? context.date "
            "let minute = DashboardDates.nowMinute(now) ") in today
    assert ('FoldCard(key: "tags", alwaysOpen: open || moment == .evening || moment == .night) { '
            "let clockDay = DashboardDates.wallDay(now) ?? today "
            "let tags = TagComparison.tagDay(page: page.iso, today: clockDay, "
            "minuteOfDay: minute, wakeMinute: ring.wakeMinute) "
            "DailyTagsCard(day: tags.day, note: tags.note, today: clockDay, lastNightIn: ring.lastNightIn(at: now), "
            "trends: dash.index?.trends ?? [], saves: live && !ring.isDemo, readsFile: !ring.isDemo, "
            "evening: ExperimentAsk.asks(day: tags.day, today: clockDay, minuteOfDay: minute), "
            'version: ring.entriesVersion, opensMore: ring.isDemo && model.demoScreen == "all-tags") } '
            '.id("tags")') in today
    model = _flat((APP / "RingSyncModel.swift").read_text())
    assert "func lastNightIn(at now: Date) -> Bool { policy.lastNightSynced(log, now: now, nightEnd: night.end) }" in model
    assert "lastNightIn" not in model.replace("func lastNightIn(at now: Date)", "")
    # The nights compared are the trend days', each with the night that ended on it.
    data = (APP / "DashboardData.swift").read_text()
    assert "nightMinutes = d.night?.lengthMinutes" in data[data.index("struct TrendDay"):]
    assert ("TagComparison.Night(day: $0.iso, inBedMinutes: $0.nightMinutes, restingHR: $0.restingHR)"
            in _flat(card))


def test_the_daily_tags_texts_follow_the_wording_rules():
    literal = re.compile(r'"(?:[^"\\\n]|\\.)*"')
    count = 0
    for name, text in (("DailyTags.swift", TAGS.read_text()), ("TagShortList.swift", SHORT.read_text()),
                       ("DashboardCards.swift", _card())):
        assert "—" not in text, f"{name}: an em-dash"
        for lit in literal.findall(text):
            count += 1
            low = lit.lower()
            for word in ("doctor", "-style", "impact", "pattern"):
                assert word not in low, f"{name}: {lit}"
    assert count > 40   # the labels and sentences were found
