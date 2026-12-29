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

    public init() {}

    public var flies: Bool { start != nil }

    /// Whether the number (at night the moon) isn't there yet, and with it the words that wait for it. `moment`: nil when
    /// nothing flies here at all. Out of sight they wait too: they must not be there first and then go away.
    public func hides(_ moment: Arrival.Moment?, played: String) -> Bool {
        guard let moment else { return false }
        return flies ? !landed : moment.waits(played: played)
    }

    /// With every change of the moment, the number or the room for it. `moment` is in sight as soon as anything that waits is,
    /// the number or its words, so that nothing on the screen waits without something on its way. `ready`: the view has its
    /// place on the screen, and the page has settled.
    public mutating func sees(_ moment: Arrival.Moment?, number: String?, ready: Bool, played: String) -> Orders {
        var orders = Orders()
        // A sync that brings another number ends the flight into the old one: the new one is there at once.
        if let start, moment?.goesOn(since: start) != true || (aimed && number != self.number) {
            end()
            orders.end = true
        }
        guard let moment, ready else { return orders }
        if !flies {
            guard moment.starts(played: played) else { return orders }
            start = moment
            orders.begin = true
        }
        guard moment.known, !aimed else { return orders }
        aimed = true
        self.number = number
        orders.aim = true
        return orders
    }

    public mutating func land() { landed = flies }

    /// Also at a tap: the number is there.
    public mutating func end() { self = Landing() }
}
