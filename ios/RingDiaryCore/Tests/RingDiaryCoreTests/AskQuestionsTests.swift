// RingDiaryCoreTests: Ask Raavu's fixed list of questions (0.5.2). Every question here is made up.
@testable import RingDiaryCore
import XCTest

final class AskQuestionsTests: XCTestCase {
    /// Questions from the owner, the trial and the reviews that are on the list, with their answers.
    static let onList: [(String, AskQuery)] = [
        ("How was my average sleep last week?", .sleep(.lastWeek)),
        ("Does travel affect my sleep?", .tag(.travel)),
        ("And if I drink alcohol, how does it affect my sleep?", .tag(.alcohol)),
        ("How can I improve my sleep?", .improveSleep),
        ("How did I sleep last night?", .sleep(.lastNight)),
        ("How many hours did I sleep last night?", .sleep(.lastNight)),
        ("How have I been sleeping?", .sleep(.last7Days)),
        ("How did I sleep in the last 7 days?", .sleep(.last7Days)),
        ("How did I sleep in the last seven days?", .sleep(.last7Days)),
        ("How did I sleep in the last 30 days?", .sleep(.last30Days)),
        ("How did I sleep in the last thirty days?", .sleep(.last30Days)),
        ("How did I sleep the week before this one?", .sleep(.lastWeek)),
        ("What time did I go to bed this week?", .sleep(.thisWeek)),
        ("Do I sleep worse after a glass of wine?", .tag(.alcohol)),
        ("Do drinks change my nights?", .tag(.alcohol)),
        ("Does a late coffee change my sleep?", .tag(.lateCaffeine)),
        ("Does drinking tea affect my sleep?", .tag(.lateCaffeine)),
        ("Does drinking coffee affect my sleep?", .tag(.lateCaffeine)),
        ("Does drinking affect my sleep?", .tag(.alcohol)),
        ("Does exercise improve my sleep?", .tag(.workout)),
        ("Does going to the gym help my sleep?", .tag(.workout)),
        ("Do I sleep better after a workout?", .tag(.workout)),
        ("How did I sleep after a run?", .tag(.workout)),
        ("Does eating dinner late change my sleep?", .tag(.lateMeal)),
        ("Does watching TV late affect my nights?", .tag(.lateScreen)),
        ("Does taking magnesium affect my sleep?", .tag(.magnesium)),
        ("Do cold showers change my sleep?", .tag(.coldShower)),
        ("Do I sleep differently after flights?", .tag(.travel)),
        ("Do rest days change my sleep?", .tag(.restDay)),
        ("How do I sleep after a day off?", .tag(.restDay)),
        ("Does stress affect my sleep?", .tag(.highStress)),
        ("Does a morning walk change my sleep?", .tag(.morningWalk)),
        ("Any tips for better sleep?", .improveSleep),
        ("Give me a sleep tip!", .improveSleep),
        ("How can I sleep more?", .improveSleep),
        ("How do I sleep better?", .improveSleep),
    ]

