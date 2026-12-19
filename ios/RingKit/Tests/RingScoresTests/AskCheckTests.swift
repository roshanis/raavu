// RingScoresTests: Ask Raavu's check on an answer Apple Intelligence words. All data here is made up.
import RingScores
import XCTest

final class AskCheckTests: XCTestCase {
    /// Facts as RingDiaryCore's AskRaavu words them (no-break spaces before units).
    let lines = [
        "Last week (Mon, 7 Dec to Sun, 13 Dec): 6 nights recorded.",
        "Average time asleep: 6\u{00A0}h\u{00A0}52\u{00A0}m, out of 7\u{00A0}h\u{00A0}40\u{00A0}m in bed.",
        "Average bedtime 23:05, average wake-up 07:14.",
    ]

    func testACopiedAnswerPasses() {
        let reply = "  Last week you slept 6 h 52 m on average across 6 nights, from Mon 7 Dec to Sun 13 Dec.\n"
        // "average", "asleep" and the days come from the facts; "slept" and "on" from the list.
        XCTAssertEqual(AskCheck.check(reply, lines: lines), .success(reply.trimmingCharacters(in: .whitespacesAndNewlines)))
    }

    func testLeadingZerosCountAsTheSameNumber() {
        XCTAssertEqual(AskCheck.check("You woke at 7:14 and went to bed at 23:05.", lines: lines),
                       .success("You woke at 7:14 and went to bed at 23:05."))
    }

    func testAnInventedNumberFails() {
        XCTAssertEqual(AskCheck.check("You slept 7 h 10 m on average.", lines: lines), .failure(.newNumber))
        XCTAssertEqual(AskCheck.check("That is 8 m less.", lines: lines), .failure(.newNumber))
    }

    func testWordsOutsideTheFactsQuestionAndListFail() {
        // Made-up replies that bring in a worry, a cause or a person to see.
        for reply in ["6 nights may point to a problem.", "Travel brings 6 h 52 m nights.",
                      "Talk to someone about 6 nights.", "6 nights is an alarming sign."] {
            XCTAssertEqual(AskCheck.check(reply, lines: lines), .failure(.newWord), reply)
        }
    }

    func testWordsFromTheFactsMayBeUsed() {
        let facts = ["Days differ for many reasons, so 7 nights do not show what a tag does."]
        let copy = "Days differ for many reasons, so 7 nights do not show what a tag does."
        XCTAssertEqual(AskCheck.check(copy, lines: facts), .success(copy))
        // A word only the question holds is not enough.
        XCTAssertEqual(AskCheck.check("Travel changed 7 nights.", lines: facts), .failure(.newWord))
    }

    /// A reply that turns the facts' direction round fails: the direction words pass only from the facts.
    func testAReversedReplyFails() {
        let facts = ["Last week: 7 nights recorded.",
                     "Your usual over your other 23 nights: 7 h asleep, so 30 m less sleep than usual."]
        XCTAssertEqual(AskCheck.check("Last week you slept 30 m less than usual over 7 nights.", lines: facts),
                       .success("Last week you slept 30 m less than usual over 7 nights."))
        for reply in ["Last week you slept 30 m more than usual over 7 nights.",
                      "Last week you slept 30 m longer than usual.",
                      "Last week was 30 m better than your 7 h usual.",
                      "Last week was not 30 m less than your 7 h usual.",
                      "Your 7 nights went up by 30 m."] {
            XCTAssertEqual(AskCheck.check(reply, lines: facts), .failure(.newWord), reply)
        }
        let shorter = ["Time in bed was shorter on the 10 nights after: 7 h 01 m, against 7 h 59 m on 20 other nights."]
        XCTAssertEqual(AskCheck.check("Time in bed was longer on the 10 nights after: 7 h 59 m.", lines: shorter),
                       .failure(.newWord))
        XCTAssertEqual(AskCheck.check("Time in bed was about the same on 10 nights.", lines: shorter),
                       .failure(.newWord))
    }

    /// A negation passes only inside a fact sentence copied whole (review on 19f381b).
    func testANegationOutsideACopiedFactFails() {
        let facts = ["Time in bed was shorter on the 10 nights after: 6 h 54 m, against 7 h 49 m on 20 other nights.",
                     "Days differ for many reasons, so this does not show what a tag does."]
        XCTAssertEqual(AskCheck.check("Time in bed was not shorter on the 10 nights after.", lines: facts),
                       .failure(.negation))
        XCTAssertEqual(AskCheck.check("Time in bed can't be shorter on the 10 nights after.", lines: facts),
                       .failure(.negation))
        let copy = "Time in bed was shorter on the 10 nights after. Days differ for many reasons, so this does not show what a tag does."
        XCTAssertEqual(AskCheck.check(copy, lines: facts), .success(copy))
    }

