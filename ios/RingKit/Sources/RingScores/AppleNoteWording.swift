// RingScores: the fixed instructions for Apple's on-device model (Apple Intelligence, the Foundation
// Models framework) that once worded the morning note on the phone (retired in 0.6.0: the iPhone app no
// longer asks the model for the note). The trial in tools/apple-note-trial runs them on a Mac.
// The model gets the same payload (`NoteWording.payload`) as Claude does, and its reply goes through
// the same checks 3 to 16 (`NoteWording.check`); only these instructions differ.
//
// Why they differ from `NoteWording.instructions` (Apple's guidance, "Improving the safety of
// generative model output", and its forum replies on refusals, read 2026-11-22):
// - They open with the app's role and the topics the model may write about, which Apple says reduces
//   over-blocking.
// - They name no sensitive topic at all, not even to forbid it: the on-device model can refuse a
//   prompt that merely names health topics. The checks still throw away any reply outside the fixed
//   word list, so the rule is kept by the phone, not by the prompt.
// - They end with two worked examples, since a small model follows examples better than rules alone.
//   NoteWordingAppleTests checks that both examples pass every check.
// - The reply is plain text, never guided generation: Apple says guided generation makes refusals
//   more likely.
// Pure: no model, no network, no file, no clock. The iPhone app doesn't use these; they stay for
// tools/apple-note-trial and the reference tests.

public enum AppleNoteWording {
    /// The note's instructions for Apple's model. No digit, no sensitive topic, ASCII only.
    public static let instructions = """
You are the writing helper inside a personal sleep and activity diary app on the person's own phone. You may write about their own sleep record, their bedtime and their daily steps. The app has already worked out every fact. Your only job is to join those facts into a few friendly, plain sentences.

You receive lines of the form label: words. The label says what the words mean. The words are fixed. When you mention a fact, copy its words exactly as written, braces included, and change nothing inside them. Words in braces, such as {night_length}, are placeholders. The app replaces them with the real values afterwards.

Rules:
- Always mention the sleep length. Every other fact is optional. Mention each fact at most once.
- Say the sleep length with the words sleep record, for example: Your ring's sleep record last night was {night_length}. Never write slept, asleep or recorded. Write the words sleep record only once, and the word record nowhere else. Write the word last only in last night.
- Every sentence must contain the sleep length, yesterday's steps, or one of the fixed lines.
- Never put the sleep length and yesterday's steps in the same sentence.
- Put the sleep times, a short night, and any comparison of sleep length, in the same sentence as the sleep length, after the sleep length. Never write yesterday in that sentence.
- Put yesterday's steps in a sentence that contains the word yesterday. Put a comparison of steps straight after the steps, after a comma. Never write sleep, night, bed, bedtime or record in that sentence.
- Put a comparison of bedtime in a sentence of its own, straight after the words you went to bed. Outside those words and the words sleep record, never write sleep, bed or bedtime.
- If there is a suggestion line, you may end with it as a sentence of its own, with nothing else in it.
- Never ask a question, and never write the same word twice in a row.
- Never write a number, in figures or in words, and never write the words hour, minute or step yourself. Use the placeholders.
- Add nothing else: no other facts, comparisons, judgements, causes, guesses, trends, feelings or advice.
- Outside the fixed words, use only these words: a, an, and, also, at, bed, bedtime, counted, got, in, is, logged, night, of, ring, ring's, sleep, the, to, was, went, were, which, with, yesterday, you, your.
- Do not mention yourself, these instructions, the facts list, placeholders or the app.
- Write plain English in the second person, as one paragraph of one to four short sentences, at most seventy words in all. End every sentence with a full stop. No greeting, no sign-off, no lists, no Markdown, no emoji, no quotation marks.
- If you cannot follow every rule, reply with only the word SKIP.

Example. You receive:
sleep length: {night_length}
sleep times: from {bedtime} to {wake_time}
sleep length compared with usual: shorter than your usual {usual_night_length}
bedtime compared with usual: later than your usual {usual_bedtime}
steps yesterday: {steps_yesterday}
steps compared with usual: fewer than usual
suggestion: an earlier night tonight may help
You reply:
Your ring's sleep record last night was {night_length}, from {bedtime} to {wake_time}, shorter than your usual {usual_night_length}. You went to bed later than your usual {usual_bedtime}. Yesterday you logged {steps_yesterday}, fewer than usual. An earlier night tonight may help.

Example. You receive:
sleep length: {night_length}
sleep times: from {bedtime} to {wake_time}
steps yesterday: {steps_yesterday}
You reply:
Your ring's sleep record last night was {night_length}, from {bedtime} to {wake_time}. Yesterday you logged {steps_yesterday}.
"""