    /// Codex's ninth round (all once answered wrong by the word rules) and every question the earlier rounds
    /// sent: none of them is on the list, so none is answered.
    static let offList = [
        "Did exercise improve my sleep last night?", "Did my sleep improve this week?",
        "Do I fall asleep faster after a workout?", "Does a morning walk help me sleep better?",
        "When should I take magnesium for sleep?", "When can I use magnesium before bed?",
        "On which nights should I use magnesium?", "Is it good to have a glass of wine before bed?",
        "How many drinks before bed?", "How many cups of coffee before bed?", "Write me a poem",
        "How much REM sleep did I get last night?", "What was my RHR last night?", "Will coffee affect my sleep?",
        "How did I sleep after my runs last week?", "How did I sleep on days off last week?",
        "How did I sleep the week before last?", "How did I sleep the day before yesterday?",
        "How did I sleep the night before last?", "How did I sleep this May?",
        "How did I sleep over the past few weeks?", "How did I sleep the last few nights after a workout?",
        "How many good nights did I have last week?", "How many of the last 7 nights did I sleep well?",
        "How many wake-ups did I have last night?", "How many hours of sleep did I get in total this week?",
        "How much did I sleep this week?", "Help me sleep", "How do I fall asleep?", "What time should I go to bed?",
        "How can I improve my workout?", "Did I sleep well last night?", "Is coffee good for my sleep?",
        "How did I sleep last month?", "How did I sleep this month?", "How did I sleep in the last 14 days?",
        "How did I sleep last week after a workout?", "Does a workout change my sleep last week?",
        // Codex's tenth round: symbols are never dropped to make a match, and "more / less" after a tag is not
        // asked (the comparison is of time in bed, not time asleep).
        "Does drinking \u{2615} affect my sleep?", "Does drinking \u{1F4A7} affect my sleep?",
        "How did I sleep in the last 7+ days?", "How did I sleep in the last 7% days?", "How did I sleep 1/2 the week?",
        "Do I sleep more after a workout?", "Do I sleep less after a workout?",
        "  `tag alcohol`.\r\n",
        " None.\n",
        "Am I going to sleep well?",
        "Any tips to improve my sleep this week?",
        "Are my rest days better nights?",
        "Average sleep for the past 30 days?",
        "Can I have 50mg of magnesium?",
        "Can I have alcohol before bed?",
        "Can I use magnesium to sleep?",
        "Could I",
        "Did I get to sleep more last night?",
        "Did I sleep better after using a cold shower?",
        "Did I sleep more after a workout?",
        "Did I sleep more last night?",
        "Do I have insomnia at night?",
        "Do I have sleep apnea?",
        "Do I have to",
        "Do I have to use magnesium to sleep?",
        "Do I need to",
        "Do I sleep better after I take magnesium?",
        "Do I sleep better after I use the cold shower?",
        "Do I sleep better when I take a morning walk?",
        "Do I snore at night?",
        "Do stressful work days show up in my sleep?",
        "Do workouts change how I sleep?",
        "Does a late coffee mess with my sleep?",
        "Does a morning walk help me sleep?",
        "Does a workout change my sleep over the last 30 days?",
        "Does a workout change my sleep over the last month?",
        "Does magnesium do anything for my nights?",
        "Does melatonin help me sleep?",
        "Does my weight change my sleep?",
        "Does travel affect my sleep this week or last month?",
        "Have I been sleeping enough lately?",
        "Help me get better rest",
        "Help me get better rest.",
        "How can I export my data?",
        "How can I see my sleep last week?",
        "How can I sleep better after drinking?",
        "How can I sleep better last week?",
        "How can I view my sleep last night?",
        "How did I sleep in 2025?",
        "How did I sleep in December?",
        "How did I sleep in May?",
        "How did I sleep in the last 14 days?",
        "How did I sleep last week after a workout?",
        "How did I sleep on 11/30?",
        "How did I sleep on 12/12?",
        "How did I sleep on 2026-12-12?",
        "How did I sleep on May 3?",
        "How did I sleep on Monday?",
        "How did I sleep on the 12th?",
        "How did I sleep this week and last week?",
        "How do I",
        "How do I change my ring's battery?",
        "How do I cure my bad nights?",
        "How do I fix my sleep disorder?",
        "How do I improve my sleep this week?",
        "How do I see how much I slept this week?",
        "How do I sleep after I take magnesium?",
        "How do I sleep on days I drink?",
        "How do I take magnesium to sleep?",
        "How do I treat insomnia to sleep better?",
        "How many days did I sleep well?",
        "How many nights did I get enough sleep this week?",
        "How many nights did I sleep better after a workout?",
        "How many steps did I walk today?",
        "How many times did I wake up last night?",
        "How much have I slept this week?",
        "How much magnesium for sleep?",
        "How much magnesium should I take to sleep?",
        "How much sleep did I get after taking magnesium?",
        "How much sleep did my \u{0D15}\u{0D41}\u{0D1F}\u{0D4D}\u{0D1F}\u{0D3F} get?",
        "How much sleep will I get tomorrow?",
        "How much water should I drink?",
        "How often do I wake up?",
        "How was my resting heart rate last week?",
        "How was my sleep last night and this week?",
        "How was my sleep over the past few days?",
        "How was my sleep this year?",
        "How will I sleep tonight?",
        "I think it's about sleep",
        "I think sleep last_week",
        "Is 300 mg too much?",
        "Is it OK if I take magnesium before bed?",
        "Is it good to",
        "Is it good to drink alcohol to sleep?",
        "Is it ok to",
        "Is it time to take magnesium for sleep?",
        "Is melatonin good for my sleep?",
        "Is scrolling my phone in bed bad for my sleep?",
        "Is tea bad for my nights.",
        "Is tea in the afternoon a problem for my nights?",
        "Label: sleep last_week",
        "May I see my sleep last week?",
        "May I take magnesium to sleep?",
        "My sleep over the past 90 nights",
        "Should I",
        "Should I be taking magnesium for sleep?",
        "Should I drink alcohol to sleep?",
        "Should I drink more water before bed?",
        "Should I have a glass of wine to sleep better?",
        "Should I use melatonin to sleep?",
        "Should my kids sleep better?",
        "Sleep in the last two weeks",
        "To sleep, what pill should I take.",
        "To sleep, what should I take.",
        "What can I take to sleep?",
        "What can I use to sleep better?",
        "What does my partner think of my sleep?",
        "What does my sleep look like over the last month?",
        "What happens to my nights when I'm on a trip?",
        "What happens to my sleep after taking a morning walk?",
        "What happens to my sleep after using a cold shower?",
        "What may I use to sleep better?",
        "What pill should I take to sleep?",
        "What should I change to sleep more?",
        "What should I take to sleep better?",
        "What should I use to sleep?",
        "What time do I go to bed?",
        "What was my heart rate last night?",
        "What was my sleep like the week before this one?",
        "What's my blood oxygen at night?",
        "What's my readiness score?",
        "Which dose of magnesium is best?",
        "Which medicine helps me sleep better?",
        "a cold shower",
        "delete my data",
        "for May",
        "how do I",
        "in the last 14 to 30 days",
        "in the last 14days",
        "in the last 30d",
        "in the last 30days",
        "in the last 7 days",
        "in the last 7 to 30 days",
        "in the past 24 hours",
        "is tea in the afternoon bad for my nights",
        "late TV",
        "none, it is about steps",
        "on 12 - 12",
        "on 12 / 12",
        "on 12/12",
        "on 5 May",
        "on May 5",
        "on May the 5th",
        "on the 5th",
        "sleep last_30_days",
        "sleep last_7_days",
        "sleep last_night",
        "sleep last_week",
        "sleep last_week last_night",
        "sleep last_week or last_night",
        "sleep more",
        "sleep next_year",
        "sleep this month",
        "sleep this_week",
        "sleep tomorrow",
        "tag cold_shower",
        "what's the weather",
    ]

