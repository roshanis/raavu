import Foundation

// What the home screen widget's faces and the app's hooks decide, kept apart from SwiftUI and WidgetKit so it
// is tested on Linux: one timeline entry's content, what a face draws for a state, whether the app writes the
// file again, the day a tap opens, and the made-up samples of the in-app gallery. Foundation only. The rules
// of the states themselves are in Widget.swift.

/// One timeline entry's content: the time it is drawn from, the state then and the expiry line then.
public struct WidgetMoment: Equatable, Sendable {
    public let date: Date
    public let state: WidgetState
    public let expiry: WidgetExpiry?

    /// Whether the widget draws its placeholder (empty tracks, no numbers) for `snapshot`: while Privacy mode
    /// is on in the app (promise P2).
    public static func placeholder(for snapshot: WidgetSnapshot?) -> Bool { snapshot?.readingsHidden == true }

    public init(date: Date, state: WidgetState, expiry: WidgetExpiry?) {
        self.date = date
        self.state = state
        self.expiry = expiry
    }
}

extension WidgetDisplay {
    /// The state and the expiry line of `s` at `t`.
    public static func moment(_ s: WidgetSnapshot?, at t: Date, calendar: Calendar) -> WidgetMoment {
        WidgetMoment(date: t, state: state(s, at: t, calendar: calendar), expiry: expiry(s, at: t, calendar: calendar))
    }

    /// The timeline: one moment for each of `entryDates`, in their order, the first at `now`.
    public static func moments(_ s: WidgetSnapshot?, now: Date, calendar: Calendar) -> [WidgetMoment] {
        entryDates(s, now: now, calendar: calendar).map { moment(s, at: $0, calendar: calendar) }
    }

    /// The gallery preview at `now`: `previewState`, the made-up scores headed "Example", and no expiry line.
    /// It never comes from the file.
    public static func previewMoment(now: Date, calendar: Calendar) -> WidgetMoment {
        WidgetMoment(date: now, state: previewState(now: now, calendar: calendar), expiry: nil)
    }

    /// The SF Symbol over a state without scores, as the app's empty states use them: "moon.zzz" for the two
    /// night states, "clock" for a phone that has not synced for days, "circle.circle" for no ring and for a
    /// widget that has nothing to read. Nil for scores, which draw their rings instead.
    public static func symbol(_ state: WidgetState) -> String? {
        switch state {
        case .scores: return nil
        case .waitingForMorning, .notInYet: return "moon.zzz"
        case .stale: return "clock"
        case .noRing, .openApp: return "circle.circle"
        }
    }

    /// How much of its ring a score fills, 0 to 1 (a score is 0 to 100; anything outside is clamped). Nil for
    /// a missing score: the face draws only the track.
    public static func fraction(_ score: Int?) -> Double? {
        score.map { Double(max(0, min($0, 100))) / 100 }
    }

    /// The band that puts the attention symbol before the band word, as on Today: fair or low. Nil for a good
    /// band, a missing score, and Readiness while it calibrates (its band word is then "Calibrating").
    public static func attentionBand(_ score: Int?, calibrating: Bool) -> Wording.Band? {
        guard !(calibrating && score != nil) else { return nil }
        let band = Wording.band(score)
        return band == .fair || band == .low ? band : nil
    }

    /// The day a tap on the widget opens Today on: the day of the scores it shows (yesterday's before the
    /// wake time). Nil for the gallery preview, any state without scores and the placeholder (nil state):
    /// then Today opens on today.
    public static func tapDay(_ state: WidgetState?) -> String? {
        guard case .scores(let scores)? = state else { return nil }
        return scores.day
    }
}

extension WidgetWording {
    /// One score as a line of text, for the small and medium sizes at the largest text sizes: "Readiness 86",
    /// "Sleep –" for a missing score.
    public static func scoreRow(_ name: String, _ score: Int?) -> String {
        name + " " + number(score)
    }

    /// What VoiceOver says for the placeholder, drawn before the widget has its data, and on a locked phone:
    /// the app's name only, no numbers.
    public static let spokenPlaceholder = appName + "."
}

extension WidgetSnapshot {
    /// Whether the app writes this snapshot over `old` (the entry this install last wrote, nil when there is
    /// none or it does not decode): only when something but `writtenAt` changed. A clock change or
    /// recovery from a failed hide can still require a reload without writing.
    public func differs(from old: WidgetSnapshot?) -> Bool {
        guard let old else { return true }
        return !sameContent(as: old)
    }
}

