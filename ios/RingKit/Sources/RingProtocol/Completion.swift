// RingProtocol: how the app knows a reply is complete.
// Source of truth: docs/PROTOCOL.md §2 (error replies), §3 (V2 frames), §5, §6 and §8. Where
// PROTOCOL.md says nothing, the rule below says so and waits rather than finishing early: the sync
// engine's per-request timeout ends the wait, and whatever arrived is kept.
import RingTime

/// The rule that ends the reply to one request.
public enum CompletionRule: Hashable, Sendable {
    /// One reply with this id ends it.
    ///
    /// `replyOptional` is true where PROTOCOL.md does not promise any reply: set time (§4 is silent
    /// about a reply), settings writes (§5: "may be answered by a short acknowledgement"; confirm by
    /// reading back) and live stop (§8 is silent). For these, a missing reply is not a failure.
    case singleReply(id: UInt8, replyOptional: Bool)
    /// Activity (§6.1): a single reply with byte 1 = 0xFF (no data), or a data packet with
    /// byte 5 = byte 6 − 1. Only a data packet with a valid BCD date and a slot index below 96 can end
    /// the sequence, since §6.1 calls any other packet corrupt.
    case activity
    /// Heart-rate log (§6.2): sub-index 0xFF (no data), or the packet whose sub-index equals the header's
    /// byte 2 − 1. Without the header (sub-index 0) the total is unknown, so the reply waits.
    case heartRateLog
    /// Stress and HRV (§6.3): sub-index 0xFF, "no data, or end of data".
    ///
    /// §6.3 does not say whether 0xFF always follows the last data packet. The rule waits for 0xFF and
    /// does not finish after packet 4 (which completes the day's 48 slots), so a late 0xFF can never be
    /// read as "no data" for the next request. `ReplyTracker.coversWholeDay` tells the engine when all
    /// 48 slots have arrived, so it can shorten its wait.
    case endMarker(id: UInt8)
    /// A V2 frame of this type (§3), routed by its byte 1. Sleep and SpO2: their reply is one frame.
    case bigDataFrame(BigDataType)
    /// A V2 reply sent as one frame per day (§7.2): frames of this type, each a day block that starts
    /// with its days_ago. The R09 answers the temperature request with three frames, days_ago 02, 01
    /// and 00, in that order. The frame that holds days_ago 00 (today, always the last day sent) ends
    /// the reply. Once one whole frame of the type is in, `ReplyTracker.endsOnQuiet` is true: the
    /// sync engine then takes a short quiet gap as the end, so a later frame that never comes costs
    /// nothing that already arrived.
    ///
    /// A corrupt frame of the type does not end this reply at once, since the ring is still sending
    /// the days after it: the tracker notes it (`corruptFrame`) and the reply goes on to the frame for
    /// today or the quiet gap, and only then fails. So the request is sent again only once the ring
    /// has finished its first answer, and no frame of that answer can be taken for the retry's.
    case bigDataDayFrames(BigDataType)
    /// Live readings (§8): 0x69 packets of this kind, until the app sends the stop. Never complete.
    case liveStream(LiveKind)
}

extension RingCommand {
    /// The rule that ends this request's reply.
    public var completionRule: CompletionRule {
        switch self {
        case .battery: return .singleReply(id: RingCommandID.battery, replyOptional: false)
        case .activity: return .activity
        case .hrLog: return .heartRateLog
        case .hrv: return .endMarker(id: RingCommandID.hrv)
        case .stress: return .endMarker(id: RingCommandID.stress)
        case .settingsRead(let kind): return .singleReply(id: kind.rawValue, replyOptional: false)
        case .settingsWrite(let setting): return .singleReply(id: setting.kind.rawValue, replyOptional: true)
        case .setTime: return .singleReply(id: RingCommandID.setTime, replyOptional: true)
        case .v2(let type):
            switch type {
            case .temperature: return .bigDataDayFrames(type)
            case .sleep, .spo2: return .bigDataFrame(type)
            }
        case .liveStart(let kind): return .liveStream(kind)
        case .liveStop: return .singleReply(id: RingCommandID.liveStop, replyOptional: true)
        }
    }
}

/// Why a reply ended without data.
public enum ReplyFailure: Hashable, Sendable {
    /// The ring answered with the request id | 0x80 (§2). `id` is the byte as received.
    case errorReply(id: UInt8)
    /// A V2 frame of the requested type arrived with a CRC that did not match (§3).
    case corruptFrame(typeByte: UInt8)
}

/// What one packet or frame meant for the request being tracked.
public enum ReplyDisposition: Hashable, Sendable {
    /// Not part of this reply (another id or type, an unsolicited packet, or anything after the reply
    /// ended). Route it elsewhere or log it.
    case unrelated
    /// Part of this reply; more is expected.
    case part
    /// Part of this reply, and the last part: the reply is complete.
    case complete
    /// A live reading (§8). Live readings keep coming until the stop.
    case reading
    /// The reply ended with a failure.
    case failed(ReplyFailure)
}

/// Follows the reply to one request, packet by packet, and says when it is complete.
///
/// The sync engine makes one tracker per request, feeds it every UART packet (and every V2 event for a
/// V2 request) until `isFinished`, and keeps the packets marked `.part` or `.complete`.
public struct ReplyTracker: Sendable {
    public enum State: Hashable, Sendable {
        case waiting
        case complete
        case failed(ReplyFailure)
    }