    /// "6.52" is a new quantity, not "6" and "52"; a digit from another script is a new number; a number
    /// must keep a unit the facts give it.
    func testNewQuantitiesAndUnitsFail() {
        XCTAssertEqual(AskCheck.check("You slept 6.52 hours on average.", lines: lines), .failure(.newNumber))
        XCTAssertEqual(AskCheck.check("You slept \u{FF19} hours across 6 nights.", lines: lines), .failure(.newNumber))
        XCTAssertEqual(AskCheck.check("You slept 52 h across 6 nights.", lines: lines), .failure(.wrongUnit))
        XCTAssertEqual(AskCheck.check("You slept 6 hours 52 minutes across 6 nights.", lines: lines),
                       .success("You slept 6 hours 52 minutes across 6 nights."))
        XCTAssertEqual(AskCheck.check("Average time asleep: 40 h across 6 nights.", lines: lines), .failure(.wrongUnit))
        // A duration or a date's digits do not make a night count (review on c7aaf4e).
        XCTAssertEqual(AskCheck.check("Last week you slept 6 h 52 m on average across 7 nights.", lines: lines),
                       .failure(.wrongUnit))
        XCTAssertEqual(AskCheck.check("Last week you recorded 52 nights.", lines: lines), .failure(.wrongUnit))
        XCTAssertEqual(AskCheck.check("Last week you slept 6 h and 52 on average.", lines: lines), .failure(.wrongUnit))
        XCTAssertEqual(AskCheck.check("Over 6 days you slept 6 h 52 m.", lines: lines), .failure(.wrongUnit))
        // A qualified count keeps its unit, and a date stays a date (review on 2a00095).
        XCTAssertEqual(AskCheck.check("Last week you slept 6 h 52 m on average across 6 recorded nights.", lines: lines),
                       .success("Last week you slept 6 h 52 m on average across 6 recorded nights."))
        for n in ["7", "13"] {
            let reply = "Last week you slept 6 h 52 m on average across \(n) recorded nights."
            XCTAssertEqual(AskCheck.check(reply, lines: lines), .failure(.wrongUnit), reply)
        }
        let few = ["There are 3 recorded nights in the last 30 days. Ideas start once there are 7."]
        XCTAssertEqual(AskCheck.check("There are 7 recorded nights.", lines: few), .failure(.wrongUnit))
        XCTAssertEqual(AskCheck.check("There are 3 recorded nights; ideas start once there are 7.", lines: few),
                       .success("There are 3 recorded nights; ideas start once there are 7."))
    }

    func testQuantities() {
        let q = AskCheck.quantities("a 07:14 b 6\u{00A0}h 52m 6.52 hours 7,500 steps 60 % 2026-12-16")
        XCTAssertEqual(q.map(\.number), ["7:14", "6", "52", "6.52", "7,500", "60", "2026", "12", "16"])
        XCTAssertEqual(q.map { $0.unit ?? "-" }, ["-", "h", "m", "h", "-", "%", "-", "-", "-"])
        XCTAssertEqual(AskCheck.quantities("6 nights, 1 night, 3 days, 1 day").map { $0.unit ?? "-" },
                       ["night", "night", "day", "day"])
        XCTAssertEqual(AskCheck.quantities("7 recorded nights, Mon, 7 Dec, 20 of your 30 nights, 20 other nights")
                        .map { $0.unit ?? "-" }, ["night", "date", "-", "night", "night"])
    }

    func testEmptyLongAndNumberlessFail() {
        XCTAssertEqual(AskCheck.check(" \n", lines: lines), .failure(.empty))
        XCTAssertEqual(AskCheck.check(String(repeating: "6 ", count: 400), lines: lines), .failure(.tooLong))
        XCTAssertEqual(AskCheck.check("You slept.", lines: lines), .failure(.noNumber))
        XCTAssertEqual(AskCheck.check("No nights were recorded.", lines: ["No nights were recorded."]),
                       .success("No nights were recorded."))
    }

    func testThePlainFactsAlwaysPass() {
        let plain = lines.joined(separator: " ")
        XCTAssertEqual(AskCheck.check(plain, lines: lines), .success(plain))
    }

    func testNumbers() {
        XCTAssertEqual(AskCheck.numbers("a 07:14 b 6\u{00A0}h 52m 2026-12-16"), ["07", "14", "6", "52", "2026", "12", "16"])
        XCTAssertEqual(AskCheck.numbers("none"), [])
        XCTAssertEqual(AskCheck.words("You're 6\u{00A0}h in-bed."), ["you", "re", "h", "in", "bed"])
    }

