// RingIngest: the labels raw replies are stored under.
// Source of truth: ingest.py (module docstring and ingest()).
//
//   steps:<days_ago>      0x43 replies (dates come from the packets themselves)
//   hr:<YYYY-MM-DD>       0x15 replies for that day
//   hrv:<YYYY-MM-DD>      0x39 replies for that day
//   stress:<YYYY-MM-DD>   0x37 replies for that day
//   big:<name>            big-data V2 frames/chunks; days_ago is relative to the moment the reply arrived
//
// Any of them may end in "@ring+<minutes>" or "@ring-<minutes>": how far the ring's clock was ahead of
// the phone's (raw_packets.synced_at) when the request went out, written only when it is not zero, after
// the phone's zone changed since it set the ring's clock (issue 191). A whole number of quarter hours, at
// most 26 hours either way; any other "@" ending makes the label bad (the batch stays raw and is
// reported). Ingest then reads synced_at on the ring's clock (synced_at plus the difference): big-data
// days_ago counts back from that day, and the not-in-the-future check allows 24 hours after that time
// (24 hours after the request, on the clock the readings are dated by). Part of database format 1.
import RingTime

public enum RingLabel: Hashable, Sendable {
    case steps(daysAgo: Int)
    case heartRate(RingDay)
    case hrv(RingDay)
    case stress(RingDay)
    case big(String)

    /// The text stored in raw_packets.label.
    public var text: String {
        switch self {
        case .steps(let daysAgo): return "steps:\(daysAgo)"
        case .heartRate(let day): return "hr:\(day.iso)"
        case .hrv(let day): return "hrv:\(day.iso)"
        case .stress(let day): return "stress:\(day.iso)"
        case .big(let name): return "big:\(name)"
        }
    }

    /// The part before the first ":" (the whole label when there is none), as ingest.py routes on it.
    public static func kind(of label: String) -> Substring {
        label.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false).first ?? ""
    }

    /// The most the ring's clock can be ahead of or behind the phone's: 26 hours (UTC-12 to UTC+14).
    public static let maxRingMinutes = 26 * 60

    /// A label split into its base and the ring clock's difference from the phone's in minutes (nil when
    /// it has no ending). Nil for a malformed ending: anything after "@" but "ring", a sign and a whole
    /// number of quarter hours, not zero, at most `maxRingMinutes`.
    public static func split(_ label: String) -> (base: String, ringMinutes: Int?)? {
        guard let at = label.firstIndex(of: "@") else { return (label, nil) }
        let ending = label[label.index(after: at)...]
        guard ending.hasPrefix("ring"), ending.count > 5 else { return nil }
        let signed = ending.dropFirst(4)
        guard let sign = signed.first, sign == "+" || sign == "-" else { return nil }
        let digits = signed.dropFirst()
        guard !digits.isEmpty, digits.count <= 4, digits.allSatisfy({ ("0"..."9").contains($0) }),
              let n = Int(digits), n != 0, n <= maxRingMinutes, n % 15 == 0 else { return nil }
        return (String(label[..<at]), sign == "-" ? -n : n)
    }

    /// The label without its ending (the label itself when the ending is malformed).
    public static func base(_ label: String) -> String { split(label)?.base ?? label }

    /// `label` with the ring clock's difference from the phone's, when it is not zero. Nil when the
    /// difference is not a whole number of quarter hours within `maxRingMinutes`.
    public static func text(_ label: String, ringMinutes: Int) -> String? {
        guard ringMinutes != 0 else { return label }
        guard (-maxRingMinutes...maxRingMinutes).contains(ringMinutes) else { return nil }
        let text = "\(label)@ring\(ringMinutes > 0 ? "+" : "-")\(abs(ringMinutes))"
        return split(text) == nil ? nil : text
    }

    /// The day in a "hr:", "hrv:" or "stress:" label: "YYYY-MM-DD", or a "YYYY-MM-DDTHH:MM[:SS]" time
    /// whose time of day is ignored. Nil for anything else. An "@" ending is not part of it.
    public static func day(in label: String) -> RingDay? {
        guard let label = split(label)?.base else { return nil }
        guard let colon = label.firstIndex(of: ":") else { return nil }
        let rest = String(label[label.index(after: colon)...])
        return RingDay(iso: rest) ?? WallSecond(iso: rest)?.minute.ringDay
    }

    /// Parses a stored label, or nil when it is not one of the five forms.
    public init?(text: String) {
        guard let text = RingLabel.split(text)?.base else { return nil }
        let kind = RingLabel.kind(of: text)
        let rest = text.firstIndex(of: ":").map { String(text[text.index(after: $0)...]) }
        switch kind {
        case "steps":
            guard let rest, let n = Int(rest), n >= 0 else { return nil }
            self = .steps(daysAgo: n)
        case "hr", "hrv", "stress":
            guard let day = RingLabel.day(in: text) else { return nil }
            self = kind == "hr" ? .heartRate(day) : kind == "hrv" ? .hrv(day) : .stress(day)
        case "big":
            guard let rest else { return nil }
            self = .big(rest)
        default:
            return nil
        }
    }

    /// Midnight's day `daysAgo` days before `at` (ingest.py's day_for). Use the request time, so a sync
    /// that runs across midnight still dates each reply correctly. Nil outside the calendar's range.
    public static func dayFor(daysAgo: Int, at: WallMinute) -> RingDay? {
        at.ringDay.adding(days: -daysAgo)
    }
}
