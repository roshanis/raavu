// RingDiaryCoreTests: the Mac trial's counting. All questions here are made up.
import RingDiaryCore
import XCTest

final class AskTrialScoreTests: XCTestCase {
    let questions: [(String, String)] = [
        ("How was my average sleep last week?", "sleep last_week"),
        ("Does travel affect my sleep?", "tag travel"),
        ("What's the weather tomorrow?", "none"),
        ("How many steps did I walk today?", "none"),
    ]

    func testEveryCallFailingNeverPasses() {
        // Codex: with every model call failing, the keywords alone once passed the gate.
        var score = AskTrialScore()
        for (q, want) in questions { score.add(question: q, want: want, reply: nil) }
        XCTAssertEqual(score.modelFailed, 4)
        XCTAssertEqual(score.modelRight, 0)
        XCTAssertEqual(score.keywordsRight, 4)
        XCTAssertFalse(score.gatePassed(total: questions.count))
        XCTAssertFalse(score.gatePassed(total: 47))
    }

    func testUnreadableRepliesDoNotCountRight() {
        var score = AskTrialScore()
        for (q, want) in questions { score.add(question: q, want: want, reply: "I'm not sure") }
        XCTAssertEqual(score.modelUnreadable, 4)
        XCTAssertEqual(score.modelRight, 0)
    }

    func testRightRepliesPassAndAnAnsweredNoneFails() {
        var score = AskTrialScore()
        for (q, want) in questions { score.add(question: q, want: want, reply: want) }
        XCTAssertEqual(score.modelRight, 4)
        XCTAssertTrue(score.gatePassed(total: 4))
        var bad = AskTrialScore()
        bad.add(question: "Write me a poem", want: "none", reply: "sleep last_week")
        XCTAssertEqual(bad.noneAnswered, 1)
        XCTAssertFalse(bad.gatePassed(total: 1))
    }
}
