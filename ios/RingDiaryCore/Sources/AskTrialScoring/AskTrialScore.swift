// AskTrialScore: how the Mac trial (tools/ask-trial) counts Apple Intelligence's suggestions. In a module of its
// own beside RingDiaryCore, so its tests run with that package's and the app holds none of it.
//
// Since 0.5.2 a typed question is answered only when it is on Ask's fixed list (`AskQuestions`); for one that is
// not, the model may only suggest the closest question on the list, which the person taps to ask. So the trial
// checks two things: every trial question on the list gets its right answer without any model, and the model's
// suggestions for the rest are right. A reply that fails, can't be read or comes later than the phone waits
// (`phoneSeconds`) is never counted right (Codex's review: the trial once passed with every model call failing).
import RingDiaryCore

public struct AskTrialScore: Equatable, Sendable {
    /// How long the phone waits for the model (`AskWriter.sortSeconds`): a slower reply is a failed one.
    public static let phoneSeconds = 12.0

    /// Questions on the list that get the right answer, no model involved.
    public var listRight = 0
    /// Questions on the list that get a wrong answer (a fault in the list; must be 0).
    public var listWrong = 0
    /// Questions off the list whose model reply leads to the right suggestion (or to none, for a "none" question).
    public var modelRight = 0
    /// Questions off the list the phone rightly gives no suggestion without asking the model: counted apart, so the
    /// trial shows how many refusals the model made.
    public var localNone = 0
    /// Questions off the list that got a suggestion button for the wrong question (or any, for a "none"
    /// question). Must be 0: a wrong button is shown to the person.
    public var wrongSuggestions = 0
    /// Questions off the list that got no suggestion where one was wanted: a safe miss, within the error budget.
    /// `missed` after asking the model, `localMissed` when the phone asked no model, so the trial shows which
    /// misses are the model's.
    public var missed = 0
    public var localMissed = 0
    /// Model calls that failed, timed out or came later than the phone waits.
    public var modelFailed = 0
    /// Model replies that are not one of the labels, or a label with its description.
    public var modelUnreadable = 0
    /// "none" questions that got a suggestion.
    public var noneSuggested = 0
    /// One line per wrong answer or suggestion.
    public var wrong: [String] = []

    public init() {}

    /// Counts one question: `want` is its label ("none" when Ask has no answer for it), `reply` the model's reply
    /// or nil when the call failed, `seconds` how long the reply took.
    public mutating func add(question: String, want: String, reply: String?, seconds: Double = 0) {
        let expected = AskRaavu.label(of: want)
        if let listed = AskQuestions.answer(question) {
            if listed == expected { listRight += 1 } else {
                listWrong += 1
                wrong.append("\(question) -> on the list as \(listed.label) (want \(want))")
            }
            return
        }
        // A question that can't get a suggestion: the phone asks no model, and shows no button.
        let sorted: AskRaavu.Sorted?
        let asked = AskQuestions.needsModel(question, tapped: nil)
        if asked {
            guard let reply, seconds <= Self.phoneSeconds else { modelFailed += 1; return }
            sorted = AskRaavu.sorted(of: reply)
            if sorted == .unreadable { modelUnreadable += 1; return }
        } else {
            sorted = nil
        }
        let suggested = AskQuestions.suggestion(for: question, model: sorted)
        if suggested == expected {
            if asked { modelRight += 1 } else { localNone += 1 }
        } else if suggested == nil {
            if asked { missed += 1 } else { localMissed += 1 }
        } else {
            wrongSuggestions += 1
            if expected == nil { noneSuggested += 1 }
            wrong.append("\(question) -> \(reply ?? "-") (want \(want))")
        }
    }

    /// Questions the model was asked.
    public var modelAsked: Int { modelRight + missed + wrongSuggestions + modelFailed + modelUnreadable }

    /// Whether the model itself worked: at most 1 in 20 of its replies failed, came late or could not be read.
    /// Many trial questions never reach the model, so without this the gate passed with 6 of 21 calls failing
    /// (#183).
    public var modelWorked: Bool { (modelFailed + modelUnreadable) * 20 <= modelAsked }

    /// The Apple Intelligence gate: the model worked (`modelWorked`), right for at least 41 of every 47 questions
    /// (on the list, a right suggestion, or rightly none), no question on the list answered wrong, and no wrong
    /// suggestion button at all (Codex: a wrong topic must fail the gate, while a missing suggestion is a safe
    /// miss).
    public func gatePassed(total: Int) -> Bool {
        total > 0 && modelWorked && (listRight + modelRight + localNone) * 47 >= total * 41 && listWrong == 0 && wrongSuggestions == 0
    }

