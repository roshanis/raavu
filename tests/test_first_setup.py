"""The first setup's screens are wired to the model. Their rules and words: FirstSetupTests (Swift)."""
import re
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
APP = ROOT / "ios/RingDiary/RingDiary"
SETUP = (APP / "SetupView.swift").read_text(encoding="utf-8")
MODEL = (APP / "RingSyncModel.swift").read_text(encoding="utf-8")


def _func(head: str) -> str:
    start = MODEL.index(head)
    return MODEL[start:MODEL.index("\n    }\n", start)]


def _view(name: str) -> str:
    start = SETUP.index(f"struct {name}")
    return SETUP[start:SETUP.index("\n}\n", start)]


def test_each_step_has_its_screen_and_the_app_asks_the_rule():
    for case, view in (("nil", "SetupQuestion"), (".ring?", "SetupRing"), (".example?", "SetupExample"), (".tour?", "SetupTour")):
        assert f"case {case}: {view}()" in SETUP
    root = (APP / "RingDiaryApp.swift").read_text(encoding="utf-8")
    assert "if !FirstSetup.isShown(step: ring.setupStep," in root
    assert "newerDatabase: ring.syncProblem == .dataFromNewerVersion)" in root


def test_it_starts_with_the_question_and_searches_only_when_asked():
    question = _view("SetupQuestion")
    assert "FirstSetup.question" in question and "SetupMainButton(FirstSetup.yes) { ring.startWithRing() }" in question
    assert "SetupSecondButton(FirstSetup.no) { ring.showExample() }" in question
    # The search is what makes iOS ask about Bluetooth: neither answer starts it, only the button on the ring's screen.
    for head in ("func startWithRing()", "func showExample()", "func backToQuestion()", "func leaveSetup()", "func finishSetup()"):
        assert "findRing" not in _func(head) and "makeLink" not in _func(head), head
    assert "ring.findRing()" not in question + _view("SetupExample") + _view("SetupTour")


def test_the_changes_on_the_ring_are_said_before_a_ring_can_be_tapped():
    ring = _view("SetupRing")
    # One line with all three effects (FirstSetupTests), before the search and above the first ring, so it is read before a
    # ring can be tapped, by eye and with VoiceOver, also on the way from "Choose another ring", which searches at once.
    assert "SetupNote(FirstSetup.beforeTheSearch)" in ring[ring.index("case .ready:"):ring.index("case .looking:")]
    found = ring[ring.index("private var found: some View"):]
    assert found.index("SetupText(FirstSetup.onlyYours)") < found.index("ring.choose(candidate)")
    # The details come under the rings, so that a ring isn't far down at the largest text size.
    assert found.index("ring.choose(candidate)") < found.index("        SetupChanges()\n")
    changes = _view("SetupChanges")
    assert "FirstSetup.changes(ring.loggingPrefs)" in changes
    assert changes.index("FirstSetup.changes(ring.loggingPrefs)") < changes.index("DisclosureGroup(FirstSetup.exactChanges)") \
        < changes.index("RingWording.firstSyncChanges(ring.loggingPrefs)")
    assert ring.count("ring.choose(candidate)") == 1
    # No second tap for them: the owner chose "change it automatically, but say so" (2026-12-21).
    assert "turnOnLogging" not in SETUP and "confirmationDialog" not in SETUP


def test_the_pairing_request_is_announced_while_ios_may_ask():
    ring = _view("SetupRing")
    connecting = ring[ring.index("case .connecting:"):ring.index("case .saved:")]
    assert connecting.index("SetupPairing()") < connecting.index("RingWording.connecting(to:")
    assert "if ring.firstSync.isRunning, !ring.pairedToThisPhone { SetupPairing() }" in _view("SetupSaved")
    assert "Text(FirstSetup.pairing)" in _view("SetupPairing")


