import XCTest
@testable import RingDiaryCore

/// The sentence under Readiness on Today (issue 241). All numbers are made up.
final class OvernightUnderReadinessTests: XCTestCase {
    private typealias R = OvernightChange.Reading
    private let none = OvernightChange.Reading(value: nil, usual: nil)
    private let usualRest = OvernightChange.Reading(value: 55, usual: 53...57)
    private let highRest = OvernightChange.Reading(value: 60, usual: 53...57)
    private let lowRest = OvernightChange.Reading(value: 50, usual: 53...57)
    private let usualHRV = OvernightChange.Reading(value: 45, usual: 41...50)
    private let highHRV = OvernightChange.Reading(value: 58, usual: 41...50)
    private let lowHRV = OvernightChange.Reading(value: 35, usual: 41...50)
    private let warm = OvernightChange.Reading(value: 37.1, usual: 36.3...36.7)
    private let goodParts = [(name: "resting_hr", value: 100), (name: "hrv", value: 100), (name: "temperature", value: 100),
                             (name: "sleep", value: 88), (name: "activity_balance", value: 100)]
    /// Both against the usual range, so as 7-night averages.
    private let averages = ScoreBasis(parts: [ScoreBasis.rangePart("resting_hr"), ScoreBasis.rangePart("hrv"),
                                              "temperature", "sleep", "activity_balance"])

    /// `slept`: minutes asleep, on a usual of 420.
    private func line(_ readiness: Int? = 97, parts: [(name: String, value: Int)]? = nil, flagged: [String] = [],
                      basis: ScoreBasis? = nil, learning: Bool = false,
                      slept: Int? = 420, rest: R? = nil, hrv: R? = nil, temperature: R? = nil) -> String? {
        OvernightChange.sentence(readiness: readiness, parts: parts ?? goodParts, flagged: flagged, basis: basis,
                                 learning: learning, day: "2026-11-29", asleepMinutes: slept,
                                 nights: (20...28).map { .init(iso: "2026-11-\($0)", asleepMinutes: 420) },
                                 restingHR: rest ?? none, hrv: hrv ?? none, temperature: temperature ?? none)
    }

    func testOneReadingOutsideItsRangeSaysWhichWayThatUsuallyIs() {
        let asUsual = "You slept about as long as your usual. "
        for (rest, hrv, words) in [
            (lowRest, usualHRV, "Your resting heart rate was below your usual range, usually the better direction."),
            (highRest, usualHRV, "Your resting heart rate was above your usual range, usually the less good direction."),
            (usualRest, highHRV, "Your HRV was above your usual range, usually the better direction."),
            (usualRest, lowHRV, "Your HRV was below your usual range, usually the less good direction."),
            (none, lowHRV, "Your HRV was below your usual range, usually the less good direction."),
        ] {
            XCTAssertEqual(line(rest: rest, hrv: hrv), asUsual + words)
        }
        // Skin temperature has no better direction, and stands in a sentence of its own.
        XCTAssertEqual(line(rest: usualRest, hrv: highHRV, temperature: warm),
                       asUsual + "Your HRV was above your usual range, usually the better direction. "
                           + "Your skin temperature was above your usual range.")
        // An average so low that it costs points: the card says "Check ring fit", so this doesn't say "better".
        let costly = [(name: "resting_hr", value: 87)] + goodParts.dropFirst()
        XCTAssertEqual(line(parts: costly, basis: averages, rest: lowRest),
                       asUsual + "Your resting heart rate was below your usual range.")
        // The same points for an average that is too high: last night's lower one is the better direction.
        XCTAssertEqual(line(parts: costly, flagged: ["resting_hr"], basis: averages, rest: lowRest),
                       asUsual + "Your resting heart rate was below your usual range, usually the better direction.")
        // Inside the range nothing is better or worse.
        XCTAssertEqual(line(rest: R(value: 56.5, usual: 53...57), hrv: usualHRV),
                       asUsual + "Your resting heart rate was on the higher side of your usual range.")
        XCTAssertEqual(line(rest: usualRest, hrv: usualHRV), asUsual + "Your overnight readings were in your usual range.")
    }