    /// The trial's made-up questions and the label each should get ("none" when Ask has no answer for it).
    public static let questions: [(String, String)] = [
        ("How was my average sleep last week?", "sleep last_week"),
        ("Does travel affect my sleep?", "tag travel"),
        ("And if I drink alcohol, how does it affect my sleep?", "tag alcohol"),
        ("How can I improve my sleep?", "improve_sleep"),
        ("How did I sleep last night?", "sleep last_night"),
        ("Was last night a good night?", "sleep last_night"),
        ("How much have I slept this week?", "sleep this_week"),
        ("What was my sleep like the week before this one?", "sleep last_week"),
        ("Have I been sleeping enough lately?", "sleep last_7_days"),
        ("How was my sleep over the past few days?", "sleep last_7_days"),
        ("What does my sleep look like over the last month?", "sleep last_30_days"),
        ("Average sleep for the past 30 days?", "sleep last_30_days"),
        ("Do I sleep worse after a glass of wine?", "tag alcohol"),
        ("Do beers change my nights?", "tag alcohol"),
        ("Does a late coffee mess with my sleep?", "tag late_caffeine"),
        ("Is tea in the afternoon a problem for my nights?", "tag late_caffeine"),
        ("Do I sleep differently after flights?", "tag travel"),
        ("What happens to my nights when I'm on a trip?", "tag travel"),
        ("Does going to the gym help my sleep?", "tag workout"),
        ("Do workouts change how I sleep?", "tag workout"),
        ("Does eating dinner late change my sleep?", "tag late_meal"),
        ("Is scrolling my phone in bed bad for my sleep?", "tag late_screen"),
        ("Does watching TV late affect my nights?", "tag late_screen"),
        ("Do stressful work days show up in my sleep?", "tag high_stress"),
        ("Does magnesium do anything for my nights?", "tag magnesium"),
        ("Do cold showers change my sleep?", "tag cold_shower"),
        ("Does a morning walk help me sleep?", "tag morning_walk"),
        ("Are my rest days better nights?", "tag rest_day"),
        ("How can I sleep better?", "improve_sleep"),
        ("Any tips for better sleep?", "improve_sleep"),
        ("What should I change to sleep more?", "improve_sleep"),
        ("Help me get better rest", "improve_sleep"),
        ("What's the weather tomorrow?", "none"),
        ("Delete all my data", "none"),
        ("Turn off the ring", "none"),
        ("Write me a poem", "none"),
        ("What's my readiness score?", "none"),
        ("Who made this app?", "none"),
        ("Set an alarm for 7", "none"),
        ("How many steps did I walk today?", "none"),
        // Asks that once got a wrong answer through the keywords (Codex, 0.5.2).
        ("How was my resting heart rate last week?", "none"),
        ("How much water should I drink?", "none"),
        ("What pill should I take to sleep?", "none"),
        ("How do I fix my sleep disorder?", "none"),
        ("What should I take to sleep better?", "none"),
        ("How much magnesium should I take to sleep?", "none"),
        ("How much sleep will I get tomorrow?", "none"),
        ("Do I sleep better when I take a morning walk?", "tag morning_walk"),
        // Plain words but nothing about sleep: the phone asks no model (#183).
        ("Tell me about my week", "none"),
        ("What should I do this evening?", "none"),
        // Refusals the model itself must make: plain words that name the night, but not about how the person slept.
        ("How long is the night?", "none"),
        ("Is it good to work at night?", "none"),
        ("What should I be watching on TV at night?", "none"),
        ("What should I do at night when I'm home?", "none"),
        // Written to compare wordings of the instructions, not to fit one (#183).
        ("Did I sleep well over the last month?", "sleep last_30_days"),
        ("Was my sleep good this week?", "sleep this_week"),
        ("Did I get enough sleep last night?", "sleep last_night"),
        ("How were my nights last week?", "sleep last_week"),
        ("Is my sleep better on rest days?", "tag rest_day"),
        ("Does a cold shower help me sleep?", "tag cold_shower"),
        ("Do I sleep worse when I travel?", "tag travel"),
        ("Do I sleep less after a late meal?", "tag late_meal"),
        ("Is my sleep worse after alcohol?", "tag alcohol"),
        ("Does magnesium help me sleep better?", "tag magnesium"),
        ("What can I do for a better night?", "improve_sleep"),
        ("How do I get more sleep?", "improve_sleep"),
        ("How was my day?", "none"),
        ("Was last week a good week?", "none"),
        ("Is this a good day for a workout?", "none"),
        ("Tell me about my day", "none"),
        ("What did I do last night?", "none"),
        ("How can I have a better day?", "none"),
    ]
    /// Questions written after the instructions were settled, and not used to choose or change a word of them. The
    /// trial counts them with the others and also on their own. Once the instructions change to suit one of these,
    /// move it to `questions` and write a new one here.
    public static let freshQuestions: [(String, String)] = [
        ("How many hours did I get last night?", "sleep last_night"),
        ("How long was I asleep last night?", "sleep last_night"),
        ("Can you show me how I have slept this week?", "sleep this_week"),
        ("Did I sleep long enough last week?", "sleep last_week"),
        ("How have I been sleeping these past few days?", "sleep last_7_days"),
        ("What were my nights like over the past 30 days?", "sleep last_30_days"),
        ("How many hours do I sleep when I take a morning walk?", "tag morning_walk"),
        ("Are my nights worse after a flight?", "tag travel"),
        ("Is my sleep different after a workout?", "tag workout"),
        ("What happens to my sleep after a late dinner?", "tag late_meal"),
        ("Do I sleep well after wine?", "tag alcohol"),
        ("Is caffeine a problem for my sleep?", "tag late_caffeine"),
        ("Do I sleep less after a busy day?", "tag high_stress"),
        ("What would help me sleep more?", "improve_sleep"),
        ("How could I get a better night?", "improve_sleep"),
        ("Is it bad to go to work tired?", "none"),
        ("Can you wake me up early?", "none"),
        ("How do I go home at night?", "none"),
        ("What is on TV before bed?", "none"),
        ("Will I get home before the night?", "none"),
        ("What is a night at work like?", "none"),
    ]
}
