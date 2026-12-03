import Foundation

/// Caller serializes access. An ELM reply is untagged on the wire; after a
/// timeout the old prompt is the only safe boundary before another write.
public struct ELMCommandChannel {
    public struct Ticket: Equatable, Sendable {
        public let session: UInt64
        public let number: UInt64
        public let command: String
    }

    public enum Payload: Equatable, Sendable {
        case text(String)
        case malformed(String)
    }

    public enum Event: Equatable, Sendable {
        case reply(Ticket, Payload)
        case drained(Ticket)
        case ignoredPrompt(Payload)
    }

    private var session: UInt64?
    private var sequence: UInt64 = 0
    private var framer = ELMPromptFramer()
    public private(set) var pending: Ticket?
    public private(set) var draining: Ticket?

    public init() {}

    public mutating func open(_ session: UInt64) {
        self.session = session
        pending = nil
        draining = nil
        framer.reset()
    }

    public mutating func close(_ session: UInt64) {
        guard self.session == session else { return }
        self.session = nil
        pending = nil
        draining = nil
        framer.reset()
    }

    public mutating func begin(_ command: String, session: UInt64) -> Ticket? {
        guard self.session == session, pending == nil, draining == nil else { return nil }
        sequence &+= 1
        let ticket = Ticket(session: session, number: sequence, command: command)
        pending = ticket
        framer.reset()
        return ticket
    }

    @discardableResult
    public mutating func timeout(_ ticket: Ticket) -> Bool {
        guard pending == ticket else { return false }
        pending = nil
        draining = ticket
        return true
    }

    public mutating func receive(_ bytes: [UInt8], session: UInt64) -> [Event] {
        guard self.session == session else { return [] }
        var events: [Event] = []
        for byte in bytes {
            guard case let .prompt(frame) = framer.accept(byte) else { continue }
            let payload: Payload
            if let frame {
                if let text = String(bytes: frame, encoding: .ascii) { payload = .text(text) }
                else { payload = .malformed("non-ASCII ELM frame") }
            } else {
                payload = .malformed("ELM frame overflow")
            }
            // A blank prompt may precede the timed-out command's data in a
            // later notification. Only a nonblank frame can finish a drain.
            if case let .text(text) = payload, text.allSatisfy(\.isWhitespace) {
                events.append(.ignoredPrompt(payload))
                continue
            }
            if let ticket = draining {
                draining = nil
                events.append(.drained(ticket))
                continue
            }
            // A reset banner belongs only to ATZ.
            if let ticket = pending, (ticket.command == "ATZ") == (Self.resetBanner(payload) != nil) {
                pending = nil
                events.append(.reply(ticket, payload))
            } else {
                events.append(.ignoredPrompt(payload))
            }
        }
        return events
    }

    static func resetBanner(_ payload: Payload) -> String? {
        guard case let .text(text) = payload else { return nil }
        let lines = text.split(whereSeparator: \.isNewline)
        return lines.lazy.map { $0.trimmingCharacters(in: .whitespaces) }
            .first { $0.uppercased().hasPrefix("ELM") }
    }
}