def test_connecting_can_be_cancelled_and_keeps_nothing():
    """That a stopped try keeps nothing and sends nothing is RingTryoutTests' (Swift)."""
    ring = _view("SetupRing")
    buttons = ring[ring.index("} buttons: {"):]
    cancel = "(FirstSetup.cancel) { ring.stopConnecting() }"
    assert "} else if phase == .connecting {\n                SetupSecondButton" + cancel in buttons
    # Also on the Ring tab, where a ring can be tapped too.
    section = (APP / "RingSettingsSection.swift").read_text(encoding="utf-8")
    assert re.search(r"if ring\.connectingTo != nil \{\n\s+Button" + re.escape(cancel), section)
    # The text beside the spinner says that it is stopping; the button can't be tapped twice.
    for screen, name in ((ring, "ring.connectingTo?.name"), (section, "tapped.name")):
        assert "ring.stopsConnecting ? FirstSetup.stopping : RingWording.connecting(to: " + name + ")" in screen
        assert screen.count(".disabled(ring.stopsConnecting)") == 1
    stop = _func("func stopConnecting()")
    assert stop.index("guard let tryoutTask else { return }") < stop.index("tryoutTask.cancel()")
    for other in ("keep", "pinStore", "trialPins", "candidates", "searched", "connectingTo", "isFinding"):
        assert other not in stop, other
    # Only the person's own Cancel is without a message; iOS ending the wait still says why.
    choose = _func("func choose(_ candidate")
    order = [choose.index("let wasCancelled = stopsConnecting"), choose.rindex("tryoutEnded()"), choose.index("if !wasCancelled {"),
             choose.index("choiceMessage = Self.tryoutMessage(")]
    assert order == sorted(order)
    assert "stopsConnecting = false" in _func("private func tryoutEnded()")
    assert MODEL.count("stopsConnecting = true") == 1


def test_every_screen_of_the_ring_says_how_far_along_it_is():
    ring = _view("SetupRing")
    assert ring.index("SetupNote(phase.position)") < ring.index("SetupTitle(")


def test_how_to_wear_the_ring_is_in_setup_and_stays_on_the_ring_tab():
    saved = _view("SetupSaved")
    # While the first sync runs and after it; not while one is missing, which is the one thing to do then.
    assert saved.index("SetupFirstSync()") < saved.index("if !ring.firstSync.offersSync { SetupWearing() }") < saved.index("FirstSetup.nextLines(")
    section = (APP / "RingSettingsSection.swift").read_text(encoding="utf-8")
    assert re.search(r"\n {12}NavigationLink \{\n\s+WearingPage\(\)\n\s+\} label: \{\n\s+Label\(FirstSetup\.wearTitle,", section), "also without a ring"
    for view in (_view("SetupWearing"), section[section.index("struct WearingPage"):section.index("private struct AnotherRingQuestion")]):
        assert "FirstSetup.wearing.enumerated()" in view and "FirstSetup.wearTitle" in view


def test_bluetooth_refused_has_a_way_to_iphone_settings():
    ring = _view("SetupRing")
    assert "let settings = ring.choiceMessage == RingWording.bluetoothNotAllowed ? URL(string: UIApplication.openSettingsURLString) : nil" in ring
    assert "if phase == .saved, let settings { Button(FirstSetup.openSettings)" in ring
    # After a sync it stands under the line that says so.
    first = _view("SetupFirstSync")
    assert first.index("SetupProblem(problem)") < first.index("if ring.syncProblem == .bluetoothNotAllowed,") < first.index("FirstSetup.openSettings")
    # The screen says only that, in one short line.
    assert "SetupProblem(refused ? FirstSetup.allowBluetoothHow : problem)" in ring and "case .ready where refused: EmptyView()" in ring
    # The main button then; the search, which can't work without Bluetooth, is the second one.
    buttons = ring[ring.index("} buttons: {"):]
    assert buttons.index("if let settings { SetupMainButton(FirstSetup.openSettings)") < buttons.index("SetupSecondButton(search)")


def test_the_buttons_never_cover_the_words():
    page = _view("SetupPage<")
    # At the largest text sizes pinned buttons took up to half the screen: they follow the words there.
    assert "let pinned = !typeSize.isAccessibilitySize" in page and "if !pinned { stack.padding(.top, Space.s) }" in page
    # And one narrow button left the words visible beside it: what is pinned is as wide as the screen.
    assert "VStack(spacing: Space.m) { buttons }.frame(maxWidth: .infinity)" in page


