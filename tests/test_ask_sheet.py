"""Ask Raavu's screen: no answer from before a switch may show, and the button follows today's check-in.

Source checks on the SwiftUI files (the app target is built only on the macOS runner); the request logic
itself is tested in Swift (`AskRaavuTests.testASwitchEndsTheRunningRequest`).
"""
from pathlib import Path

APP = Path(__file__).resolve().parents[1] / "ios" / "RingDiary" / "RingDiary"


def test_a_switch_ends_the_running_question():
    src = (APP / "AskSheet.swift").read_text()
    assert ".onChange(of: sample) { _, _ in stopAsking() }" in src
    assert ".onChange(of: useApple) { _, _ in stopAsking() }" in src
    stop = src[src.index("private func stopAsking()"):src.index("private func ask(")]
    assert "requests.invalidate()" in stop and "answer = nil" in stop and "job?.cancel()" in stop
    job = src[src.index("let id = requests.start()"):src.index("/// Ask Raavu's fixed texts.")]
    # The one await (AskQuestions.resolve, tested in Swift with a made-up sorter) checks the request is still
    # current before anything is shown.
    assert "guard let outcome = await AskQuestions.resolve(" in job
    assert "stillWanted: { requests.isCurrent(id) && !Task.isCancelled }) else { return }" in job


def test_the_answer_shows_no_model_written_text():
    # 0.5.2 (Codex): the answer is always AskRaavu's own sentences; the model only sorts the question.
    sheet = (APP / "AskSheet.swift").read_text()
    writer = (APP / "AskWriter.swift").read_text()
    assert "AskWriter.word" not in sheet and "worded" not in sheet
    assert "static func word(" not in writer
    assert "ForEach(Array(facts.lines.enumerated())" in sheet


def test_the_ask_button_follows_todays_check_in_not_the_shown_page():
    src = (APP / "TodayView.swift").read_text()
    offered = src[src.index("func askOffered("):src.index("/// The check-in card's report")]
    assert "checkInWaits(day: index.today, isToday: true" in offered
    assert "dash.shownPage != nil" in offered and "!privacyMode" in offered and "!shown.nightPage" in offered


def test_only_a_question_on_the_list_is_answered():
    # 0.5.2: a typed question is answered only when it is on AskQuestions' list; the model may only suggest one.
    sheet = (APP / "AskSheet.swift").read_text()
    job = sheet[sheet.index("let id = requests.start()"):sheet.index("/// Ask Raavu's fixed texts.")]
    assert "switch outcome {" in job
    # The facts are worked out only for an answer, never for a question off the list.
    answer_case = job[job.index("case .answer(let found):"):job.index("case .notOnList(let suggestion):")]
    other_case = job[job.index("case .notOnList(let suggestion):"):]
    assert "facts(for: found" in answer_case and "facts(for:" not in other_case and sheet.count("AskRaavu.facts(") == 1
    assert "AskRaavu.understand" not in sheet and "AskRaavu.match" not in sheet
    # A suggestion is a button that asks the written question; it is never answered on its own.
    assert "questionButton(AskTexts.didYouMean + AskQuestions.written(s), asks: s)" in sheet


def test_question_buttons_share_one_look_and_are_pictured_at_the_largest_text():
    """Issue 183: a wrapped question touched the ends of its pill. The ready questions and the suggestions use one
    label, with room above and below, and both are in the largest-text screenshots."""
    sheet = (APP / "AskSheet.swift").read_text()
    assert "Capsule()" not in sheet
    assert "questionLabel(item.question, on: Surface.card)" in sheet and "questionLabel(title, on: Surface.page)" in sheet
    label = sheet[sheet.index("private func questionLabel("):]
    assert ".padding(.vertical, Space.s)" in label[:label.index("\n    }\n")]
    shots = (APP.parents[2] / "tools" / "ios_screenshots.sh").read_text()
    for name in ('shot "13c-ask-largest-$look" ask ', 'shot "13d-ask-declined-largest-$look" ask-declined '):
        sizes = shots[:shots.index(name)].split("content_size ")
        assert sizes[-1].startswith("accessibility-extra-extra-extra-large"), name
    # A long question may take as many lines as it needs.
    assert "lineLimit" not in label and "minimumScaleFactor" not in label
    # The pictures open the sheet by themselves, and the second one scrolls to the suggestion.
    assert '.id("suggestion")' in sheet and 'proxy.scrollTo("suggestion", anchor: .top)' in sheet
    staged = sheet[sheet.index("guard demoDeclined else { return }"):sheet.index('proxy.scrollTo("suggestion"')]
    assert "question: AskQuestions.sampleOffTheList, suggestion: .tag(.lateCaffeine)" in staged   # tested in Swift: it could really get a suggestion
    today = (APP / "TodayView.swift").read_text()
    opens = today[today.index("func demoScroll("):today.index("guard model.isDemo, let screen = model.demoScreen,")]
    assert '["ask", "ask-declined", "ask-numbers"].contains(model.demoScreen)' in opens and "asking = true" in opens
    assert 'demoDeclined: model.isDemo && model.demoScreen == "ask-declined"' in today


def test_a_comparison_shows_its_numbers_and_gets_whole_days_only():
    """Issue 151: the figures behind an answer open under it, and a day still going on never counts as a day's steps."""
    sheet = (APP / "AskSheet.swift").read_text()
    assert "if !facts.numbers.isEmpty {" in sheet and "DisclosureGroup(isExpanded: $numbersOpen)" in sheet
    assert sheet.count("Text(AskTexts.showNumbers)") == 1
    # Folded again for each new question, which also comes into view.
    asked = sheet[sheet.index("private func ask(_ question"):]
    assert "numbersOpen = false" in asked[:asked.index("job = Task")]
    assert '.id("answer")' in sheet and 'proxy.scrollTo("answer", anchor: .top)' in sheet
    today = (APP / "TodayView.swift").read_text()
    assert "steps: ring.isDemo || whole.contains($0.iso) ? $0.steps : nil," in today
    # A day is whole by the sync log's own word for that day, never by the time of the last read.
    store = (APP / "PhoneRingStore.swift").read_text()
    assert "wholeSteps = try store.wholeStepDays(from: days.first?.date ?? today, through: today)" in store
    assert "wholeStepDays: Set(wholeSteps.map(\\.iso))" in store
    data = (APP / "DashboardData.swift").read_text()
    assert ".map { AskReadiness(points: $0, basis: d.scores.readinessBasis) }" in data
