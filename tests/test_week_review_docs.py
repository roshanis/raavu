"""The weekly summary's rules in docs/SCORES.md "Weekly summary" match the constants of WeekReview.swift;
WeekReview.swift, WeekReviewWording.swift and the app's WeekReviewCard.swift have no em-dash and no "doctor"
in a string literal; the app copies each field of a dashboard day from its namesake; the phone's read of
the week sits among the dashboard reads that never write; the screenshots take the "Last week" card; the
Monday notification's words hold no number; and a tap on it opens Trends while every other notification is
handled as before."""
import re
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
CORE = ROOT / "ios" / "RingDiaryCore" / "Sources" / "RingDiaryCore"
REVIEW = CORE / "WeekReview.swift"
WORDING = CORE / "WeekReviewWording.swift"
APP = ROOT / "ios" / "RingDiary" / "RingDiary"
CARD = APP / "WeekReviewCard.swift"

# For each constant of WeekReview, the phrases the doc must hold, built from the parsed values (`c`).
PHRASES = {
    "weekDays": lambda c: [f"of the {c['weekDays']} days or nights"],
    "windowDays": lambda c: [f"the {c['windowDays'] - c['weekDays']} days before that Monday"],
    "minWeekDays": lambda c: [f"{c['minWeekDays']} of the {c['weekDays']} days or nights",
                              f"needs {c['minWeekDays']} of {c['weekDays']} days with data",
                              f"They need {c['minWeekDays']} nights"],
    "minBeforeDays": lambda c: [f"{c['minBeforeDays']} of the {c['windowDays'] - c['weekDays']} for a comparison"],
    "shortestNight": lambda c: [f"{c['shortestNight'] // 60} to {c['longestNight'] // 60} hours"],
    "longestNight": lambda c: [f"{c['shortestNight'] // 60} to {c['longestNight'] // 60} hours"],
    "noiseFactor": lambda c: [f"{c['noiseFactor']:g} × s × √(1/a + 1/b)"],
    "scoreFloor": lambda c: [f"{c['scoreFloor']} points (scores)"],
    "asleepFloor": lambda c: [f"{c['asleepFloor']} minutes (time asleep)"],
    "restingHRFloor": lambda c: [f"{c['restingHRFloor']} bpm (resting heart rate)"],
    "hrvFloor": lambda c: [f"{c['hrvFloor']} ms (HRV)"],
    "stepsFloorMin": lambda c: [f"{c['stepsFloorMin']} steps, whichever is more"],
    "stepsFloorShare": lambda c: [f"{c['stepsFloorShare']}% of the earlier value"],
    "stepsRounding": lambda c: [f"steps to the nearest {c['stepsRounding']}",
                                f"up to a multiple of {c['stepsRounding']}"],
    "stepGoal": lambda c: [f"{c['stepGoal']:,} steps or more"],
}


def _constants():
    """{"minWeekDays": 4, "noiseFactor": 2.0, ...}: every `public static let NAME = NUMBER` of WeekReview."""
    found = {}
    for name, value in re.findall(r"public static let (\w+) = ([0-9_.]+)\b", REVIEW.read_text()):
        value = value.replace("_", "")
        found[name] = float(value) if "." in value else int(value)
    return found


def _section():
    """The "Weekly summary" section of docs/SCORES.md, on one line, so a phrase is found however it is wrapped."""
    doc = (ROOT / "docs" / "SCORES.md").read_text()
    start = doc.index("\n## Weekly summary\n")
    end = doc.index("\n## ", start + 1)
    return " ".join(doc[start:end].split())


def test_the_weekly_summary_rules_in_scores_md_match_the_code():
    c = _constants()
    # Every public static let NAME = NUMBER of WeekReview has its phrases here.
    assert set(c) == set(PHRASES), set(c) ^ set(PHRASES)
    assert c["shortestNight"] % 60 == 0 and c["longestNight"] % 60 == 0
    section = _section()
    for name, phrases in PHRASES.items():
        for phrase in phrases(c):
            assert phrase in section, f"{name}: {phrase!r} is not in docs/SCORES.md \"Weekly summary\""
    # The step goal is the dashboard's own.
    dashboard = (CORE / "Dashboard.swift").read_text()
    goal = re.search(r"public static let stepGoal = ([0-9_]+)", dashboard).group(1).replace("_", "")
    assert int(goal) == c["stepGoal"]


