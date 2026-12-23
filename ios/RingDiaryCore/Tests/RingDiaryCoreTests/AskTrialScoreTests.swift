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
        // The two "none" questions name words outside the list, so the phone asks no model and shows no button.
        XCTAssertEqual(score.modelFailed, 2)
        XCTAssertEqual(score.localNone, 2)
        XCTAssertFalse(score.gatePassed(total: questions.count))
        XCTAssertFalse(score.gatePassed(total: 47))
    }

    func testUnreadableAndLateRepliesDoNotCountRight() {
        var score = AskTrialScore()
        for (q, want) in questions.dropFirst(2) { score.add(question: q, want: want, reply: "I'm not sure") }
        XCTAssertEqual(score.modelUnreadable, 2)
        XCTAssertEqual(score.localNone, 2)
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
        XCTAssertEqual(score.modelRight + score.localNone, 4)
        XCTAssertTrue(score.gatePassed(total: questions.count))
        var bad = AskTrialScore()
        bad.add(question: "Tell me about my week", want: "none", reply: "sleep last_week")
        XCTAssertEqual(bad.noneSuggested, 1)
        XCTAssertFalse(bad.gatePassed(total: 1))
    }

    /// Codex: a wrong topic must fail the gate even inside the error budget; a missing suggestion is a safe miss.
    /// 46 right of 47 passes on accuracy alone, so only the rule decides.
    func testAWrongSuggestionFailsTheGateAndAMissDoesNot() {
        let off = ("What does my sleep look like over the last month?", "sleep last_30_days")
        var wrongButton = AskTrialScore(), safeMiss = AskTrialScore()
        for _ in 0..<46 {
            wrongButton.add(question: "How did I sleep last night?", want: "sleep last_night", reply: nil)
            safeMiss.add(question: "How did I sleep last night?", want: "sleep last_night", reply: nil)
        }
        wrongButton.add(question: off.0, want: off.1, reply: "tag alcohol", seconds: 2)
        safeMiss.add(question: off.0, want: off.1, reply: "none", seconds: 2)
        XCTAssertEqual(wrongButton.wrongSuggestions, 1)
        XCTAssertFalse(wrongButton.gatePassed(total: 47))
        XCTAssertEqual(safeMiss.missed, 1)
        XCTAssertTrue(safeMiss.gatePassed(total: 47))
    }

    /// Codex: the trial's own questions, with a perfect model, must reach a full score: no question the phone
    /// keeps from the model may be one that wants a suggestion.
    func testTheTrialsQuestionsCanAllBeRight() {
        var score = AskTrialScore()
        for (q, want) in AskTrialScore.questions { score.add(question: q, want: want, reply: want, seconds: 1) }
        XCTAssertEqual(score.listWrong, 0, score.wrong.joined(separator: "\n"))
        XCTAssertEqual(score.localMissed, 0, score.wrong.joined(separator: "\n"))
        XCTAssertEqual(score.wrongSuggestions, 0, score.wrong.joined(separator: "\n"))
        XCTAssertEqual(score.listRight + score.modelRight + score.localNone, AskTrialScore.questions.count)
        XCTAssertTrue(score.gatePassed(total: AskTrialScore.questions.count))
        // Some refusals reach the model, so the trial tests the model's own "none".
        let asked = AskTrialScore.questions.filter { $0.1 == "none" && AskQuestions.needsModel($0.0, tapped: nil) }
        XCTAssertGreaterThanOrEqual(asked.count, 2)
    }

    func testLocalRefusalsAreCountedApartFromTheModels() {
        var score = AskTrialScore()
        score.add(question: "What's the weather tomorrow?", want: "none", reply: nil)
        score.add(question: "Tell me about my week", want: "none", reply: "none", seconds: 1)
        XCTAssertEqual(score.localNone, 1)
        XCTAssertEqual(score.modelRight, 1)
    }

    func testASuggestionNextToAMedicineIsNeverMade() {
        var score = AskTrialScore()
        score.add(question: "What pill should I take to sleep?", want: "none", reply: "improve_sleep")
        XCTAssertEqual(score.localNone, 1)
        XCTAssertEqual(score.noneSuggested, 0)
    }

    /// #183: most of the trial's questions never reach the model, so failed calls must fail the gate by themselves.
    func testFailedOrUnreadableCallsFailTheGateByThemselves() {
        func trial(broken: Int, reply: String?) -> AskTrialScore {
            var score = AskTrialScore(), left = broken
            for (q, want) in AskTrialScore.questions {
                let asked = AskQuestions.needsModel(q, tapped: nil)
                score.add(question: q, want: want, reply: asked && left > 0 ? reply : want, seconds: 1)
                if asked { left -= 1 }
            }
            return score
        }
        let total = AskTrialScore.questions.count
        XCTAssertGreaterThanOrEqual(trial(broken: 0, reply: nil).modelAsked, 20)
        for reply in [nil, "I'm not sure"] {
            // One slip in about 20 calls is let through.
            XCTAssertTrue(trial(broken: 1, reply: reply).gatePassed(total: total))
            for broken in [2, 6] {
                let score = trial(broken: broken, reply: reply)
                XCTAssertEqual(score.modelFailed + score.modelUnreadable, broken)
                XCTAssertGreaterThanOrEqual((score.listRight + score.modelRight + score.localNone) * 47, total * 41)
                XCTAssertFalse(score.gatePassed(total: total), "\(broken)")
            }
        }
        // A safe miss is a readable "none": it stays within the error budget.
        XCTAssertTrue(trial(broken: 2, reply: "none").gatePassed(total: total))
    }

    /// The five replies a Mac gave on 23 December 2026: a whole line of the instructions, mostly the wrong one. The
    /// phone shows no suggestion for them. They are never right, and count against the overall budget.
    func testACopiedLineIsASafeMissAndNeverRight() {
        let copied = [
            "Do stressful work days show up in my sleep?": "sleep last_week: their sleep during the previous week",
            "Does a morning walk help me sleep?": "tag morning_walk: whether a morning walk lines up with their nights",
            "Are my rest days better nights?": "sleep last_week: their sleep during the previous week",
            "Tell me about my week": "sleep this_week: their sleep so far this week",
            "What should I do this evening?": "tag late_screen: whether screens late in the evening line up with their nights",
        ]
        var score = AskTrialScore()
        for (q, want) in AskTrialScore.questions {
            if let reply = copied[q] {
                XCTAssertNil(AskQuestions.suggestion(for: q, model: AskRaavu.sorted(of: reply)), q)
            }
            score.add(question: q, want: want, reply: copied[q] ?? want, seconds: 1)
        }
        XCTAssertEqual(score.modelCopied, 5)
        XCTAssertEqual(score.modelUnreadable, 0)
        XCTAssertEqual(score.wrongSuggestions, 0)
        XCTAssertEqual(score.modelAsked, score.modelRight + 5)
        XCTAssertTrue(score.gatePassed(total: AskTrialScore.questions.count))
        // Copying all of them is no working model.
        var all = AskTrialScore()
        for (q, want) in AskTrialScore.questions {
            all.add(question: q, want: want, reply: "sleep last_week: their sleep during the previous week", seconds: 1)
        }
        XCTAssertFalse(all.gatePassed(total: AskTrialScore.questions.count))
        // Cut off by the reply's length it is still a copy; a label alone, or a label with other words, is not.
        XCTAssertTrue(AskTrialScore.copiesALine("tag travel: whether trips or"))
        for reply in ["tag travel", "tag travel: because of the flight", "", "Labels:", "none"] {
            XCTAssertFalse(AskTrialScore.copiesALine(reply), reply)
        }
    }
}
