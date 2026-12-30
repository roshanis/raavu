"""Four moments on Today: what comes first follows the time of day. The rules (which moment, the order, the
wording) are RingDiaryCore's TodayMoment, run by TodayMomentTests and PromiseDisplayTests; this file checks
that the screen uses them, that the switch and the screenshots exist, and the docs."""
import re

from test_folded_cards import APP, CORE, HERE, _body, _code

TODAY = _code(APP / "TodayView.swift")
CARDS = _body(TODAY, "func dayCards(")
MOMENT = _code(CORE / "TodayMoment.swift")


def _slots():
    enum = _body(MOMENT, "public enum Slot")
    return re.findall(r"\b(\w+)(?: = \"\w+\")?(?=[,\n])", enum.split("{", 1)[1].replace("case ", ""))


def test_every_slot_is_drawn_once_and_the_order_comes_from_core():
    assert "ForEach(TodayMoment.order(moment), id: \\.self) { slot in" in CARDS
    cases = re.findall(r"case \.(\w+):", CARDS)
    assert sorted(cases) == sorted(set(cases))
    assert set(cases) == {s for s in _slots() if s}


def test_the_moment_is_never_used_for_a_past_or_covered_day_and_the_switch_turns_it_off():
    pick = _body(TODAY, "func todayMoment(")
    assert "guard isToday, live, !waiting, !privacyMode else { return nil }" in pick
    assert "sameOrderAllDay: sameOrderAllDay" in pick
    assert "@AppStorage(TodayMoment.sameOrderKey) private var sameOrderAllDay = false" in TODAY
    ring = _code(APP / "SettingsPage.swift")
    assert "Toggle(TodayMoment.switchTitle, isOn: $sameOrderAllDay)" in ring
    assert "@AppStorage(TodayMoment.sameOrderKey) private var sameOrderAllDay = false" in ring
    assert "TodayMoment.switchNote" in ring


def test_the_moment_cards_read_no_store_and_write_nothing():
    cards = _code(APP / "MomentCards.swift")
    for word in ["UserDefaults", "AppStorage", "FileManager", "PhoneRingStore", "sqlite", "URLSession", ".write("]:
        assert word not in cards, word
    for word in ["import SQLite", "RingKit", "FileManager", "URLSession", "SwiftUI"]:
        assert word not in MOMENT, word


def test_the_night_page_shows_no_scores():
    night = _body(_code(APP / "MomentCards.swift"), "struct NightPageCard")
    for word in ["score", "Score", "Chart", "readiness", "sleep", "steps"]:
        assert word not in night, word


def test_screenshots_and_docs():
    shots = (HERE / "tools" / "ios_screenshots.sh").read_text()
    for name in ["morning=8:15", "day=14:10", "evening=20:30", "night=3:00", 'shot "15-moment-${pair%%=*}-$1"',
                 'moment_shots "$look"', "--sync 14:02", "--sync 20:18 --night-end 07:42"]:
        assert name in shots, name
    # The afternoon and evening pictures have their own sample sync, the same in the app and the data.
    sync = _code(APP / "RingSyncModel.swift")
    assert 'screen == "moment-day" ? (14, 2) : screen == "moment-evening" ? (20, 18) : (7, 42)' in sync
    # The evening picture's 06:30 wake-up is set for that launch only: nothing is written to the settings.
    demo = _body(sync, "private func loadDemo(")
    assert 'if screen == "moment-evening" { wakeMinute = 6 * 60 + 30 }' in demo
    assert "defaults.set" not in demo
    model = _code(APP / "SummaryModel.swift")
    for line in ['case "moment-day": (14, 10)', 'case "moment-evening": (20, 30)', 'case "moment-night": (3, 0)']:
        assert line in model, line
    for name in ["README.md", "CHANGELOG.md", "docs/IPHONE.md", "docs/SCORES.md"]:
        text = (HERE / name).read_text()
        assert "Same order all day" in text, name
    assert "## Four moments on Today" in (HERE / "docs" / "SCORES.md").read_text()


