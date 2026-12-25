/// The words around corrected sleep times (Today > Last night).
public enum SleepTimesWording {
    public static let title = "Correct the sleep times"
    /// The sheet's own title, short enough for the largest text between Cancel and Save.
    public static let sheetTitle = "Sleep times"
    public static let fellAsleep = "Fell asleep"
    public static let wokeUp = "Woke up"
    public static let footer = "For a night the ring began while you were still awake, or ended after you got up. Scores and "
        + "averages use the times you save. What the ring recorded is kept, and you can go back to it. "
        + "If Raavu sends sleep to Apple Health, the night there changes with the next export."
    public static let tooShort = "At least 1 hour has to be left between the two times."
    public static let useRings = "Use the ring's times"
    public static let notNow = "The times can't be changed right now. If a sync is running, try again when it has ended."
    public static let notSaved = "The times couldn't be saved, so nothing changed."

    /// Under a corrected night; the times as shown.
    public static func corrected(from: String, to: String) -> String {
        "You corrected these times. The ring recorded \(from) to \(to)."
    }
}