    /// Answers the Mac trial passed on 5ce5278 (made-up sample nights) still pass the stricter check.
    func testTrialAnswersStillPass() {
        let travel = ["Time in bed was shorter on the 8 nights after: 6 h 48 m, against 7 h 46 m on 22 other nights.",
                      "Resting heart rate was about the same on the 8 nights after: 58 bpm, against 59 bpm on 22 other nights.",
                      "These compare your own nights of the last 30 days.",
                      "Days differ for many reasons, so this does not show what a tag does."]
        let reply = travel.joined(separator: " ")
        XCTAssertEqual(AskCheck.check(reply, lines: travel), .success(reply))
        let improve = ["Your average was 6 h 39 m, and 20 of your 30 nights had under 7 h asleep.",
                       "Try winding down 30 minutes earlier for a week, and see whether your time asleep goes up."]
        let worded = "Your average was 6 h 39 m, and 20 of your 30 nights had under 7 h asleep. "
            + "Try winding down 30 minutes earlier for a week, and see whether your time asleep goes up."
        XCTAssertEqual(AskCheck.check(worded, lines: improve), .success(worded))
    }

    // MARK: the lead (0.5.2)

    /// The facts Codex used: 6 h asleep out of 9 h in bed, less than usual.
    let swapFacts = [
        "Last week (Mon, 7 Dec to Sun, 13 Dec): 6 nights recorded.",
        "Average time asleep: 6\u{00A0}h, out of 9\u{00A0}h in bed.",
        "Your usual over your other 20 nights of the last 30 days: 7\u{00A0}h asleep, so 1\u{00A0}h less sleep than usual.",
    ]

    func testALeadWithNoNumbersPasses() {
        for lead in ["Here is how your sleep went last week, from your own nights.",
                     "This looks at your nights last week next to your usual.",
                     "Here's what your own nights show about last week. "] {
            XCTAssertEqual(AskCheck.checkLead(lead, lines: swapFacts),
                           .success(lead.trimmingCharacters(in: .whitespacesAndNewlines)), lead)
        }
    }

    func testALeadCanNotSwapFlipOrInventANumber() {
        // Codex's two cases on 0.5.1: the old check passed both.
        XCTAssertEqual(AskCheck.checkLead("You slept 9 h asleep out of 6 h in bed.", lines: swapFacts), .failure(.newNumber))
        XCTAssertEqual(AskCheck.checkLead("Your time asleep was -3 h.", lines: swapFacts), .failure(.newNumber))
        // Any digit, from any script, and spelled-out comparisons.
        XCTAssertEqual(AskCheck.checkLead("Your nights were ６ hours.", lines: swapFacts), .failure(.newNumber))
        XCTAssertEqual(AskCheck.checkLead("You slept more than usual last week.", lines: swapFacts), .failure(.newWord))
        // "less" is in the facts, and still not allowed in a lead.
        XCTAssertEqual(AskCheck.checkLead("You slept less last week.", lines: swapFacts), .failure(.newWord))
        XCTAssertEqual(AskCheck.checkLead("Last week was a good week for sleep.", lines: swapFacts), .failure(.newWord))
        XCTAssertEqual(AskCheck.checkLead("You did not sleep last week.", lines: swapFacts), .failure(.negation))
    }

    func testALeadStaysShortPlainAndInScript() {
        XCTAssertEqual(AskCheck.checkLead("   ", lines: swapFacts), .failure(.empty))
        XCTAssertEqual(AskCheck.checkLead(String(repeating: "your sleep ", count: 30), lines: swapFacts), .failure(.tooLong))
        XCTAssertEqual(AskCheck.checkLead("Here is your sleep. Here it is. Here it is again.", lines: swapFacts),
                       .failure(.tooLong))
        XCTAssertEqual(AskCheck.checkLead("Here is your sleep 💤", lines: swapFacts), .failure(.newWord))
        XCTAssertEqual(AskCheck.checkLead("Here is your sueño.", lines: swapFacts), .failure(.newWord))
        XCTAssertEqual(AskCheck.checkLead("Here is your insomnia report.", lines: swapFacts), .failure(.newWord))
    }

    func testEveryDirectionWordFailsALead() {
        // Even where the facts or the plain list hold it.
        for w in AskCheck.directionWords.sorted() {
            XCTAssertEqual(AskCheck.checkLead("Here is your sleep \(w) last week.", lines: swapFacts + ["\(w)."]),
                           .failure(.newWord), w)
        }
    }
}