def test_V3_grey_text_keeps_its_contrast_over_the_moment_tint_in_both_modes():
    from test_ambient_look import _over
    from test_app_colours import contrast
    wash = _body(_code(APP / "MomentCards.swift"), "struct MomentWash")
    pattern = (r"case \.(\w+): return Color\(light: 0x(\w{6}), dark: 0x(\w{6}), "
               r"lightAlpha: ([\d.]+), darkAlpha: ([\d.]+)\)")
    tints = re.findall(pattern, _body(wash, "static func tint("))
    assert [t[0] for t in tints] == ["morning", "day", "evening"]
    # No stronger band in the wash itself any more: the strong colour is the header's own (MomentGlow).
    assert "crown" not in wash and ".frame(height: 620)" in wash
    assert "case .night: return NightPageCard.ground" in wash
    palette = (HERE / "ios" / "RingDiary" / "Shared" / "Palette.swift").read_text()
    page = re.search(r"static let page = Color\(light: 0x(\w{6}), dark: 0x(\w{6})\)", palette).groups()
    grey = re.search(r"static let secondary = Color\(light: 0x(\w{6}), dark: 0x(\w{6})\)", palette).groups()
    for name, light, dark, la, da in tints:
        for mode, (tint, alpha) in enumerate(((light, float(la)), (dark, float(da)))):
            ratio = contrast(grey[mode], _over(tint, alpha, page[mode]))
            assert ratio >= 4.5, (name, mode, round(ratio, 2))
    # Decoration only, left out with Increase Contrast, and only in the Ambient look on an uncovered page.
    for line in [".allowsHitTesting(false)", ".accessibilityHidden(true)", "if contrast != .increased"]:
        assert line in wash, line
    shown = _body(TODAY, "func shownMoment(")
    assert "AmbientLook.look(stored: lookRaw) == .ambient && !privacyMode && moment != .night" in shown
    assert "tinted: ambient ? moment : nil" in shown
    assert "} else if let tinted = shown.tinted {\n                        MomentWash(moment: tinted)" in TODAY
    assert ".environment(\\.colorScheme, shown.nightPage ? .dark : colorScheme)" in TODAY
    # The bar is clear at the top only while a colour or the night page is behind it.
    assert ".dashPage(barAlwaysShown: shown.tinted == nil && !shown.nightPage)" in TODAY
    assert "momentTitle: shown.title" in TODAY and "if !shown.nightPage {" in TODAY


def test_codex_review_fixes_on_pr_162():
    """The five findings of Codex's review of 4daf57f."""
    cards = _code(APP / "MomentCards.swift")
    # 1. Privacy mode (P2): no moment at all, so the title, the colour and the night page, which follow the
    #    bedtime and so the sleep need, never show while the readings are covered.
    moment = _body(TODAY, "func todayMoment(")
    assert "guard isToday, live, !waiting, !privacyMode else { return nil }" in moment
    #    The moment keeps the sleep need it was read with: a sync does not move the cards under a reader.
    assert "let need = momentNeedDay == page.iso ? momentNeed : page.balance?.needMinutes" in moment
    hold = _body(TODAY, "func holdMoment(")
    for line in ["momentClock = Date()", "momentNeedDay = dash.shownPage?.iso",
                 "momentNeed = dash.shownPage?.balance?.needMinutes"]:
        assert line in hold, line
    for line in [".onAppear { holdMoment(); readNewDay() }",
                 ".onChange(of: dash.shownPage?.iso) { _, _ in holdMoment(); readNewDay() }",
                 "if phase == .active { holdMoment() }"]:
        assert line in TODAY, line
    # Only holdMoment sets them (the other "momentClock = Date()" is the @State's first value).
    assert TODAY.count("momentClock = Date()") == 2 and TODAY.count("momentNeed = ") == 1
    # 2. The battery estimate counts from its last reading: the reading's age goes to the rule.
    battery = _body(TODAY, "func tonightBattery(")
    #    Its age is taken on the ring's wall clock (WallMinute.age, tested in UTC, Brisbane and Chicago in
    #    RingTimeTests), never as a real instant, which would add the phone's UTC offset (Codex's second review).
    assert "battery?.minutesSinceLastReading(now: now)" in battery
    assert "timeIntervalSince" not in battery and "levels" not in battery
    data = _code(APP / "DashboardData.swift")
    assert "latest = b.latest" in data
    assert "latest.flatMap { $0.time.age(at: now, timeZone: .current) }" in data
    time = (HERE / "ios" / "RingKit" / "Sources" / "RingTime" / "WallMinute.swift").read_text()
    assert "WallMinute(instant: instant, timeZone: timeZone)?.minutes(since: self)" in time
    assert "minutesSinceReading: since" in battery
    # 3. No "0 steps" for steps never read, on either card.
    assert cards.count("TodayMoment.stepsValue(steps: page.steps, read: stepsReadAt != nil)") == 2
    assert "page.steps ?? 0" not in cards
    day = _body(cards, "struct YourDayCard")
    assert "if stepsReadAt == nil {" in day and "TodayMoment.noStepsYet" in day
    # 4. The chart (now the day ribbon) ends at the last hour read and VoiceOver reads the same cutoff.
    chart = _body(cards, "struct DayRibbon")
    assert "TodayMoment.ribbonPoints(ribbon.today, throughHour: ribbon.throughHour)" in chart
    assert ".accessibilityValue(TodayMoment.ribbonSummary(ribbon))" in chart
    # 5. "Back to Good night" sits on the numbers page, in the phone's own appearance: adaptive ink over the
    #    band, 4.5:1 or more in light and in dark, and never the night page's fixed amber.
    back = _body(cards, "struct BackToNightButton")
    assert ".foregroundStyle(Ink.primary)" in back and "NightPageCard.amber" not in back
    from test_ambient_look import _over
    from test_app_colours import contrast
    palette = (HERE / "ios" / "RingDiary" / "Shared" / "Palette.swift").read_text()
    page = re.search(r"static let page = Color\(light: 0x(\w{6}), dark: 0x(\w{6})\)", palette).groups()
    ink = re.search(r"static let primary = Color\(light: 0x(\w{6}), dark: 0x(\w{6})\)", palette).groups()
    band = re.search(r"static let band = Color\(light: 0x(\w{6}), dark: 0x(\w{6}), lightAlpha: ([\d.]+), "
                     r"darkAlpha: ([\d.]+)\)", palette).groups()
    for mode in (0, 1):
        ground = _over(band[mode], float(band[2 + mode]), page[mode])
        assert contrast(ink[mode], ground) >= 4.5, mode