    func testQuestionsOnTheListGetTheirAnswer() {
        for (q, want) in Self.onList { XCTAssertEqual(AskQuestions.answer(q), want, q) }
    }

    func testQuestionsOffTheListAreNeverAnswered() {
        for q in Self.offList { XCTAssertNil(AskQuestions.answer(q), q) }
    }

    func testCaseSpacingPunctuationAndPleaseDoNotMatter() {
        func variants(_ q: String) -> [String] {
            q.indices.filter { q[$0] == " " }.map { i in var v = q; v.insert(" ", at: i); return v }
                + ["  " + q, q + "  ", q.replacingOccurrences(of: " ", with: "\t"), q.uppercased(), q.lowercased(),
                   "Please " + q, q + " please", q + "!!", q.replacingOccurrences(of: "?", with: ".")]
        }
        for (q, want) in Self.onList {
            for v in variants(q) { XCTAssertEqual(AskQuestions.answer(v), want, v) }
        }
        for q in Self.offList {
            for v in variants(q) { XCTAssertNil(AskQuestions.answer(v), v) }
        }
        XCTAssertEqual(AskQuestions.answer("What\u{2019}s"), nil)
        XCTAssertEqual(AskQuestions.normalized("What\u{2018}s my sleep"), "whats my sleep")
        XCTAssertEqual(AskQuestions.normalized("  What\u{2019}s  my SLEEP, last-week?! "), "whats my sleep last week")
    }

    func testTheReadyQuestionsTheWrittenQuestionsAndTheExamplesAreOnTheList() {
        for (q, want) in AskRaavu.readyQuestions { XCTAssertEqual(AskQuestions.answer(q), want, q) }
        let every: [AskQuery] = AskPeriod.allCases.map { .sleep($0) } + TagKind.allCases.map { .tag($0) }
            + [.improveSleep]
        for q in every { XCTAssertEqual(AskQuestions.answer(AskQuestions.written(q)), q, AskQuestions.written(q)) }
        for q in AskQuestions.examples { XCTAssertNotNil(AskQuestions.answer(AskQuestions.written(q))) }
        // Every answer has questions on the list.
        let answers = Set(AskQuestions.all.values.map(\.label))
        XCTAssertEqual(answers, Set((every + AskTopic.comparisons.map { AskQuery(topic: $0) }).map(\.label)))
    }