    /// Under "Learning your usual range: 7 of 28 nights" no reading is above a usual range.
    func testWhileTheUsualRangeIsLearnedItIsTheRangeSoFar() {
        for (rest, hrv, words) in [
            (highRest, usualHRV, "Your resting heart rate was above your range so far, usually the less good direction."),
            (R(value: 56.5, usual: 53...57), usualHRV, "Your resting heart rate was on the higher side of your range so far."),
            (usualRest, usualHRV, "Your overnight readings were in your range so far."),
        ] {
            XCTAssertEqual(line(learning: true, rest: rest, hrv: hrv), "You slept about as long as your usual. " + words)
        }
        for (rest, hrv) in [(highRest, highHRV), (lowRest, lowHRV), (highRest, lowHRV), (lowRest, highHRV)] {
            let text = line(learning: true, slept: 300, rest: rest, hrv: hrv, temperature: warm) ?? ""
            XCTAssertTrue(text.contains("your range so far") && !text.contains("usual range"), text)
        }
    }

    /// Two readings outside keep `OvernightChange`'s own words, with the temperature after them.
    func testBothOutsideKeepTheirOwnSentence() throws {
        let both = try XCTUnwrap(OvernightChange.readingLine(restingHR: highRest, hrv: highHRV, temperature: none))
        XCTAssertEqual(line(slept: nil, rest: highRest, hrv: highHRV), both)
        XCTAssertEqual(line(slept: nil, rest: highRest, hrv: highHRV, temperature: warm),
                       both + " Your skin temperature was above your usual range.")
    }

    /// The night of the pictures: Readiness 98 above a short night and a heart rate that is off.
    func testAHighScoreOverANightThatWasOffSaysFirstWhatHeldItUp() {
        XCTAssertEqual(line(98, basis: averages, slept: 378, rest: highRest),
                       "Your 7-night averages of resting heart rate and HRV held Readiness up. "
                           + "You slept 42 minutes less than your usual. "
                           + "Your resting heart rate was above your usual range, usually the less good direction.")
        // A short night alone, before there is a usual range: the parts are last night's own.
        XCTAssertEqual(line(97, slept: 378), "Your resting heart rate and HRV held Readiness up. "
                                                 + "You slept 42 minutes less than your usual.")
        // Every kind of off night, together and alone.
        for (slept, rest, hrv, temperature) in [
            (300, highRest, lowHRV, warm), (nil, highRest, usualHRV, none), (nil, usualRest, lowHRV, none),
            (nil, none, none, warm), (300, R(value: 56.5, usual: 53...57), usualHRV, none),
            (nil, usualRest, R(value: 41.5, usual: 41...50), none),
        ] as [(Int?, R, R, R)] {
            let text = line(97, basis: averages, slept: slept, rest: rest, hrv: hrv, temperature: temperature) ?? ""
            XCTAssertTrue(text.hasPrefix("Your 7-night averages of resting heart rate and HRV held Readiness up. "), text)
        }
    }

    func testOtherwiseTheSentenceStandsAlone() {
        // Something named was good or as usual, so the words already fit the number.
        for (slept, rest, hrv) in [(378, highRest, highHRV), (378, usualRest, highHRV), (378, usualRest, usualHRV),
                                   (420, highRest, usualHRV), (500, highRest, usualHRV)] as [(Int, R, R)] {
            let text = line(97, slept: slept, rest: rest, hrv: hrv) ?? ""
            XCTAssertTrue(text.hasPrefix("You slept "), text)
        }
        // Not a high score, no score, or nothing to say.
        for score in [84, 60, nil] as [Int?] {
            XCTAssertEqual(line(score, slept: 378)?.contains("held"), false)
        }
        XCTAssertEqual(line(85, slept: 378)?.contains("held Readiness up."), true)
        XCTAssertNil(line(97, slept: nil))
    }