def test_a_setup_is_done_only_at_the_end_of_the_tour():
    start = _func("func startWithRing()")
    assert "startedWithRing" not in start
    # A ring tapped on the Ring tab can still be connected to: Cancel here brings its list back.
    assert "if connectingTo == nil { clearRingList() }" in start
    assert "startedWithRing = true" in _func("func finishSetup()")
    # Nothing but the tour's own buttons ends it; "Do this later" and the example go to the tour first, once.
    assert SETUP.count("ring.finishSetup()") == _view("SetupTour").count("ring.finishSetup()") == 3
    assert "if tourSeen { finishSetup() } else { setSetupStep(.tour) }" in _func("func leaveSetup()")
    # No rings of this search on the Ring tab, also when it is still running and ends later (RingSearchTests).
    assert "clearRingList()" in _func("func leaveSetup()") and "search.leave()" in _func("private func clearRingList()")
    find = _func("func findRing()")
    found = find[find.index("if search.isAwaited(asked) {\n"):find.index("} catch {")]
    assert "if bluetoothProblem == nil { showFound(found, pin: link.pinnedRing) } else { showNotSearched() }" in found
    assert find.count("showFound(") == 1 and find.count("showNotSearched(") == 2
    assert "if search.isAwaited(asked) { showNotSearched() }" in find
    assert "candidates = found" not in find and "choiceMessage = RingWording" not in find
    assert "Button(FirstSetup.later) { ring.leaveSetup() }" in _view("SetupRing")
    assert "setupStep = defaults.string(forKey: Key.setupStep).flatMap { FirstSetup.Step(stored: $0) }" in MODEL


def test_a_tour_that_is_interrupted_goes_on_at_its_page():
    """Codex on PR 259: only the step was kept, so closing the app on the third page started the tour again."""
    tour = _view("SetupTour")
    assert "let page = ring.tourPage" in tour and "ring.turnTour(to: next)" in tour and "@State" not in tour
    assert "tourPage = FeatureTour.page(stored: defaults.integer(forKey: Key.tourPage))" in MODEL
    assert "if !isDemo { defaults.set(tourPage, forKey: Key.tourPage) }" in _func("func turnTour(to page: Int)")
    # A new step begins at its first page.
    step = _func("private func setSetupStep(")
    assert "tourPage = 0" in step and "defaults.removeObject(forKey: Key.tourPage)" in step


def test_what_the_first_sync_left_undone_is_said_and_never_blocks():
    # The states and words are FirstSetupTests'. The screen can be left at any time.
    first = _view("SetupFirstSync")
    assert "SetupFirstSync()" in _view("SetupSaved") and "FirstSetup.nextLines(ring.firstSync)" in _view("SetupSaved")
    assert "if sync.offersSync { SetupText(FirstSetup.FirstSync.unfinished) }" in first
    assert "DisclosureGroup(FirstSetup.FirstSync.details, isExpanded: $showsDetails) { results(sync) }" in first
    main = _view("SetupRing")
    # The missing sync has the main button, and going on is still there beside it.
    unfinished = main[main.index("if phase == .saved, ring.firstSync.offersSync {"):main.index("} else if phase == .saved {")]
    assert "SetupMainButton(FirstSetup.syncAgain) { ring.syncNow() }" in unfinished
    assert "SetupSecondButton(FirstSetup.goOn(tourSeen: ring.tourSeen)) { ring.leaveSetup() }\n" in unfinished
    assert "SetupMainButton(FirstSetup.goOn(tourSeen: ring.tourSeen)) { ring.leaveSetup() }\n" in main
    assert "Connected to" not in SETUP
    # Kept on the phone, so they are the same after a relaunch.
    assert "readInWhole: log.lastFullSync != nil" in _func("var firstSync: FirstSetup.FirstSync")
    # A steps-only read is not the first sync, and a problem that points to the Ring tab names the button here.
    assert "syncIsStepsOnly = stepsOnly" in MODEL and "stepsOnly: syncIsStepsOnly" in MODEL
    assert "FirstSetup.problemText(ring.syncProblem" in SETUP and "syncProblemText" not in SETUP


def test_the_example_touches_nothing_real():
    """Someone without a ring looks at fixed numbers: no model, no store, no settings, no Bluetooth."""
    view = (APP / "ExampleMorningView.swift").read_text(encoding="utf-8")
    core = (ROOT / "ios/RingDiaryCore/Sources/RingDiaryCore/ExampleMorning.swift").read_text(encoding="utf-8")
    code = "\n".join(line.split("//")[0] for line in (view + core).splitlines())
    for name in ("RingSyncModel", "SummaryModel", "UserDefaults", "AppStorage", "store", "HealthKit", "WidgetPublisher", "FileManager",
                 "EnvironmentObject", "Date("):
        assert name not in code, name
    # It says that the numbers are made up before the first of them.
    assert view.index("ExampleMorning.label") < view.index("scores\n")
    assert 'accessibilityLabel("Example: ' in view
    # And again on the night's card, for large text, where the first label has scrolled away; VoiceOver hears "Example" everywhere.
    night = view[view.index("ExampleMorning.nightTitle"):]
    assert night.index("ExampleMorning.label") < night.index("ForEach(ExampleMorning.night)") < night.index(".accessibilityLabel(row.spoken)")
    for line in ("comparedWithYou", "note"):
        assert f'accessibilityLabel("Example: \\(ExampleMorning.{line})")' in view, line


