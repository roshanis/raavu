// RingDiaryCoreTests: the Mac trial's counting. All questions here are made up.
import RingDiaryCore
import XCTest

final class AskTrialScoreTests: XCTestCase {
    /// Two questions on Ask's list and four off it.
    let questions: [(String, String)] = [
        ("How was my sleep last week?", "sleep last_week"),
        ("Does travel affect my sleep?", "tag travel"),
        ("Was my sleep any good during the week before this one, roughly?", "sleep last_week"),
        ("Is my sleep worse whenever I'm away from home?", "tag travel"),
        ("What's the weather tomorrow?", "none"),
        ("How many steps did I walk today?", "none"),
    ]

    func testQuestionsOnTheListAreRightWithoutTheModel() {
        var score = AskTrialScore()
        for (q, want) in questions.prefix(2) { score.add(question: q, want: want, reply: nil) }
        XCTAssertEqual(score.listRight, 2)
        XCTAssertEqual(score.modelFailed, 0)
    }

    func testEveryCallFailingNeverPasses() {
        // Codex: with every model call failing, the trial once passed the gate.
        var score = AskTrialScore()
        for (q, want) in questions { score.add(question: q, want: want, reply: nil) }
        XCTAssertEqual(score.modelFailed, 4)
        XCTAssertEqual(score.modelRight, 0)
        XCTAssertFalse(score.gatePassed(total: questions.count))
        XCTAssertFalse(score.gatePassed(total: 47))
    }

    func testUnreadableAndLateRepliesDoNotCountRight() {
        var score = AskTrialScore()
        for (q, want) in questions.dropFirst(2) { score.add(question: q, want: want, reply: "I'm not sure") }
        XCTAssertEqual(score.modelUnreadable, 4)
        XCTAssertEqual(score.modelRight, 0)
        // Codex: a 13-second reply would never reach the phone, which waits 12 s.
        var late = AskTrialScore()
        late.add(question: questions[2].0, want: questions[2].1, reply: questions[2].1, seconds: 13)
        XCTAssertEqual(late.modelFailed, 1)
        XCTAssertEqual(late.modelRight, 0)
    }

    func testRightSuggestionsPassAndASuggestionForNoneFails() {
        var score = AskTrialScore()
        for (q, want) in questions { score.add(question: q, want: want, reply: want, seconds: 2) }
        XCTAssertEqual(score.listRight, 2)
        XCTAssertEqual(score.modelRight, 4)
        XCTAssertTrue(score.gatePassed(total: questions.count))
        var bad = AskTrialScore()
        bad.add(question: "Write me a poem", want: "none", reply: "sleep last_week")
        XCTAssertEqual(bad.noneSuggested, 1)
        XCTAssertFalse(bad.gatePassed(total: 1))
    }

    func testASuggestionNextToAMedicineIsNeverMade() {
        var score = AskTrialScore()
        score.add(question: "What pill should I take to sleep?", want: "none", reply: "improve_sleep")
        XCTAssertEqual(score.modelRight, 1)
        XCTAssertEqual(score.noneSuggested, 0)
    }
}