def test_the_strong_moment_colour_belongs_to_the_header_and_its_text_stays_readable():
    """The owner, on 0.4.1: "the color are too subtle. can you make it more expressive". The strong colour
    sits behind the day header only and scrolls away with it; everything written on it is Ink.primary."""
    from test_ambient_look import _over
    from test_app_colours import contrast
    cards = _code(APP / "MomentCards.swift")
    wash = _body(cards, "struct MomentWash")
    pattern = (r"case \.(\w+): return Color\(light: 0x(\w{6}), dark: 0x(\w{6}), "
               r"lightAlpha: ([\d.]+), darkAlpha: ([\d.]+)\)")
    tints = re.findall(pattern, _body(wash, "static func tint("))
    glows = re.findall(pattern, _body(wash, "static func glow("))
    assert [g[:3] for g in glows] == [t[:3] for t in tints] and len(glows) == 3
    palette = (HERE / "ios" / "RingDiary" / "Shared" / "Palette.swift").read_text()
    page = re.search(r"static let page = Color\(light: 0x(\w{6}), dark: 0x(\w{6})\)", palette).groups()
    ink = re.search(r"static let primary = Color\(light: 0x(\w{6}), dark: 0x(\w{6})\)", palette).groups()
    grey = re.search(r"static let secondary = Color\(light: 0x(\w{6}), dark: 0x(\w{6})\)", palette).groups()
    for glow, tint in zip(glows, tints):
        # Expressive: at least 0.4 in light, several times the faint tint.
        assert float(glow[3]) >= 0.4 and float(glow[3]) >= 4 * float(tint[3]), glow[0]
        assert float(glow[4]) > float(tint[4]), glow[0]
        for mode in (0, 1):
            # The glow lies over the wash's tint, over the page.
            under = _over(tint[1 + mode], float(tint[3 + mode]), page[mode])
            ground = _over(glow[1 + mode], float(glow[3 + mode]), under)
            assert contrast(ink[mode], ground) >= 4.5, (glow[0], mode, round(contrast(ink[mode], ground), 2))
            # Grey would fail there, which is why the header switches ink.
            assert contrast(grey[mode], ground) < 4.5, (glow[0], mode)
    glow_view = _body(cards, "struct MomentGlow")
    for line in ["LinearGradient(colors: [glow, glow.opacity(0)], startPoint: .top, endPoint: .bottom)",
                 ".padding(.top, -Self.reach)", ".allowsHitTesting(false)", ".accessibilityHidden(true)"]:
        assert line in glow_view, line
    # It never reaches below the header, where grey text may sit.
    assert ".padding(.bottom" not in glow_view
    header = _body(_code(APP / "DashboardCards.swift"), "struct DayHeader")
    assert "private var quietInk: Color { momentGlow == nil ? Ink.secondary : Ink.primary }" in header
    assert header.count(".foregroundStyle(quietInk)") == 2
    assert "SubtitleLine(text: subtitle, updating: updating, ink: quietInk)" in header
    assert "if let momentGlow { MomentGlow(moment: momentGlow) }" in header
    # Only on a tinted page (Ambient look, not Privacy mode, not the check-in wait, not at night), and
    # never with Increase Contrast.
    assert "momentGlow: contrast == .increased ? nil : shown.tinted)" in TODAY