def test_today_without_a_ring_offers_both_ways():
    today = (APP / "TodayView.swift").read_text(encoding="utf-8")
    none = today[today.index("var noneContent"):]
    none = none[none.index("if !ring.hasRing {"):][:500]
    assert "SetupMainButton(FirstSetup.haveRing) { ring.startWithRing() }" in none and "ExampleMorningSheet()" in none
    # And with a ring, "set up" needs all three facts of the first sync (FirstSetupTests), not only that it ended.
    assert "FirstSetup.firstDay(hasRing: ring.hasRing, sync: ring.firstSync)" in today


def test_another_ring_is_searched_for_only_after_the_note_about_the_readings():
    """Codex on PR 226: somebody else's readings stay when the ring is changed, so setup says so first."""
    button = SETUP[SETUP.index("Button(FirstSetup.chooseAnother) { askingAnother = true }"):][:700]
    assert "isPresented: $askingAnother" in button and "Text(FirstSetup.chooseAnotherNote)" in button
    assert "Button(FirstSetup.chooseAnother) { ring.findRing() }" in button
    # A later settings read that is cut short takes no confirmation back, but the next whole sync gets the profile
    # again (RingKit: SettingsKnown), also after a relaunch.
    # A sync is judged by the choice it began with, and a choice made while it ran is not confirmed by it.
    assert MODEL.index("let logging = loggingPrefs") < MODEL.index("syncTask = Task {", MODEL.index("let logging = loggingPrefs"))
    assert "rereadNight: rereadNight, logging: logging," in MODEL
    assert "let loggingSent = PhoneRingStore.loggingProfile(for: logging)" in MODEL
    assert "known.take(result.settings, for: loggingSent, wanted: desiredLoggingProfile)" in MODEL
    assert "message = logging.appliedMessage" in MODEL
    assert "(profile ?? loggingKnown.toPass(desiredLoggingProfile))" in MODEL
    assert "SettingsKnown(confirmed: loggingIsOn, unread: defaults.bool(forKey: Key.loggingUnread))" in MODEL
    assert "defaults.set(known.unread, forKey: Key.loggingUnread)" in MODEL
    assert "defaults.removeObject(forKey: Key.loggingUnread)" in MODEL
    assert "sync.readInWhole ? FirstSetup.laterSyncRunning : FirstSetup.canContinue" in SETUP
    assert "clockPolicy().lastSetDay != nil" in MODEL and "defaults.object(forKey: Key.loggingIsOn)" in MODEL


def test_the_starlings_follow_the_rule_and_never_take_the_words_room():
    # Where they fly and when they make the ring: FirstSetupTests and FlockTests (Swift).
    ring = _view("SetupRing")
    birds = ring.index("if let birds = FirstSetup.birds(phase, sync: ring.firstSync) {")
    assert ring.index("SetupTitle(") < ring.index("SetupProblem(") < birds < ring.index("switch phase {")
    assert SETUP.count("SetupBirds(") == 1 and "gathers: birds == .ring" in _view("SetupBirds")
    # One view from connecting to the ring to the end of its first sync, so the same birds go on.
    assert "let dark = phase == .connecting || phase == .saved" in ring and ".preferredColorScheme(dark ? .dark : nil)" in ring
    # At accessibility text sizes the drawn mark on the first screen, and no birds on the ring's.
    mark = _view("SetupMark")
    assert mark.index("if typeSize.isAccessibilitySize {") < mark.index("BrandMark(size: 96)") < mark.index("FlockView(shape: .mark")
    assert "if !typeSize.isAccessibilitySize {" in _view("SetupBirds")
    assert "SetupMark()" in _view("SetupQuestion")


def test_the_rings_screen_keeps_its_birds_moving_in_low_power_mode():
    """A friend's first setup in Low Power Mode (31 December 2026): the birds stood still and the search looked stuck."""
    view = (APP / "FlockView.swift").read_text(encoding="utf-8")
    assert "var fliesInLowPower = false" in view
    assert "fliesInLowPower: true" in _view("SetupBirds")
    users = [p.name for p in APP.glob("*.swift") if "fliesInLowPower: true" in p.read_text(encoding="utf-8")]
    assert users == ["SetupView.swift"] and SETUP.count("fliesInLowPower: true") == 1