extension DayNavigation {
    /// The day to choose after a tap on the widget asked for `day` (nil: today): that day while the list
    /// holds it, otherwise the newest.
    public static func opened(_ day: String?, today: String, in days: [String]) -> String? {
        selection(day ?? today, in: days)
    }

    /// The day to ask for when the day list is read again: a day a tap on the widget asked for before the
    /// list was read (`pending`) first, then the chosen day while today is still the same day; otherwise nil,
    /// and the newest day is chosen.
    public static func kept(pending: String?, selected: String?, shownToday: String?, freshToday: String) -> String? {
        pending ?? (shownToday == freshToday ? selected : nil)
    }
}

/// The day a tap on the home screen widget asked for, kept until the next read of the day list. The app
/// reads the list again as it becomes active, and after midnight that read finds a new today: without the
/// request it would move a "Yesterday" tap on to today. A day the person picks themselves drops it, so a
/// request left over (when that read failed) can never move their own choice later.
public struct WidgetDayRequest: Equatable, Sendable {
    /// The day asked for and not yet used by a read of the list; nil when there is none.
    public private(set) var pending: String?

    public init() {}

    /// A tap on the widget asked for `day` (nil: today, nothing to keep). Returns the day to choose at once
    /// while the list is read (`today`, `days`); before the first read (a tap that launched the app), nil.
    public mutating func tapped(_ day: String?, today: String?, in days: [String]) -> String? {
        pending = day
        guard let today else { return nil }
        return DayNavigation.opened(day, today: today, in: days)
    }

    /// The person picked a day themselves (the day arrows, a swipe, the date picker).
    public mutating func picked() {
        pending = nil
    }

    /// The list was read again (`freshToday`, `freshDays`): the day to choose. The request is used once.
    public mutating func reread(selected: String?, shownToday: String?, freshToday: String,
                                in freshDays: [String]) -> String? {
        let keep = DayNavigation.kept(pending: pending, selected: selected, shownToday: shownToday,
                                      freshToday: freshToday)
        pending = nil
        return DayNavigation.selection(keep, in: freshDays)
    }
}

/// The made-up samples the app's widget gallery draws for screenshots (debug Simulator builds only): every
/// state of the widget, from `WidgetSnapshot.example` and variations of it, each worked out by the widget's
/// own rules. Never the phone's data.
public enum WidgetSamples {
    /// The small and medium home screen faces, or the three Lock Screen faces side by side (`lockScreen`).
    public enum Size: Equatable, Sendable { case small, medium, lockScreen }

    /// A page of the gallery: one size, and the index of the page from 0.
    public struct Page: Equatable, Sendable {
        public let size: Size
        public let index: Int

        public init(size: Size, index: Int) {
            self.size = size
            self.index = index
        }
    }

    public struct Sample: Equatable, Sendable {
        /// The caption over the face in the gallery.
        public let title: String
        /// What the face shows; nil for the placeholder (a locked phone: empty rings, no numbers).
        public let moment: WidgetMoment?
    }

    /// How many samples one screen holds: 3 rows of 2 small faces, 4 medium ones, or 4 rows of the three Lock
    /// Screen faces.
    public static func perPage(_ size: Size) -> Int {
        switch size {
        case .small: return 6
        case .medium: return 4
        case .lockScreen: return 4
        }
    }

