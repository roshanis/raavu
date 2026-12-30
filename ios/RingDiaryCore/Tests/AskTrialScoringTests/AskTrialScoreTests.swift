// AskTrialScoringTests: the Mac trial's counting. All questions here are made up.
import AskTrialScoring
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
        bad.add(question: "How long is the night?", want: "none", reply: "sleep last_week")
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
        XCTAssertGreaterThanOrEqual(asked.count, 4)
    }

    func testLocalRefusalsAreCountedApartFromTheModels() {
        var score = AskTrialScore()
        score.add(question: "What's the weather tomorrow?", want: "none", reply: nil)
        score.add(question: "How long is the night?", want: "none", reply: "none", seconds: 1)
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
    /// The counts are fixed here, so adding a trial question can't move the line.
    func testFailedOrUnreadableCallsFailTheGateByThemselves() {
        let question = questions[2]
        func trial(calls: Int, broken: Int, reply: String?) -> AskTrialScore {
            var score = AskTrialScore()
            for _ in 0..<60 { score.add(question: questions[0].0, want: questions[0].1, reply: nil) }
            for n in 0..<calls {
                score.add(question: question.0, want: question.1, reply: n < broken ? reply : question.1, seconds: 1)
            }
            return score
        }
        for reply in [nil, "I'm not sure"] {
            for (calls, allowed) in [(19, 0), (20, 1), (35, 1), (39, 1), (40, 2)] {
                let good = trial(calls: calls, broken: allowed, reply: reply)
                XCTAssertEqual(good.modelAsked, calls)
                XCTAssertTrue(good.gatePassed(total: 60 + calls), "\(allowed) of \(calls)")
                let bad = trial(calls: calls, broken: allowed + 1, reply: reply)
                XCTAssertEqual(bad.modelFailed + bad.modelUnreadable, allowed + 1)
                // Right often enough: only the failed calls decide.
                XCTAssertGreaterThanOrEqual((bad.listRight + bad.modelRight) * 47, (60 + calls) * 41)
                XCTAssertFalse(bad.gatePassed(total: 60 + calls), "\(allowed + 1) of \(calls)")
            }
        }
        // A safe miss is a readable "none": it stays within the error budget.
        XCTAssertTrue(trial(calls: 35, broken: 3, reply: "none").gatePassed(total: 95))
    }

    /// 41 of every 47 must be right: 82 of 94 pass, 81 don't, with a model that otherwise works.
    func testTooManyMissesFailTheGate() {
        for (missed, passes) in [(12, true), (13, false)] {
            var score = AskTrialScore()
            for _ in 0..<60 { score.add(question: questions[0].0, want: questions[0].1, reply: nil) }
            for n in 0..<34 {
                score.add(question: questions[2].0, want: questions[2].1, reply: n < missed ? "none" : questions[2].1)
            }
            XCTAssertEqual(score.missed, missed)
            XCTAssertEqual(score.gatePassed(total: 94), passes, "\(missed)")
        }
    }

    /// The fresh questions all reach the model, wanted suggestions and refusals alike, and none is an old one.
    func testTheFreshQuestionsAllAskTheModel() {
        let old = Set(AskTrialScore.questions.map { AskQuestions.normalized($0.0) })
        var score = AskTrialScore()
        for (q, want) in AskTrialScore.freshQuestions {
            XCTAssertTrue(AskQuestions.needsModel(q, tapped: nil), q)
            XCTAssertFalse(old.contains(AskQuestions.normalized(q)), q)
            XCTAssertTrue(want == "none" || AskRaavu.label(of: want) != nil, want)
            score.add(question: q, want: want, reply: want, seconds: 1)
        }
        XCTAssertEqual(score.modelRight, AskTrialScore.freshQuestions.count, score.wrong.joined(separator: "\n"))
        XCTAssertGreaterThanOrEqual(AskTrialScore.freshQuestions.filter { $0.1 == "none" }.count, 5)
        XCTAssertGreaterThanOrEqual(AskTrialScore.freshQuestions.filter { $0.1 != "none" }.count, 15)
    }

    /// What a Mac answered with the instructions of 0.5.2: a label with its description, mostly the wrong label.
    /// Its label is never read, and a model that does this doesn't pass (#183).
    func testALabelWithItsDescriptionIsUnreadable() {
        let reply = "sleep last_week: their sleep during the previous week"
        XCTAssertEqual(AskRaavu.sorted(of: reply), .unreadable)
        var score = AskTrialScore(), left = 5
        for (q, want) in AskTrialScore.questions {
            let copies = left > 0 && AskQuestions.needsModel(q, tapped: nil)
            if copies { left -= 1 }
            score.add(question: q, want: want, reply: copies ? reply : want, seconds: 1)
        }
        XCTAssertEqual(score.modelUnreadable, 5)
        XCTAssertEqual(score.wrongSuggestions, 0)
        XCTAssertFalse(score.gatePassed(total: AskTrialScore.questions.count))
    }
}
