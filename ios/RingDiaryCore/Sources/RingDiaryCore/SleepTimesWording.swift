/// The words around corrected sleep times (Today > Last night).
public enum SleepTimesWording {
    public static let title = "Correct the sleep times"
    /// The sheet's own title, short enough for the largest text between Cancel and Save.
    public static let sheetTitle = "Sleep times"
    public static let fellAsleep = "Fell asleep"
    public static let wokeUp = "Woke up"
    public static let footer = "For a night the ring began while you were still awake, or ended after you got up. Scores and "
        + "averages use the times you save. What the ring recorded is kept, and you can go back to it. "
        + "If Raavu sends sleep to Apple Health, a night of the last 30 days that Raavu sent usually changes there too, "
        + "the next time Raavu sends."
    public static let tooShort = "At least 1 hour, with some sleep in it, has to be left between the two times."
    /// Under the times while what is left is shorter than the averages take.
    public static let shortNight = "Under 3 hours, the length of a night is left out of averages and of the report for your "
        + "doctor. Ask and the morning note's averages skip the night. Its scores and overnight readings still count elsewhere."
    /// A night in one piece, or a short one: the only times on offer are the ring's.
    public static let nothingToChoose = "There is no other time to choose for this night. The times on offer are where a "
        + "sleep stage begins or ends, with at least 1 hour left."
    public static let earlierLost = "Sleep times you corrected earlier can't be read by this version of the app, so the ring's "
        + "own times count again. What you saved is kept on this iPhone, and new times start a new list."
    public static let useRings = "Use the ring's times"
    public static let notNow = "The times can't be changed right now. If a sync is running, try again when it has ended."
    public static let notSaved = "The times couldn't be saved, so nothing changed."

    /// Under a corrected night; the times as shown.
    public static func corrected(from: String, to: String) -> String {
        "You corrected these times. The ring recorded \(from) to \(to)."
    }
}