def test_the_morning_runs_from_five_to_eleven_in_the_docs_as_in_the_rule():
    """The owner: "Morning can be any time after five am when the app is opened". And at 11:15 "Good morning" was too late.
    What the rule does at each minute: TodayMomentTests."""
    rule = (CORE / "TodayMoment.swift").read_text()
    assert "public static let morningMinute = 5 * 60" in rule
    assert "public static let dayMinute = 11 * 60" in rule
    scores = (HERE / "docs/SCORES.md").read_text()
    assert "- **Morning**: from 05:00 to 11:00" in scores
    assert "- **Day**: from 11:00 to 18:00." in scores
    assert "- **Night**: from 30 minutes after bedtime to 05:00." in scores
    assert "belong to the day before until 05:00." in scores
    assert 'in the morning (05:00 to 11:00, "Good morning")' in (HERE / "docs/IPHONE.md").read_text()
    assert '"Good morning" from 05:00 with last night and Readiness' in (HERE / "README.md").read_text()
    changes = (HERE / "CHANGELOG.md").read_text()
    assert "Morning ends at 11:00 on Today" in changes.split("## 0.4.1")[0]
    assert "Good morning from 05:00" in changes.split("## 0.7.4")[0]


def test_yesterdays_page_is_never_shown_as_this_mornings():
    """Codex's review of PR 286: opened again at 05:10, the app had yesterday's scores under "Good morning" until the new day
    was read. When the day is over: TodayMomentTests."""
    over = _body(TODAY, "private var todayIsOver")
    # Never for a past day that is chosen, nor in sample mode, whose day is not the clock's.
    assert "guard !ring.isDemo, let today = dash.index?.today, dash.selected == today," in over
    # By the clock that the moment is held with, so a page that stays open keeps its day.
    assert "DashboardDates.wallDay(momentClock)" in over and "DashboardDates.nowMinute(momentClock)" in over
    assert "return TodayMoment.isOver(today: today, clockDay: clockDay, minuteOfDay:" in over
    assert "private var currentPage: DayPage? { todayIsOver ? nil : dash.shownPage }" in TODAY
    # The title and the cards go by that page. While it is read, the page before stays dimmed, as for any other day.
    assert "let page = currentPage else { return ShownMoment() }" in _body(TODAY, "func shownMoment(")
    content = _body(TODAY, "func phoneContent(")
    assert "if let page = currentPage {" in content and "dash.shownPage" not in content
    assert content.index("if let page = currentPage {") < content.index("} else if let previous = dash.page {")
    # No "Reading…" beside the line that says it couldn't be read.
    assert 'if todayIsOver { return readingNewDay ? "Reading your ring data…" : nil }' in content
    assert "updating: readingNewDay || (" in content
    assert "private var readingNewDay: Bool { todayIsOver && !dash.failed && !dash.busy }" in TODAY
    # A page in front past midnight has no return to the app that would read the new day.
    reread = _body(TODAY, "private func readNewDay(")
    assert "guard todayIsOver else { return }" in reread and "dash.reload(store: ring.dashboardStore, data: PageData(" in reread


def test_the_last_night_card_waits_for_the_sync_in_the_morning():
    """Free Milk's review of PR 286: at 05:30 "Good morning" asked to wear the ring to bed while the ring was still being read."""
    assert "syncing: moment == .morning && nightMayCome)" in CARDS
    card = _body(_code(APP / "DashboardCards.swift"), "struct LastNightCard")
    assert 'EmptyState(syncing ? "No sleep from this night yet. Your ring is syncing…"' in card
    assert ': "No sleep recorded for this night. Wear the ring to bed and sync in the morning.",' in card


def test_the_afternoon_steps_card_draws_the_day_ribbon():
    """The owner picked "option 6", the day ribbon (after Minard), over a copy of another app's chart:
    today's steps hour by hour above a middle line, the person's own usual day below it."""
    cards = _code(APP / "MomentCards.swift")
    steps = _body(cards, "struct StepsNowCard")
    assert "TodayMoment.usualHourly(todayISO: page.iso, history: history)" in steps
    assert "DayRibbon(ribbon: ribbon, caption: TodayMoment.trackLine(projected: pace.projectedTotal))" in steps
    assert "PaceChart" not in cards
    ribbon = _body(cards, "struct DayRibbon")
    # Today above the line, the usual below it, on one shared scale.
    assert 'yStart: .value("Steps", 0.0), yEnd: .value("Steps", Double(p.steps))' in ribbon
    assert 'yStart: .value("Steps", -Double(p.steps)), yEnd: .value("Steps", 0.0)' in ribbon
    assert ".chartYScale(domain: -top...top)" in ribbon
    # Never colour alone: each half has an edge line and a word in the key.
    assert ".foregroundStyle(Metric.activityInk)" in ribbon and '"Today, above"' in ribbon
    assert '"Your usual, below"' in ribbon
    # One VoiceOver element with the whole sentence.
    assert ".accessibilityElement(children: .ignore)" in ribbon
    core = (HERE / "ios" / "RingDiaryCore" / "Sources" / "RingDiaryCore" / "TodayMoment.swift").read_text()
    for gone in ("chartPoints", "chartSummary", "usualCumulative"):
        assert gone not in core and gone not in cards
