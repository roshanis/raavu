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
    # Every await is followed by the same guard before anything is shown (one since 0.5.2: sorting).
    awaits = job.count("await ")
    assert awaits >= 1
    assert job.count("guard requests.isCurrent(id), !Task.isCancelled else { return }") == awaits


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
    assert "if apple, AskQuestions.needsModel(q, tapped: query) {" in job
    assert "switch AskQuestions.outcome(for: q, tapped: query, model: sorted) {" in job
    # The facts are worked out only for an answer, never for a question off the list.
    answer_case = job[job.index("case .answer(let found):"):job.index("case .notOnList(let suggestion):")]
    other_case = job[job.index("case .notOnList(let suggestion):"):]
    assert "AskRaavu.facts(" in answer_case and "AskRaavu.facts(" not in other_case
    assert "AskRaavu.understand" not in sheet and "AskRaavu.match" not in sheet
    # A suggestion is a button that asks the written question; it is never answered on its own.
    assert "questionButton(AskTexts.didYouMean + AskQuestions.written(s), asks: s)" in sheet