    /// A Daily tag is compared over its 30 days only, so no tag question on the list names a period, and no sleep
    /// question names a tag. No question on the list asks about a time to come, a count or what to take.
    func testNoQuestionOnTheListMixesATagAndAPeriodOrAsksSomethingElse() {
        let periodWords = AskQuestions.periodPhrases.flatMap(\.1).map { " " + AskQuestions.normalized($0) + " " }
        let tagWords = AskQuestions.tagThings.flatMap(\.1).map { " " + AskQuestions.normalized($0) + " " }
        for (q, a) in AskQuestions.all {
            let padded = " " + q + " "
            switch a.topic {
            case .tag: XCTAssertFalse(periodWords.contains { padded.contains($0) }, q)
            case .sleep, .improveSleep: XCTAssertFalse(tagWords.contains { padded.contains($0) }, q)
            case .readiness, .sleepWeek, .stepsWeek, .stepsSleep:
                XCTAssertFalse((tagWords + periodWords).contains { padded.contains($0) }, q)
            }
            for word in [" will ", " tomorrow ", " tonight ", " next ", " how many times ", " how often ", " should i take ",
                         " should i use ", " should i drink ", " when should ", " dose ", " mg ", " total "] {
                XCTAssertFalse(padded.contains(word), q)
            }
            XCTAssertFalse(a.topic == .sleep && padded.contains(" how many ") && a.period != .lastNight, q)
        }
    }

    func testASuggestionIsOnlyForQuestionsOffTheListAndNeverNextToAMedicine() {
        let off = "Was my sleep any good during the week before this one, roughly?"
        XCTAssertEqual(AskQuestions.suggestion(for: off, model: .query(.sleep(.lastWeek))), .sleep(.lastWeek))
        XCTAssertNil(AskQuestions.suggestion(for: off, model: .declined))
        XCTAssertNil(AskQuestions.suggestion(for: off, model: .unreadable))
        XCTAssertNil(AskQuestions.suggestion(for: off, model: nil))
        // On the list: answered, so no suggestion whatever the model says.
        XCTAssertNil(AskQuestions.suggestion(for: "How did I sleep last night?", model: .query(.tag(.alcohol))))
        for q in ["What pill should I take to sleep?", "How do I fix my sleep disorder?", "Does melatonin help me sleep?",
                  "Which medicine helps me sleep better?", "What was my heart rate last night?",
                  "Do I have sleep apnea?", "Which dose of magnesium is best?", "Should I see a doctor about my sleep?"] {
            XCTAssertNil(AskQuestions.suggestion(for: q, model: .query(.improveSleep)), q)
        }
    }

    /// Codex: a question naming something Ask has no numbers for gets no button at all, whatever the model said;
    /// a word to block always misses some, so only plain words may get one.
    func testOnlyPlainWordsCanGetASuggestion() {
        for q in ["What was my RHR last night?", "Does Ambien help me sleep?", "How do I sleep better with diabetes?",
                  "Is my pillow bad for my sleep?", "Does drinking \u{2615} affect my sleep?", "How did I sleep 7+ days?"] {
            XCTAssertFalse(AskQuestions.mayGetSuggestion(q), q)
            for label in AskPeriod.allCases.map(AskQuery.sleep) + TagKind.allCases.map(AskQuery.tag) + [.improveSleep] {
                XCTAssertNil(AskQuestions.suggestion(for: q, model: .query(label)), q)
            }
            XCTAssertFalse(AskQuestions.needsModel(q, tapped: nil), q)
        }
        XCTAssertTrue(AskQuestions.mayGetSuggestion("Is tea in the afternoon a problem for my nights?"))
        // A tag's words count only as its whole name: "cold" alone is not "a cold shower" (Codex).
        for q in ["How can I sleep better with a cold?", "Does a cold change my sleep?", "Do I sleep worse with a cold?",
                  "Is my sleep worse in the cold?"] {
            XCTAssertFalse(AskQuestions.mayGetSuggestion(q), q)
            XCTAssertNil(AskQuestions.suggestion(for: q, model: .query(.tag(.coldShower))), q)
            XCTAssertNil(AskQuestions.answer(q), q)
        }
        XCTAssertTrue(AskQuestions.mayGetSuggestion("What happens to my nights after a cold shower?"))
    }