def test_the_weekly_summary_texts_follow_the_wording_rules():
    literal = re.compile(r'"(?:[^"\\\n]|\\.)*"')
    count = 0
    for path in (REVIEW, WORDING, CARD):
        text = path.read_text()
        assert "\u2014" not in text, f"{path.name}: an em-dash"
        for lit in literal.findall(text):
            count += 1
            assert "\u2014" not in lit, f"{path.name}: {lit}"
            assert "doctor" not in lit.lower(), f"{path.name}: {lit}"
    assert count > 30   # the wording file's sentences were found


def _code(path):
    """Swift source without // comments, so documentation never counts as code."""
    return "\n".join(line.split("//", 1)[0].rstrip() for line in path.read_text().splitlines())


# Each WeekDay field and the DashboardDay value it is copied from (`m` is `d.scores.metrics`).
WEEK_DAY_COPY = {
    "iso": "d.date.iso",
    "hasData": "d.hasData",
    "sleep": "d.scores.sleep.score",
    "sleepOwnHours": "d.scores.ownYardsticks.contains(.sleepHours)",
    "sleepWithFixedHours": "d.scores.sleepWithOnly[[]]",
    "sleepCouldBe": "d.scores.sleepCouldBe[[.sleepHours]]",
    "readiness": "d.scores.readiness.score",
    "readinessCalibrating": "d.scores.readiness.calibrating",
    # Learning when either range was learning that day, and on a day without ranges (scored on version 1).
    "readinessLearning": "d.scores.readiness.ranges.map { $0.hrv.state == .learning "
                         "|| $0.restingHR.state == .learning } ?? true",
    "readinessParts": "d.scores.readinessBasis.parts",
    "activity": "d.scores.activity.score",
    "steps": "m.steps",
    "restingHR": "m.restingHR",
    "hrvNight": "m.hrvNight",
    "nightMinutes": "d.night?.lengthMinutes",
    "nightStartMinute": "d.night?.start.minuteOfDay",
    "nightEndMinute": "d.night?.end.minuteOfDay",
    "stageMinutes": "Dictionary(d.stageTotals.map { ($0.stage, $0.minutes) }, uniquingKeysWith: +)",
}


def test_the_week_day_copy_takes_each_field_from_its_namesake():
    data = _code(APP / "DashboardData.swift")
    block = data[data.index("extension WeekDay {"):]
    block = block[:block.index("\n}\n")]
    assert "let m = d.scores.metrics" in block
    call = block[block.index("self.init("):]
    # One labelled argument per line: "name: value," (the last one without its comma).
    pairs = re.findall(r"^\s*(\w+): (.+?),?$", call, re.M)
    copied = {name: " ".join(value.split()) for name, value in pairs}
    assert len(pairs) == len(copied), "a field is copied twice"
    assert copied == WEEK_DAY_COPY
    # Every field of RingDiaryCore's WeekDay is copied, in the order of its init.
    fields = re.findall(r"^    public var (\w+):", REVIEW.read_text().split("public struct WeekDay", 1)[1]
                        .split("\n}\n", 1)[0], re.M)
    assert [name for name, _ in pairs] == fields
    # A day without ranges counts as learning (design 4.3 and 12 item 1).
    assert "?? true" in block and "?? false" not in block