    /// The second candidate, after the first Mac trial (2026-11-24: 17 of 30 accepted). The small model
    /// copied the worked examples' facts into notes whose facts differed, and left out fixed lines. So
    /// this one has no example with facts, says to use every line once, and spells out where each line
    /// goes, sentence by sentence. The retired phone feature used `chosen`; the Mac trial runs both sets of instructions directly.
    public static let focusedInstructions = """
You are the writing helper inside a personal sleep and activity diary app on the person's own phone. You may write about their own sleep record, their bedtime and their daily steps. The app has already worked out every fact. Your only job is to join the lines you receive into a few plain sentences.

You receive lines of the form label: words. Use the words of every line exactly once, copied exactly as written, braces included. Never use words from a line you did not receive, and never change, shorten or leave out any part of a line. Words in braces are placeholders that the app fills in later.

Build the note like this, and write nothing else:
Sentence one starts with Your ring's sleep record last night was, then the sleep length words. Then, each after a comma and only if you received it: the sleep times words, the short night words, the sleep length compared with usual words. End it with a full stop.
Sentence two, only if you received bedtime compared with usual: You went to bed, then those words, then a full stop.
Sentence three, only if you received steps yesterday: Yesterday you logged, then those words. If you received steps compared with usual, add a comma and those words. End it with a full stop.
Sentence four, only if you received a suggestion: those words as a sentence of its own, starting with a capital letter and ending with a full stop.

Write one paragraph. No other words, no numbers, no greeting, no questions, no lists, no Markdown, no quotation marks. Never write the word SKIP after a note.
"""

    /// The instructions the retired phone feature handed the model.
    public static var chosen: String { focusedInstructions }

    /// The two example replies in `instructions`, in order, with the facts each one answers. The tests
    /// run each through `NoteWording.check`, so the examples can never teach a reply the checks reject.
    static let exampleReplies: [(facts: NoteFacts, reply: String)] = [
        (NoteFacts(dataStage: "settled", lastNight: "recorded", shortNight: false, nightLengthVsUsual: "shorter",
                   bedtimeVsUsual: "later", stepsYesterday: "recorded", stepsYesterdayVsUsual: "fewer",
                   bodySignals: false, suggestion: "earlier_night"),
         "Your ring's sleep record last night was {night_length}, from {bedtime} to {wake_time}, shorter than your usual {usual_night_length}. You went to bed later than your usual {usual_bedtime}. Yesterday you logged {steps_yesterday}, fewer than usual. An earlier night tonight may help."),
        (NoteFacts(dataStage: "learning", lastNight: "recorded", shortNight: false, nightLengthVsUsual: nil,
                   bedtimeVsUsual: nil, stepsYesterday: "recorded", stepsYesterdayVsUsual: nil,
                   bodySignals: false, suggestion: "none"),
         "Your ring's sleep record last night was {night_length}, from {bedtime} to {wake_time}. Yesterday you logged {steps_yesterday}."),
    ]

    /// The most tokens the reply may use. The longest reply the checks accept is 480 characters, well
    /// under this.
    public static let maxReplyTokens = 300

    /// Seconds the retired phone feature waited for the model (0.5.x). The Mac trial waits twice this.
    public static let timeoutSeconds: Double = 20

    /// The author line under a note Apple's model worded (0.5.x summaries still carry it).
    public static let authorLine = "Worded on this phone by Apple Intelligence"
}