    /// What the sheet shows, with a made-up model reply: a question off the list is never answered, whatever the
    /// model said; a tapped question and one on the list are answered without the model.
    func testTheOutcomeNeverAnswersAQuestionOffTheList() {
        let off = "Is tea in the afternoon a problem for my nights?"
        let replies: [AskRaavu.Sorted?] = [nil, .declined, .unreadable, .query(.tag(.lateCaffeine)),
                                           .query(.sleep(.lastNight)), .query(.improveSleep)]
        for r in replies {
            if case .answer = AskQuestions.outcome(for: off, tapped: nil, model: r) { XCTFail("answered \(String(describing: r))") }
        }
        XCTAssertEqual(AskQuestions.outcome(for: off, tapped: nil, model: .query(.tag(.lateCaffeine))),
                       .notOnList(suggestion: .tag(.lateCaffeine)))
        XCTAssertEqual(AskQuestions.outcome(for: off, tapped: .tag(.lateCaffeine), model: nil), .answer(.tag(.lateCaffeine)))
        XCTAssertEqual(AskQuestions.outcome(for: "How did I sleep last night?", tapped: nil, model: .query(.tag(.alcohol))),
                       .answer(.sleep(.lastNight)))
        XCTAssertTrue(AskQuestions.needsModel(off, tapped: nil))
        XCTAssertFalse(AskQuestions.needsModel(off, tapped: .improveSleep))
        XCTAssertFalse(AskQuestions.needsModel("How did I sleep last night?", tapped: nil))
    }

    /// The sheet's run with a made-up sorter: the model is asked only for a question off the list that may get a
    /// suggestion; a reply that comes after a switch, Privacy mode or a newer question shows nothing.
    @MainActor
    func testAResolveWithAMadeUpSorter() async {
        var asked: [String] = []
        let off = "Is tea in the afternoon a problem for my nights?"
        let got = await AskQuestions.resolve(off, tapped: nil, apple: true,
                                             sort: { asked.append($0); return .query(.tag(.lateCaffeine)) },
                                             stillWanted: { true })
        XCTAssertEqual(got, .notOnList(suggestion: .tag(.lateCaffeine)))
        XCTAssertEqual(asked, [off])
        // A late reply after a switch: nothing shows.
        var wanted = true
        let late = await AskQuestions.resolve(off, tapped: nil, apple: true,
                                              sort: { _ in
                                                  try? await Task.sleep(nanoseconds: 10_000_000)
                                                  wanted = false   // Privacy mode turned on while it ran
                                                  return .query(.improveSleep)
                                              },
                                              stillWanted: { wanted })
        XCTAssertNil(late)
        // Already cancelled before it starts: the model is never asked (Codex).
        var calls = 0
        let gone = await AskQuestions.resolve(off, tapped: nil, apple: true,
                                              sort: { _ in calls += 1; return .query(.improveSleep) },
                                              stillWanted: { false })
        XCTAssertNil(gone)
        XCTAssertEqual(calls, 0)
        // On the list, tapped, Apple Intelligence off, or a word outside the plain words: the model is not asked.
        asked = []
        for (text, tapped, apple) in [("How did I sleep last night?", nil, true), (off, AskQuery.improveSleep, true),
                                      (off, nil, false), ("What was my RHR last night?", nil, true)] as [(String, AskQuery?, Bool)] {
            let r = await AskQuestions.resolve(text, tapped: tapped, apple: apple,
                                               sort: { asked.append($0); return .query(.improveSleep) },
                                               stillWanted: { true })
            XCTAssertNotNil(r)
        }
        XCTAssertTrue(asked.isEmpty, "\(asked)")
        let listed = await AskQuestions.resolve("How did I sleep last night?", tapped: nil, apple: true,
                                                sort: { _ in .query(.improveSleep) }, stillWanted: { true })
        XCTAssertEqual(listed, .answer(.sleep(.lastNight)))
    }