def test_the_week_review_read_is_read_only():
    store = _code(APP / "PhoneRingStore.swift")
    # Between dashboardIndex and RunningEngine, so test_the_dashboard_reads_never_write covers it.
    start, end = store.index("func dashboardIndex("), store.index("final class RunningEngine")
    at = store.index("func weekReview(now: Date) throws -> WeekReview?")
    assert start < at < end
    assert store.count("func weekReview(") == 1
    body = store[at:store.index("\n    }\n", at)]
    # It refuses while a sync runs, as its neighbours do, and reads through the dashboard's own reads.
    assert body.split("\n")[1].strip() == "guard !syncing else { throw StoreError.busy }"
    assert "history.dashboardDays(through: end, count: WeekReview.windowDays)" in body
    assert body.count("history.sleepBalance(for: end)") == 1
    for word in ("record(", "recordBattery(", "importMacBackup(", "withNoDeletes", "syncSession", "execute("):
        assert word not in body, word
    # Its cache is emptied where the dashboard's caches are.
    changed = store[store.index("private func dataChanged()"):]
    changed = changed[:changed.index("\n    }\n")]
    assert "dashboardCache = nil" in changed and "weekCache = nil" in changed


def test_the_last_week_card_has_its_screenshot():
    shots = (ROOT / "tools" / "ios_screenshots.sh").read_text().splitlines()
    trends = next(k for k, line in enumerate(shots) if line.strip().startswith('shot "08-trends-$look" trends '))
    assert shots[trends + 1].strip().startswith('shot "08a-trends-week-$look" trends-week ')
    assert shots[trends + 2].strip().startswith('shot "08a2-trends-week-more-$look" trends-week-more ')
    # Both sample mode values open the Trends tab.
    tabs = _code(APP / "TodayView.swift")
    assert ('case "trends", "trends-day", "trends-recovery", "trends-30", "trends-week", "trends-week-more",\n'
            '                 "trends-scores", "trends-scores-low", "dream-diary": tab = .trends' in tabs)
    # In sample mode the card's "More about last week" is open for the two week values and closed for every
    # other; outside sample mode the card gets nil and leaves the stored state alone.
    trends_screen = " ".join(_code(APP / "TrendsScreen.swift").split())
    assert ('openMore: model.isDemo ? (model.demoScreen == "trends-week" '
            '|| model.demoScreen == "trends-week-more") : nil)') in trends_screen
    card = _code(CARD)
    assert "var openMore: Bool?\n" in card
    assert card.count("openMore") == 3
    # The value is set each time the card appears: in the only .onAppear, the last modifier of the card's
    # DashCard, and nothing else in the card writes the stored state.
    assert ("\n        }\n        .onAppear {\n            if let openMore { more = openMore }\n        }\n    }\n"
            in card)
    assert card.count(".onAppear") == 1 and "onDisappear" not in card and "more.toggle" not in card
    writes = [ln.strip() for ln in card.splitlines() if re.search(r"(?<![\w$])more\s*=(?!=)", ln)]
    assert writes == ['@SceneStorage("week.more") private var more = false', "if let openMore { more = openMore }"]
    # trends-week-more scrolls to the card's disclosure once the days and the week are in (or the wait ends):
    # the id is the disclosure's own modifier, right after its label and tint and before the closing caption.
    assert card.count('.id("trends-week-more")') == 1
    assert ('                } label: {\n'
            '                    Text(WeekReviewWording.moreTitle).font(DashFont.body).foregroundStyle(Ink.secondary)\n'
            '                }\n'
            '                .tint(Ink.secondary)\n'
            '                .id("trends-week-more")\n'
            '                missing(main)\n'
            '                ChartCaption(WeekReviewWording.caption)\n') in card
    assert card.index("DisclosureGroup(isExpanded: $more)") < card.index('.id("trends-week-more")') \
        < card.index("ChartCaption(WeekReviewWording.caption)")
    assert ('screen == "trends-day" || screen == "trends-recovery" || screen == "trends-30" '
            '|| screen == "trends-week-more"' in trends_screen)
    assert "for _ in 0..<30 where dash.index == nil || dash.week == nil {" in trends_screen
    assert 'proxy.scrollTo(screen == "trends-30" ? "trends-recovery" : screen, anchor: .top)' in trends_screen
    for doc in ("IPHONE.md", "APP-DESIGN.md"):
        text = (ROOT / "docs" / doc).read_text()
        assert "`trends-week`" in text and "`trends-week-more`" in text, doc