def test_the_first_ring_is_asked_about_before_it_is_connected_to():
    """The same setup, with two other people's rings in reach. The rule is RingSyncPartsTests' (Swift)."""
    choose = _func("func choose(_ candidate")
    assert "switch RingPin.firstAsking(candidate, current: pinStore.load()) {" in choose and "RingPin.choice(" not in MODEL
    asks = choose.index("guard confirmed else {")
    assert asks < choose.index("confirming = candidate") < choose.index("RingTryout.choose(")
    section = (APP / "RingSettingsSection.swift").read_text(encoding="utf-8")
    question = section[section.index("private struct AnotherRingQuestion"):section.index("func asksBeforeAnotherRing()")]
    assert "let isFirst = !ring.hasRing" in question
    for first, later in (("firstRingTitle", "confirmOtherRingTitle"), ("firstRingYes", "useThisRing"), ("firstRing", "confirmOtherRing")):
        assert f"isFirst ? FirstSetup.{first} : RingWording.{later}" in question
    # The words say "Tap Cancel", and a confirmation dialog has no such button on iOS 26.
    assert "            .alert(isFirst" in question and ".confirmationDialog(" not in question
    assert 'Button("Cancel", role: .cancel) { ring.cancelChoosing() }' in question
    # Both lists ask, and only the question's own button says yes.
    assert ".asksBeforeAnotherRing()" in _view("SetupRing") and section.count(".asksBeforeAnotherRing()") == 1
    assert sum(p.read_text(encoding="utf-8").count("confirmed: true") for p in APP.glob("*.swift")) == 1


def test_another_ring_does_not_start_with_the_one_that_is_saved():
    assert "candidates = setupStep == .ring ? RingCandidate.chosenLast(found, pin: pin) : found" in _func("private func showFound(")


def test_the_flock_stops_when_nobody_sees_it_and_is_hidden_from_voiceover():
    view = (APP / "FlockView.swift").read_text(encoding="utf-8")
    assert "Flock.motion(reduceMotion: reduceMotion, lowPower: PowerMode.shared.isLow && !fliesInLowPower," in view
    assert "seen: inSight && scenePhase == .active && !appCovered, done: done)" in view
    # A shape that stands already when the screen opens is drawn once.
    assert "let stands = gathers && (fresh ? fliesFirst <= 0 : goes && done)" in view
    assert view.index("done = stands") < view.index("if stands { return goes = true }") < view.index("Task.sleep(")
    # Also when App lock's cover hid the whole flight, so that no bird was drawn yet.
    drawn = view[view.index("private final class Drawn"):]
    assert "if flock == nil, stands { now.settle(gathered: true) }" in drawn
    assert drawn.index("func finish() {") < drawn.index("stands = true") < drawn.index("flock?.settle(gathered: true)")
    assert "paused: motion != .flying)" in view and "minimumInterval: 1.0 / 30" in view
    assert ".onSight(ofShare: 0.05) { inSight = $0 }" in view and ".NSProcessInfoPowerStateDidChange" in view
    assert ".accessibilityHidden(true)" in view and ".allowsHitTesting(false)" in view


def test_every_setup_screen_has_a_picture():
    shots = (ROOT / "tools/ios_screenshots.sh").read_text(encoding="utf-8")
    pages = "ready looking nothing refused ring mine another lookalikes connecting failed syncing unfinished clock-pending " \
            "settings-pending synced example tour tour-2 tour-3 tour-4 tour-5 today-no-ring today-first-day"
    assert f"for page in {pages}; do" in shots
    demo = MODEL[MODEL.index("private func loadDemoSetup("):]
    for page in pages.split():
        assert f'"{page}"' in demo or page == "synced", page   # "synced" is the switch's default
    assert 'env["RING_DIARY_DEMO_SETUP"]' in MODEL


def test_the_sample_setup_is_in_simulator_debug_builds_only():
    at = MODEL.index("private func loadDemoSetup(")
    opened = MODEL.rindex("#if ", 0, at)
    assert MODEL[opened:].startswith("#if DEBUG && targetEnvironment(simulator)\n")
    assert "#endif" not in MODEL[opened:at]