    func testOnlyPartsHigherThanTheScoreAreNamed() {
        func held(_ score: Int, _ parts: [(name: String, value: Int)], _ basis: ScoreBasis? = nil) -> String? {
            OvernightChange.heldUp(readiness: score, parts: parts, basis: basis)
        }
        XCTAssertEqual(held(90, [("resting_hr", 84), ("hrv", 92), ("sleep", 95), ("activity_balance", 100)]),
                       "Your HRV and activity balance held Readiness up.")
        // The average stands last, so "and" can't read as part of it.
        XCTAssertEqual(held(90, [("resting_hr", 84), ("hrv", 100), ("sleep", 92), ("activity_balance", 100)], averages),
                       "Your activity balance and 7-night average of HRV held Readiness up.")
        XCTAssertEqual(held(90, [("resting_hr", 95), ("hrv", 70), ("temperature", 100), ("sleep", 80)]),
                       "Your resting heart rate and skin temperature held Readiness up.")
        XCTAssertEqual(held(86, [("resting_hr", 95), ("hrv", 70), ("sleep", 80)]), "Your resting heart rate held Readiness up.")
        // As high as the score can be a rounded part that pulled it down: without this Sleep the score was 96.
        XCTAssertEqual(held(95, [("resting_hr", 87), ("hrv", 100), ("temperature", 100), ("sleep", 95)]),
                       "Your HRV and skin temperature held Readiness up.")
        XCTAssertNil(held(85, [("hrv", 85), ("sleep", 86)]))
        // A full score has nothing higher.
        XCTAssertEqual(held(100, [("resting_hr", 100), ("hrv", 100), ("sleep", 100)]),
                       "Your resting heart rate and HRV held Readiness up.")
        // Before the usual range is known a part is last night's own reading, so not one that the sentence calls off.
        XCTAssertEqual(line(85, parts: [("resting_hr", 90), ("hrv", 88), ("sleep", 80)], slept: nil, hrv: lowHRV)?
            .hasPrefix("Your resting heart rate held Readiness up. "), true)
        // Nor a Sleep score that is still high after a night called short.
        XCTAssertEqual(line(91, parts: [("resting_hr", 80), ("hrv", 85), ("temperature", 100), ("sleep", 100)], slept: 345),
                       "You slept 1 hour 15 minutes less than your usual.")
        // Nor an average that the card explains with "Check ring fit".
        XCTAssertEqual(line(85, parts: [("resting_hr", 97), ("hrv", 70), ("sleep", 80)], basis: averages, slept: 378),
                       "You slept 42 minutes less than your usual.")
        // An average that the Readiness card calls off its usual range isn't named, however little it lost.
        XCTAssertEqual(line(97, flagged: ["hrv"], basis: averages, slept: 378),
                       "Your skin temperature and 7-night average of resting heart rate held Readiness up. "
                           + "You slept 42 minutes less than your usual.")
        XCTAssertEqual(line(97, flagged: ["hrv", "resting_hr"], basis: averages, slept: 378),
                       "You slept 42 minutes less than your usual.")
        // The two small parts alone didn't hold it up.
        XCTAssertNil(held(87, [("resting_hr", 84), ("hrv", 84), ("temperature", 100), ("sleep", 84), ("activity_balance", 100)]))
        XCTAssertNil(held(90, []))
        // A temperature that the sentence calls off isn't also what held the score up.
        XCTAssertEqual(line(90, parts: [("resting_hr", 95), ("hrv", 80), ("temperature", 100), ("sleep", 80)], slept: nil,
                            temperature: warm),
                       "Your resting heart rate held Readiness up. Your skin temperature was above your usual range.")
    }
}
