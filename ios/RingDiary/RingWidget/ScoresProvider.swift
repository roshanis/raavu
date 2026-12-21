import Foundation
import RingDiaryCore
import WidgetKit

/// One timeline entry: what the face shows from `date` on. A nil `state` is the placeholder.
struct ScoresEntry: TimelineEntry {
    let date: Date
    let state: WidgetState?
    let expiry: WidgetExpiry?

    init(date: Date, state: WidgetState?, expiry: WidgetExpiry?) {
        self.date = date
        self.state = state
        self.expiry = expiry
    }

    init(_ moment: WidgetMoment) {
        self.init(date: moment.date, state: moment.state, expiry: moment.expiry)
    }
}

/// The widget's timeline, from the app's keychain entry (`widget.json`) only. The entry is read once per
/// timeline; every entry's state is worked out by `WidgetDisplay` in RingDiaryCore, so the widget and the app
/// never disagree on whether last night is in.
struct ScoresProvider: TimelineProvider {
    /// Empty tracks and no numbers: what WidgetKit shows before the widget has its data, and on a locked phone,
    /// where the widget gets no time to run (its Data Protection is Complete).
    func placeholder(in context: Context) -> ScoresEntry {
        ScoresEntry(date: Date(), state: nil, expiry: nil)
    }

    /// The gallery preview shows the made-up example, headed "Example", and never reads the entry. Otherwise
    /// the state now, or the placeholder while the keychain refuses the read.
    func getSnapshot(in context: Context, completion: @escaping (ScoresEntry) -> Void) {
        ClockText.followPhone()
        let now = Date()
        if context.isPreview {
            completion(ScoresEntry(WidgetDisplay.previewMoment(now: now, calendar: .current)))
        } else {
            let read = Self.readSnapshot()
            completion(read.locked || WidgetMoment.placeholder(for: read.snapshot) ? placeholder(in: context)
                       : ScoresEntry(WidgetDisplay.moment(read.snapshot, at: now, calendar: .current)))
        }
    }

    /// One entry at each time the state can change (midnight, the wake time, the expiry days), up to 26 hours
    /// ahead, then a new timeline. The app asks for one sooner whenever it writes the entry. While the keychain
    /// refuses the read (the phone not unlocked since it restarted), only the placeholder, and a new try in 15
    /// minutes.
    func getTimeline(in context: Context, completion: @escaping (Timeline<ScoresEntry>) -> Void) {
        ClockText.followPhone()
        let now = Date()
        let read = Self.readSnapshot()
        // Privacy mode in the app: the placeholder, until the app writes the entry again (P2).
        guard !read.locked, !WidgetMoment.placeholder(for: read.snapshot) else {
            completion(Timeline(entries: [placeholder(in: context)],
                                policy: read.locked ? .after(now.addingTimeInterval(WidgetShare.lockedRetry)) : .never))
            return
        }
        let moments = WidgetDisplay.moments(read.snapshot, now: now, calendar: .current)
        completion(Timeline(entries: moments.map { ScoresEntry($0) }, policy: .atEnd))
    }

    /// The app's keychain entry, decoded. `locked` when the keychain refuses the read because the phone has
    /// not been unlocked since it restarted (then the placeholder, no numbers). A nil snapshot when there is no
    /// entry, the build cannot reach it (an unsigned build), or it does not decode (then the widget asks to
    /// open the app). Nothing is written or deleted.
    static func readSnapshot() -> (snapshot: WidgetSnapshot?, locked: Bool) {
        let read = WidgetKeychain.read()
        switch WidgetShare.readOutcome(status: read.status) {
        case .locked: return (nil, true)
        case .absent: return (nil, false)
        case .found: return (read.data.flatMap { try? WidgetSnapshot.decode($0) }, false)
        }
    }
}