    /// Every sample, worked out on the day of `now` in `calendar`: the scores in the morning at 08:15, the
    /// yesterday and waiting states at 06:00. The time of day of `now` does not matter.
    public static func all(now: Date, calendar: Calendar) -> [Sample] {
        let start = calendar.startOfDay(for: now)
        func at(_ days: Int, _ hour: Int, _ minute: Int) -> Date {
            let day = calendar.date(byAdding: .day, value: days, to: start) ?? start
            return calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day) ?? day
        }
        let morning = at(0, 8, 15)
        let early = at(0, 6, 0)
        // Written this morning after the full pull, and the same written yesterday or three days ago.
        let calibrating = WidgetSnapshot.example(now: morning, calendar: calendar)
        var settled = calibrating
        settled.days = settled.days.map { settledDay($0) }
        var noSleep = settled
        noSleep.nightEnd = nil
        if let last = noSleep.days.indices.last {
            noSleep.days[last].sleep = nil
            noSleep.days[last].night = false
        }
        var yesterday = WidgetSnapshot.example(now: at(-1, 12, 0), calendar: calendar)
        yesterday.days = yesterday.days.map { settledDay($0) }
        var waiting = yesterday
        waiting.days = waiting.days.map { day in
            var day = day
            day.readiness = nil
            day.sleep = nil
            return day
        }
        var stale = WidgetSnapshot.example(now: at(-3, 12, 0), calendar: calendar)
        stale.appExpires = calibrating.appExpires   // five days on, so no expiry line joins it
        var noRing = settled
        noRing.ringChosen = false
        func expiring(_ date: Date) -> WidgetSnapshot {
            var s = settled
            s.appExpires = WidgetDays.wholeSeconds(date)
            return s
        }
        func sample(_ title: String, _ s: WidgetSnapshot?, _ t: Date) -> Sample {
            Sample(title: title, moment: WidgetDisplay.moment(s, at: t, calendar: calendar))
        }
        return [
            Sample(title: "Gallery preview", moment: WidgetDisplay.previewMoment(now: morning, calendar: calendar)),
            sample("Today, calibrating", calibrating, morning),
            sample("Today", settled, morning),
            sample("Today, no sleep recorded", noSleep, morning),
            sample("Yesterday, before the wake-up time", yesterday, early),
            sample("Before the wake-up time, no scores yet", waiting, early),
            sample("Last night not in yet", yesterday, morning),
            sample("Not synced for days", stale, morning),
            sample("No ring chosen", noRing, morning),
            sample("Nothing to read yet", nil, morning),
            Sample(title: "Locked phone", moment: nil),
            sample("Two days before the app stops opening", expiring(at(2, 19, 5)), morning),
            sample("The day before the app stops opening", expiring(at(1, 19, 5)), morning),
            sample("After the app stopped opening", expiring(at(0, 7, 0)), morning),
        ]
    }

    /// A day of the example with Readiness no longer calibrating.
    private static func settledDay(_ day: WidgetSnapshot.Day) -> WidgetSnapshot.Day {
        var day = day
        day.calibrating = false
        day.calibrationNights = nil
        return day
    }

    /// The pages of one size, in order.
    public static func pages(_ size: Size) -> [Page] {
        let count = all(now: Date(timeIntervalSince1970: 0), calendar: Calendar(identifier: .gregorian)).count
        let pages = (count + perPage(size) - 1) / perPage(size)
        return (0..<pages).map { Page(size: size, index: $0) }
    }

    /// The samples on `page`, in order; empty for a page past the last.
    public static func samples(on page: Page, now: Date, calendar: Calendar) -> [Sample] {
        let every = all(now: now, calendar: calendar)
        let first = page.index * perPage(page.size)
        guard page.index >= 0, first < every.count else { return [] }
        return Array(every[first..<min(first + perPage(page.size), every.count)])
    }

    /// The gallery page a sample-mode screen name asks for (`RING_DIARY_DEMO_SCREEN`): "widget" or
    /// "widget-1" is the first page of small faces, "widget-2" the second; "widget-medium" or
    /// "widget-medium-1" the first of medium faces; "widget-lock" or "widget-lock-1" the first of the Lock
    /// Screen faces. Nil for any other name ("widget-file" among them) and for a page past the last.
    public static func page(screen: String) -> Page? {
        let size: Size
        var rest: Substring
        if screen.hasPrefix("widget-lock") {
            size = .lockScreen
            rest = screen.dropFirst("widget-lock".count)
        } else if screen.hasPrefix("widget-medium") {
            size = .medium
            rest = screen.dropFirst("widget-medium".count)
        } else if screen.hasPrefix("widget") {
            size = .small
            rest = screen.dropFirst("widget".count)
        } else {
            return nil
        }
        var number = 1
        if !rest.isEmpty {
            guard rest.first == "-" else { return nil }
            rest = rest.dropFirst()
            guard !rest.isEmpty, rest.allSatisfy({ ("0"..."9").contains($0) }), let n = Int(rest) else { return nil }
            number = n
        }
        let page = Page(size: size, index: number - 1)
        return pages(size).contains(page) ? page : nil
    }
}

/// How the app stores a new widget entry (`WidgetPublisher`), with the keychain calls passed in so the rule
/// can be tested without a keychain.
public enum WidgetWrite {
    public enum Outcome: Equatable, Sendable {
        /// Nothing changed, so nothing was written.
        case unchanged
        /// The new entry is stored.
        case written
        /// The write failed and the old entry stays (it holds nothing Privacy mode hides).
        case keptOld
        /// Privacy mode (P2): the hidden entry could not be written, so the old entry, which may hold scores,
        /// was removed instead. With no entry the widget shows no numbers and asks to open the app.
        case removed
        /// The hidden entry could not be written and the old one could not be removed either.
        case failed
    }