def test_a_row_without_a_value_is_one_line():
    """The card draws only the rows that have a value, and one line for the others after each of its two lists."""
    card = " ".join(_code(CARD).split())
    assert "let shown = list.filter { $0.missing == nil }" in card
    assert "if let line = WeekReviewWording.missingLine(list) { ChartCaption(line) }" in card
    assert card.count("rows(main)") == card.count("missing(main)") == 1
    assert card.count("rows(others) missing(others)") == 1
    assert "–" not in card
    line = "Readiness (still learning your usual on 7 of 7 days with a score)"
    for doc in ("SCORES.md", "IPHONE.md"):
        assert f"No value for last week: {line}" in (ROOT / "docs" / doc).read_text(), doc


def test_the_weekly_notification_has_no_numbers():
    code = _code(WORDING) + "\n"   # the enum is the last thing in the file
    block = code[code.index("public enum WeekReminder {"):]
    block = block[:block.index("\n}\n")]
    texts = dict(re.findall(r'public static let (title|body) = "((?:[^"\\\n]|\\.)*)"[ \t]*\n', block))
    assert set(texts) == {"title", "body"}
    for name, text in texts.items():
        assert not re.search(r"\d", text), f"WeekReminder.{name}: {text!r}"
        assert "\\(" not in text, f"WeekReminder.{name} is built from values: {text!r}"
    # The app's Monday notification takes its words from there, and removes only its own pending requests.
    model = _code(APP / "RingSyncModel.swift")
    plan = model[model.index("private func planWeekReminders() {"):]
    plan = plan[:plan.index("\n    }\n")]
    assert re.search(r"content\.title = WeekReminder\.title[ \t]*\n", plan)
    assert re.search(r"content\.body = WeekReminder\.body[ \t]*\n", plan)
    assert plan.count("content.title") == 1 and plan.count("content.body") == 1 and "subtitle" not in plan
    assert ".filter { $0.hasPrefix(WeekReminder.idPrefix) }" in plan
    assert "removeAllPendingNotificationRequests" not in model and "removeAllDeliveredNotifications" not in model


def _braced(code, at):
    """The text from the first `{` at or after `at` to the `}` that closes it, both included."""
    start = code.index("{", at)
    depth = 0
    for k in range(start, len(code)):
        if code[k] == "{":
            depth += 1
        elif code[k] == "}":
            depth -= 1
            if depth == 0:
                return code[start:k + 1]
    raise AssertionError("no closing brace")


def _statements(block):
    """The lines of a `{ ... }` block, stripped, without the braces and blank lines."""
    return [line.strip() for line in block[1:-1].splitlines() if line.strip()]