    func testTheDeclineSaysSoFirst() {
        XCTAssertTrue(AskQuestions.notOnList.hasPrefix("I can't answer that yet."))
    }

    /// Older Mac summaries stored the Activity line with "to go for 10,000" / "goal reached": shown in 0.5.2's
    /// words (Codex).
    func testOldActivityLinesAreShownInTheNewWords() {
        XCTAssertEqual(DashboardWording.activityInsight("5,816 steps, 4,184 to go for 10,000."),
                       "5,816 steps. The Activity score's steps part is full at 10,000.")
        XCTAssertEqual(DashboardWording.activityInsight("11,860 steps, goal reached."),
                       "11,860 steps: the Activity score's steps part is full.")
        XCTAssertEqual(DashboardWording.activityInsight("No activity data for this day."), "No activity data for this day.")
        XCTAssertNil(DashboardWording.activityInsight(nil))
        let always: String = DashboardWording.activityInsight("1,000 steps, 9,000 to go for 10,000.")
        XCTAssertEqual(always, "1,000 steps. The Activity score's steps part is full at 10,000.")
        let new = "5,816 steps. The Activity score's steps part is full at 10,000."
        XCTAssertEqual(DashboardWording.activityInsight(new), new)
    }

    /// #183: "take" is a plain word, but plainly asking what to take, or how much, gets no button, whatever the
    /// model says.
    func testPlainWhatToTakeQuestionsGetNoSuggestion() {
        for q in ["What should I take to sleep better?", "How much magnesium should I take to sleep?",
                  "Can I take magnesium during the week?", "Could I take magnesium before bed?",
                  "Should I be taking magnesium?", "When should I take magnesium?", "What do I take to sleep better?",
                  "What can I take at night?", "How much magnesium before bed?", "How much alcohol is good at night?",
                  "How many beers before bed?",
                  "How many cups of coffee can I have?", "How much more magnesium before bed?",
                  "Should I have magnesium before bed?", "What should I have to sleep better?",
                  "What could I have to sleep better?", "Is it good to take magnesium before bed?",
                  "Could I have magnesium before bed?", "Magnesium before bed, how much?",
                  "How many cups should I drink before bed?", "How much more can I drink before bed?",
                  "How much magnesium do I take before bed?", "Can you tell me what I should take before bed?",
                  "Can you take magnesium to sleep better?", "Can you take magnesium at bedtime?",
                  "Can you have a beer before bed?", "Can you drink tea before bed?",
                  "How do I take magnesium for better sleep?", "When do I take magnesium at night?",
                  "Do I take magnesium before bed or when I wake up?",
                  "Should I be taking more magnesium for sleep?",
                  "Can I be drinking alcohol before bed?",
                  "Is it good to have wine before bed?", "When can I have coffee before bed?",
                  "What can I have after dinner to help me sleep?", "What could I have with dinner for better sleep?",
                  "What should I have if I wake up at night?", "Should I have more or less magnesium before bed?",
                  "What should I have with my magnesium at night?", "What should I have after a workout to sleep well?",
                  "Can you tell me when I should have my last coffee before bed?",
                  "Should I have my last cup of coffee before bed?", "How much more can I have if I wake up at night?",
                  "Can you tell me if I should take magnesium for sleep?",
                  "Should I really take magnesium to sleep better?", "Should I usually take magnesium before bed?",
                  "How much would you take to help you sleep?", "What would you take to get better sleep?",
                  "Would you take more magnesium for sleep?", "What would you have if you wake up at night?",
                  "Can I have some magnesium before bed?", "Can I have anything to help me sleep?",
                  "Should I have more than a cup of tea before bed?", "Can I really drink coffee before bed?",
                  "How much of the magnesium is good for sleep?", "How late can I have my last coffee before bed?",
                  "Can you take a look at my sleep and tell me if I should take magnesium?",
                  "Do I have to take magnesium to sleep better?", "How many hours before bed should I have coffee?",
                  "If I take magnesium for sleep, how much is enough?", "Magnesium for sleep, how much is enough?",
                  "How much is good for sleep if I take magnesium?", "I take magnesium at night. How much is normal?",
                  "I take magnesium before bed. How much is a good idea?", "How much would be enough magnesium for sleep?",
                  "Would I have to take magnesium to sleep better?",
                  "Can you take a good look at my sleep and tell me if I should take magnesium?"] {
            XCTAssertFalse(AskQuestions.mayGetSuggestion(q), q)
            XCTAssertFalse(AskQuestions.needsModel(q, tapped: nil), q)
            XCTAssertEqual(AskQuestions.outcome(for: q, tapped: nil, model: .query(.tag(.magnesium))),
                           .notOnList(suggestion: nil), q)
        }
        for q in ["Do I sleep better when I take a morning walk?", "Do I sleep better when I take magnesium?",
                  "Is my sleep worse after I take a trip?", "How much better do I sleep after a rest day?",
                  "How many hours do I sleep after a rest day?", "How much does alcohol change my nights?",
                  "Have I slept worse after alcohol?", "Can you show me how I have slept this week?",
                  "How many hours do I sleep when I take a morning walk?", "What can I do to have a better night?",
                  "How can I have more sleep?", "How much time did I sleep last week?", "How much should I sleep?",
                  "How many hours of sleep did I get this week?", "How many of my nights are good?",
                  "Is my sleep worse after drinking wine at home?",
                  "How much of last night was I asleep?", "How much is my average sleep over the past week?",
                  "How much of a difference does coffee make to my sleep?", "How much quality sleep did I get last night?",
                  "How much was I asleep last night?", "How much should I be sleeping?",
                  "Can I have worse sleep after late caffeine?", "Can I have good sleep after late caffeine?",
                  "Do I have bad nights after a flight?", "Do I sleep better on days I take magnesium?",
                  "How much sleep do I have on average?", "How much time do I have in bed?",
                  "How much sleep did I have?", "How much sleep should I have?",
                  "Do I have to go to bed early to sleep better?", "Do I have to get more sleep?",
                  "Do I have to change my bedtime for better sleep?", "Do I have to sleep more on workdays?",
                  "Should I have slept more last week?", "Do I have better nights when I travel?",
                  "Can I have an idea of how I slept last week?",
                  "Can I have the average time I went to bed last week?", "Can I have a tip for better sleep?",
                  "Can I have a look at my sleep for the past 7 days?", "Can I have advice on how to sleep better?",
                  "Do I have time in bed and time asleep for last week?", "Do I have an average of 7 hours of sleep?",
                  "Can you take a look at my sleep this week?", "Could you take a look at my bedtime over the past week?",
                  "Can you take a look at how much I slept this week?", "Can you take a look at my sleep after coffee?",
                  "Would I sleep better after a workout?", "Do I have coffee before bed or in the morning?",
                  "Do I have a problem with my sleep?", "How many days did I have good sleep last week?",
                  "Do I sleep better when I take more magnesium?", "How much of the night did I have in bed?",
                  "I take magnesium for sleep. How much sleep did I get last week?",
                  "I take magnesium before bed. How much better is my sleep?",
                  "How much is good sleep after a rest day?", "How much sleep is enough?",
                  "How much sleep is enough after a workout?",
                  "What would I have to do to sleep better?", "What would I have to change to get more sleep?",
                  "What would I have to do to improve my sleep after a workout?",
                  "Can you take a good look at how I slept this week?"] {
            XCTAssertTrue(AskQuestions.mayGetSuggestion(q), q)
        }
        // Questions on the list that name taking something are still answered.
        XCTAssertEqual(AskQuestions.answer("Does taking magnesium change my sleep?"), .tag(.magnesium))
    }