    public static func publish(_ snapshot: WidgetSnapshot, previous: WidgetSnapshot?,
                               write: (Data) -> Bool, remove: () -> Bool) -> Outcome {
        guard snapshot.differs(from: previous) else { return .unchanged }
        if let data = try? snapshot.encoded(), write(data) { return .written }
        guard snapshot.readingsHidden == true else { return .keptOld }
        return remove() ? .removed : .failed
    }

    /// Whether the app should try the write again the next time it comes to the front: a hidden entry that
    /// is not confirmed in place.
    public static func retryOnForeground(_ outcome: Outcome) -> Bool {
        outcome == .removed || outcome == .failed
    }

    /// Whether the Ring tab warns, under the Privacy mode switch, that the widget may still show the old scores:
    /// only when the hidden entry could neither be written nor the old one removed. A later publish clears it
    /// once the hidden entry is confirmed (`unchanged` against a hidden entry, `written`) or the old one is
    /// gone (`removed`). The app's own covers stay on whatever this says.
    public static func widgetMayShowOldScores(_ outcome: Outcome) -> Bool { outcome == .failed }

    /// The warning's words (no number in them).
    public static let oldScoresWarning =
        "The widget could not be updated, so it may still show your earlier scores. "
        + "The app will try again when you next open it. You can also remove the widget from the Home Screen."
}

/// Which widget requests are safe at the first foreground and after a failed Privacy mode write (P2).
/// The preference survives a relaunch even though the pending write flag does not.
public struct WidgetRefresh: Sendable {
    private var firstForeground = true
    private var retry = false
    /// This launch, also one in the background, has not asked for the hidden widget yet. The app may have been
    /// stopped after hiding the entry and before asking.
    private var hiddenRedraw = true
    /// The next opening asks for the hidden widget again. A request made before it may have come while the phone
    /// was locked, and the widget can't draw then.
    private var askAtOpening = true
    /// The next `published` answers the publish that `update` asked for on opening the app.
    private var opening = false
    /// A failed hide left the visible entry in place. Showing it again needs a request, even if it is identical.
    private var visibleRedraw = false

    public init() {}

    /// Check a hidden entry on the first foreground even if there was no publish in this process, and on the
    /// first one after a request that may have been made on a locked phone.
    /// Only a visible widget needs the one-off reload after unlocking the phone.
    public mutating func update(foreground: Bool, hidden: Bool, clockReload: Bool) -> (publish: Bool, reload: Bool) {
        // A locale notification can arrive before the first unlock request. Let that request cover both.
        guard foreground || !firstForeground else { return (false, false) }
        let first = firstForeground
        firstForeground = false
        let publish = foreground && (retry || (hidden && askAtOpening))
        opening = publish
        // A publish handles its own reload. Combine the first unlock and a clock change into one request.
        return (publish, !publish && !hidden && (first || clockReload))
    }

    /// After a failed hide the old entry can still match the visible scores. In that case turning
    /// privacy off needs a reload too, since the phone's clock may have changed while hidden.
    public mutating func published(_ outcome: WidgetWrite.Outcome, hidden: Bool) -> Bool {
        let atOpening = opening
        opening = false
        let sameEntry = outcome == .unchanged && (hidden ? hiddenRedraw || atOpening : visibleRedraw)
        let ask = outcome == .written || outcome == .removed || sameEntry
        if hidden && outcome == .failed {
            // No reload may read the old scores: every request waits until the entry is hidden or gone.
            (hiddenRedraw, askAtOpening, visibleRedraw) = (true, true, true)
        } else {
            if hidden {
                hiddenRedraw = false
                if atOpening { askAtOpening = false } else if ask { askAtOpening = true }
            }
            if outcome != .keptOld { visibleRedraw = false }
        }
        retry = WidgetWrite.retryOnForeground(outcome)
        return ask
    }
}

/// The last phone clock observed by the app. The widget entry holds times, so the same entry
/// can need a new timeline when the phone changes between 12 and 24 hours.
public struct WidgetClock: Sendable {
    private var style: ClockText.Style

    public init(_ style: ClockText.Style) { self.style = style }

    /// `reload`: ask for the widget to be drawn again. Never in Privacy mode (P2): the widget shows no time then, and an
    /// old entry that could neither be hidden nor removed must not be drawn anew. When privacy is turned off,
    /// `WidgetRefresh.published` handles both a new entry and one left behind by a failed hide.
    public mutating func now(_ now: ClockText.Style, hidden: Bool) -> (changed: Bool, reload: Bool) {
        let changed = now != style
        style = now
        return (changed, changed && !hidden)
    }
}