    public let command: RingCommand
    public private(set) var state: State = .waiting
    /// Packets or frames accepted as part of this reply (live readings included).
    public private(set) var acceptedCount = 0
    /// Stress and HRV only: whether data packet 4 or later has arrived, so all 48 slots of the day
    /// are in (§6.3).
    public private(set) var coversWholeDay = false
    /// One-frame-per-day V2 replies only (`bigDataDayFrames`): whether at least one whole frame of the
    /// requested type has arrived, so a quiet gap may end the reply as complete with what is in.
    public private(set) var endsOnQuiet = false
    /// One-frame-per-day V2 replies only: the failure of a frame of the requested type that failed its
    /// CRC, while the reply goes on. The reply fails with it when it ends (on the frame for today here;
    /// on the quiet gap in the sync engine).
    public private(set) var corruptFrame: ReplyFailure? = nil

    private var heartRateTotal: Int? = nil
    private var heartRateSeen: Set<Int> = []

    public init(command: RingCommand) {
        self.command = command
    }

    public var rule: CompletionRule { command.completionRule }

    /// Whether the reply has ended (complete or failed).
    public var isFinished: Bool { state != .waiting }

    /// Considers one UART packet (already checked by `RingPacket(validating:)`).
    public mutating func accept(_ packet: RingPacket) -> ReplyDisposition {
        guard state == .waiting, let id = command.uartID else { return .unrelated }
        if packet.isErrorReply {
            guard packet.commandID == id else { return .unrelated }
            return fail(.errorReply(id: packet.id))
        }
        guard packet.id == id else { return .unrelated }

        switch rule {
        case .singleReply:
            acceptedCount += 1
            return finish()

        case .activity:
            acceptedCount += 1
            let marker = packet.byte(1)
            if marker == 0xFF { return finish() }
            if marker == 0xF0 { return .part }
            let total = Int(packet.byte(6))
            let isWellFormed = RingDay(bcdYear: packet.byte(1), month: packet.byte(2), day: packet.byte(3)) != nil
                && packet.byte(4) < 96
            if isWellFormed, total > 0, Int(packet.byte(5)) == total - 1 { return finish() }
            return .part

        case .heartRateLog:
            acceptedCount += 1
            let subIndex = Int(packet.byte(1))
            if subIndex == 0xFF { return finish() }
            if subIndex == 0 {
                heartRateTotal = Int(packet.byte(2))
            } else {
                heartRateSeen.insert(subIndex)
            }
            if let total = heartRateTotal {
                // A total of 1 is the header alone. A total of 0 contradicts the header itself, so
                // the reply waits for the timeout.
                if total == 1 || (total >= 2 && heartRateSeen.contains(total - 1)) { return finish() }
            }
            return .part

        case .endMarker:
            acceptedCount += 1
            let subIndex = packet.byte(1)
            if subIndex == 0xFF { return finish() }
            if subIndex >= 4 { coversWholeDay = true }
            return .part

        case .liveStream(let kind):
            guard packet.byte(1) == kind.rawValue else { return .unrelated }
            acceptedCount += 1
            return .reading

        case .bigDataFrame, .bigDataDayFrames:
            return .unrelated
        }
    }

    /// Considers one event from the `BigDataReassembler`. Only a V2 request uses this.
    public mutating func accept(_ event: BigDataEvent) -> ReplyDisposition {
        guard state == .waiting else { return .unrelated }
        let type: BigDataType
        let onePerDay: Bool
        switch rule {
        case .bigDataFrame(let t):
            type = t
            onePerDay = false
        case .bigDataDayFrames(let t):
            type = t
            onePerDay = true
        default:
            return .unrelated
        }
        switch event {
        case .frame(let frame):
            guard frame.typeByte == type.rawValue else { return .unrelated }
            acceptedCount += 1
            if !onePerDay { return finish() }
            if ReplyTracker.holdsToday(frame.payload, blockLength: type.dayBlockLength) {
                // The ring has sent its last day. An earlier corrupt frame fails the reply now.
                if let failure = corruptFrame { return fail(failure) }
                return finish()
            }
            endsOnQuiet = true
            return .part
        case .corruptFrame(let typeByte, _, _):
            guard typeByte == type.rawValue else { return .unrelated }
            let failure = ReplyFailure.corruptFrame(typeByte: typeByte)
            if !onePerDay { return fail(failure) }
            // Its days_ago cannot be trusted, so it cannot end the reply; the frames after it still come.
            if corruptFrame == nil { corruptFrame = failure }
            endsOnQuiet = true
            return .part
        case .discarded:
            return .unrelated
        }
    }

    /// Whether a one-frame-per-day payload is the last day the ring sends: empty (no data), or a day
    /// block with days_ago 00. Day blocks start every `blockLength` bytes (a frame that carries several
    /// days, oldest first, ends with today's); a payload shorter than one block is the empty reply
    /// (§7.2: `00 1E`), whose byte 0 is 00. With no fixed block length only byte 0 is read.
    static func holdsToday(_ payload: [UInt8], blockLength: Int) -> Bool {
        if payload.isEmpty { return true }
        let step = blockLength > 0 ? blockLength : payload.count
        var start = 0
        while start < payload.count {
            if payload[start] == 0 { return true }
            start += step
        }
        return false
    }

    private mutating func finish() -> ReplyDisposition {
        state = .complete
        return .complete
    }

    private mutating func fail(_ failure: ReplyFailure) -> ReplyDisposition {
        state = .failed(failure)
        return .failed(failure)
    }
}
