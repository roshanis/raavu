// RingDiaryCore: one number on Today and what flies into it (`Arrival`): whether the number shows, and what its view does
// next. A number never stays hidden with nothing on its way, and never shows something else than what was flown into.
import Foundation

public struct Landing: Equatable, Sendable {
    /// What the view does now, in this order.
    public struct Orders: Equatable, Sendable {
        /// What was in the air is gone.
        public var end = false
        /// Something takes off.
        public var begin = false
        /// It learns which number it flies into, and with that it has had its turn (`Arrival.Moment.stamp`).
        public var aim = false

        public init(end: Bool = false, begin: Bool = false, aim: Bool = false) {
            self.end = end
            self.begin = begin
            self.aim = aim
        }
    }

    private var start: Arrival.Moment?
    /// The number they fly into, once they know it. The night page's moon has none.
    private var number: String?
    private var aimed = false
    private var landed = false
    /// Somebody asked to see it again (`again`), from then until that flight is over, or until it can't come any more.
    public private(set) var asked = false
    /// What stood there when the view last looked. Who asks means that number at that time of day.
    private var seen: Seen?
    private struct Seen: Equatable, Sendable {
        let stamp: String
        let number: String?
    }
    /// The part of the day (`Arrival.Moment.stamp`) whose number someone has seen without a flight: with Reduce Motion or in
    /// Low Power Mode, or because only its words were in sight. It doesn't go away when that changes. Kept while the page is
    /// open, and in no setting.
    private var stood: String?
    /// Since when words alone have been in sight, under a number that is known.
    private var wordsSince: Date?

    public init() {}

    public var flies: Bool { start != nil }

    /// Whether the number (at night the moon) isn't there yet, and with it the words that wait for it. `moment`: nil when
    /// nothing flies here at all. Out of sight they wait too: they must not be there first and then go away.
    public func hides(_ moment: Arrival.Moment?, played: String) -> Bool {
        guard let moment else { return false }
        return flies ? !landed : moment.stamp != stood && moment.waits(played: played)
    }

    /// Whether `Arrival.again` is in the number's menu: not while something flies or is still to come.
    public func offers(_ moment: Arrival.Moment?, played: String) -> Bool {
        moment?.startsWhenAsked == true && !flies && !hides(moment, played: played)
    }

    /// Somebody chose it: they take off once more as soon as the view is `ready`. The number stays until then.
    public mutating func again() { if !flies { asked = true } }

    /// The view is gone from the screen. What was asked for and hasn't begun doesn't begin when it comes back.
    public mutating func leaves() { if !flies { asked = false } }

    /// With every change of the moment, the number or the room for it. `moment` is in sight when the number is: what flies
    /// into it is drawn around it. `wordsOnly`: of all that waits only words under the number are in sight. Nobody could see a
    /// flight there, so the words show without one, and nothing on the screen waits without something on its way. `ready`: the
    /// view has its place on the screen, and the page has settled.
    public mutating func sees(_ moment: Arrival.Moment?, number: String?, wordsOnly: Bool = false, ready: Bool,
                              played: String) -> Orders {
        var orders = Orders()
        // A sync that brings another number ends the flight into the old one: the new one is there at once.
        if let start, moment?.goesOn(since: start, asked: asked) != true || (aimed && number != self.number) {
            end()
            orders.end = true
        }
        // At once, not only when the page has settled: a sync, or whoever leaves and comes back, can be quicker than that.
        let here = moment.map { Seen(stamp: $0.stamp, number: number) }
        if !flies { asked = asked && moment?.startsWhenAsked == true && here == seen }
        seen = here
        guard let moment else { return orders }
        if !flies, moment.known, wordsOnly || moment.inSight, (wordsOnly && ready) || !hides(moment, played: played) {
            stood = moment.stamp
        }
        guard ready else { return orders }
        if !flies {
            guard asked || (moment.stamp != stood && moment.starts(played: played)) else { return orders }
            start = moment
            orders.begin = true
        }
        guard moment.known, !aimed else { return orders }
        aimed = true
        self.number = number
        orders.aim = true
        return orders
    }

    /// How long the page takes to settle, in seconds: with every change the view waits this long until it is `ready`. Words
    /// alone don't wait longer because something else changed meanwhile, such as the end of a sync.
    public mutating func settles(_ moment: Arrival.Moment?, wordsOnly: Bool, now: Date) -> Double {
        wordsSince = wordsOnly && moment?.known == true ? wordsSince ?? now : nil
        guard wordsOnly else { return asked && !flies ? Arrival.menuCloses : Arrival.settles }
        let waited = wordsSince.map(now.timeIntervalSince) ?? 0
        return min(max(Arrival.wordsWait - waited, 0), Arrival.wordsWait)
    }

    public mutating func land() { landed = flies }

    /// Also at a tap: the number is there.
    public mutating func end() {
        let (stood, seen) = (stood, seen)
        self = Landing()
        (self.stood, self.seen) = (stood, seen)
    }
}