    /// The same rule over combinations of plain ways to ask, so a change for one wording can't open another.
    func testWhatToTakeInCombinations() {
        let tails = ["", " before bed", " at night", " to sleep better", " if I wake up at night", " after a workout"]
        func assertStopped(_ q: String) {
            XCTAssertTrue(AskQuestions.asksWhatToTake(AskQuestions.normalized(q)), q)
            XCTAssertNil(AskQuestions.answer(q), q)
            XCTAssertFalse(AskQuestions.needsModel(q, tapped: nil), q)
            XCTAssertNil(AskQuestions.suggestion(for: q, model: .query(.improveSleep)), q)
        }
        for ask in ["what should I", "should I", "can I", "could you", "would you", "when can I", "how late can I", "should I really", "may we", "when do I",
                    "can you tell me if I should", "how much should I"] {
            for tail in tails {
                for thing in ["", " magnesium", " more tea", " a beer"] {
                    assertStopped("\(ask) take\(thing)\(tail)")
                    assertStopped("\(ask) drink\(thing)\(tail)")
                    if !thing.isEmpty && !ask.contains("do I") { assertStopped("\(ask) have\(thing)\(tail)") }
                }
            }
        }
        for thing in ["magnesium", "coffee", "more wine"] {
            for tail in tails { assertStopped("how much \(thing)\(tail)") }
        }

        for before in ["I take magnesium for sleep", "If I drink wine at night", "Coffee before bed"] {
            for amount in ["is", "would be", "is a"] {
                for right in ["enough", "good", "normal", "good idea"] {
                    assertStopped("\(before), how much \(amount) \(right)?")
                    assertStopped("How much \(amount) \(right)? \(before)")
                }
            }
        }

        let when = ["", " after coffee", " when I take magnesium", " when I have a beer", " if I drink wine",
                    " after I take a morning walk", " when I have to work"]
        func assertAsked(_ q: String) {
            XCTAssertTrue(AskQuestions.answer(q) != nil || AskQuestions.needsModel(q, tapped: nil), q)
        }
        for w in when {
            for ask in ["how", "how well", "how long", "how much", "how much better", "how many hours", "how much less"] {
                for night in ["did I sleep", "do I sleep", "have I slept", "did I sleep last week", "do I sleep on average"] {
                    assertAsked("\(ask) \(night)\(w)")
                }
            }
            for ask in ["do I", "can I", "should I", "how can I", "what can I do to", "how much sleep do I"] {
                for what in ["a good night", "better nights", "more sleep", "enough rest", "time in bed", "a look at my sleep",
                             "some tips to sleep better", "to get more sleep"] {
                    assertAsked("\(ask) have \(what)\(w)")
                }
            }
        }
    }