def test_a_tap_on_the_monday_notification_opens_trends_and_nothing_else():
    router = _code(APP / "NotificationRouter.swift")
    # The delegate implements two methods: didReceive (taps) and willPresent, which shows only the early-warning
    # notice while the app is open (Codex's review); no other file has willPresent.
    assert "final class NotificationRouter: NSObject, UNUserNotificationCenterDelegate {" in router
    assert re.findall(r"\bfunc (\w+)", router) == ["userNotificationCenter", "userNotificationCenter"]
    at = router.index("func userNotificationCenter(")
    head = " ".join(router[at:router.index("{", at)].split())
    assert head == ("func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: "
                    "UNNotificationResponse, withCompletionHandler completionHandler: @escaping () -> Void)")
    for path in sorted(APP.glob("*.swift")):
        if path.name != "NotificationRouter.swift":
            assert "willPresent" not in _code(path), path.name
    # The completion handler is called exactly once on every path: a defer that is the method's first statement
    # (so no return comes before it) is the handler's only use besides its parameter.
    body = _braced(router, at)
    assert _statements(body)[0] == "defer { completionHandler() }"
    assert len(re.findall(r"\bcompletionHandler\b", body)) == 1
    # Only a tap (the default action) asks for a tab, on the main actor: the weekly summary's category for Trends,
    # the early-warning notice's for Today and the dream question's for the diary on Trends. The other notifications of the app have no category, so a tap on
    # them changes nothing. The whole body, in this order: the guard comes before any request.
    assert " ".join(body.split()) == (
        "{ defer { completionHandler() } "
        "guard response.actionIdentifier == UNNotificationDefaultActionIdentifier else { return } "
        "switch response.notification.request.content.categoryIdentifier { "
        "case WeekReminder.category: Task { @MainActor in RingSyncModel.shared.requestedTab = .trends } "
        "case DriftNotice.category: "
        "Task { @MainActor in RingSyncModel.shared.requestedTab = .today } "
        "case DreamNotice.category: "
        "Task { @MainActor in RingSyncModel.shared.requestedDreams = true "
        "RingSyncModel.shared.requestedTab = .trends } "
        "default: return } }")
    model = _code(APP / "RingSyncModel.swift")
    assert model.count("categoryIdentifier") == 3
    assert "content.categoryIdentifier = WeekReminder.category\n" in model
    assert "content.categoryIdentifier = DriftNotice.category\n" in model
    assert "content.categoryIdentifier = DreamNotice.category\n" in model
    # The router is a stored property of RingSyncModel (the center's delegate is weak), the app's only router.
    cls = model[model.index("final class RingSyncModel: ObservableObject {"):]
    held = re.search(r"^    private let router = NotificationRouter\(\)$", cls, re.M)
    assert held and cls[:held.start()].count("{") - cls[:held.start()].count("}") == 1
    assert sum(_code(p).count("NotificationRouter(") for p in APP.glob("*.swift")) == 1
    # It becomes the delegate in start(), before start's first guard, and nowhere else.
    start = _braced(model, model.index("    func start() {"))
    assert _statements(start)[0] == "UNUserNotificationCenter.current().delegate = router"
    assert start.index(".delegate = router") < start.index("guard ")
    # (The dream diary's recorder and player have delegates of their own.)
    assert sum(len(re.findall(r"(?<!recorder)(?<!player)\.delegate\s*=", _code(p))) for p in APP.glob("*.swift")) == 1
    assert "@Published var requestedTab: AppTab? = nil\n" in model
    # The tabs open the tab asked for and clear the request, also one made before they appeared. The first screen,
    # which has no tabs, clears it at once, so an old request never switches the tabs later. Nothing else sets it.
    tabs = _code(APP / "TodayView.swift")
    main = tabs[tabs.index("struct MainTabs: View {"):tabs.index("final class ScrubClock")]
    assert ("        .onChange(of: ring.requestedTab, initial: true) { _, requested in\n"
            "            guard let requested else { return }\n"
            "            if requested == .today { showExperiments = false }\n"
            "            tab = requested\n"
            "            ring.requestedTab = nil\n"
            "        }\n" in main)
    # Without a ring the app opens on Today as well, which has the way to set one up (0.7.2), so nothing competes with it.
    assert "tab = .ring" not in main.replace('"doctor-report": tab = .ring', "")
    root = _code(APP / "RingDiaryApp.swift")
    setup = root[root.index("} else {", root.index("struct RootView: View {")):]
    setup = setup[:setup.index("\n            }\n")]
    assert " ".join(setup.split()) == ("} else { SetupView() .onChange(of: ring.requestedTab, initial: true) "
                                        "{ _, requested in if requested != nil { ring.requestedDreams = false ring.requestedTab = nil } }")
    sets = sorted((p.name, value) for p in APP.glob("*.swift")
                  for value in re.findall(r"\brequestedTab\s*=(?!=)\s*([^\s}]+)", _code(p)))
    assert sets == [("NotificationRouter.swift", ".today"), ("NotificationRouter.swift", ".trends"),
                    ("NotificationRouter.swift", ".trends"), ("RingDiaryApp.swift", "nil"), ("TodayView.swift", "nil")]


def test_only_the_early_warning_notice_shows_while_the_app_is_open():
    router = _code(APP / "NotificationRouter.swift")
    at = router.index("willPresent notification: UNNotification")
    body = _braced(router, router.rindex("func userNotificationCenter(", 0, at))
    assert " ".join(body.split()) == (
        "{ if notification.request.content.categoryIdentifier == DriftNotice.category { "
        "completionHandler([.banner, .list, .sound]) } else { completionHandler([]) } }")