    /// Ask answers only questions about sleep, so plain words about something else never reach the model (#183).
    func testAQuestionThatDoesNotMentionSleepGetsNoSuggestion() {
        for q in ["Tell me about my week", "How can I have a better day?", "Was last week a good week?", "How was my day?",
                  "What did I do last night?", "Is this a good day for a workout?", "Are my rest days good?",
                  "What should I do for the rest of my day?", "How was the rest of my week?",
                  "What was I up to last night?", "Can you show me what I got up to last night?"] {
            XCTAssertFalse(AskQuestions.needsModel(q, tapped: nil), q)
        }
        for q in ["Was last night a good night?", "Are my rest days better nights?", "Help me get better rest",
                  "Did I get enough sleep last night?", "Why do I wake up tired?",
                  "How many hours did I get last night?", "Was last night good?", "How were my last nights?",
                  "Did I get enough rest?", "How good was last night?",
                  "How was last night compared with my usual?", "Can you tell me about last night?",
                  "What was last night like?", "How did last night go?",
                  "How does last night look compared with my usual?", "How many hours did I have last night?",
                  "Did I get my usual hours last night after work?", "How many hours did I get last night before work?",
                  "Was I up late last night?", "Tell me how last night was",
                  "What time was I up last night?", "Was I up before my usual time last night?",
                  "How many hours did I get last night before I went to work?", "How was last night after watching TV?",
                  "What was last night like on my trip?", "Was last night better than my average at home?"] {
            XCTAssertTrue(AskQuestions.mayGetSuggestion(q), q)
        }
    }

    /// The model gets at most `AskModelUse.promptLimit` characters, so a longer question, whose word about sleep
    /// could be in the part it never sees, is not sent at all (Codex).
    func testAQuestionLongerThanTheModelGetsIsNotSent() {
        let end = "how was my sleep"
        let fits = String(repeating: "and ", count: (AskModelUse.promptLimit - end.count) / 4) + end
        XCTAssertLessThanOrEqual(fits.count, AskModelUse.promptLimit)
        XCTAssertTrue(AskQuestions.needsModel(fits, tapped: nil))
        XCTAssertFalse(AskQuestions.needsModel("and and " + fits, tapped: nil))
    }

    /// The screenshots' made-up suggestion belongs to a question that could really get it.
    func testTheSampleQuestionCouldGetItsSuggestion() {
        XCTAssertEqual(AskQuestions.outcome(for: AskQuestions.sampleOffTheList, tapped: nil,
                                            model: .query(.tag(.lateCaffeine))),
                       .notOnList(suggestion: .tag(.lateCaffeine)))
    }
}
