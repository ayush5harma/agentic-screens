import Foundation

/// Exit statuses, the same as agent-screen's.
public enum ExitCode: Int32, Sendable {
    case ok = 0
    /// Failed; the message says what is left behind.
    case failed = 1
    case usage = 2
    /// The backend (CoreGraphics' virtual displays) is not available.
    case unavailable = 3
    /// All four agent screens are in use, or the session already has a window.
    case busy = 4
    /// wait-owner timed out.
    case timedOut = 5
}

/// What selection needs to know about one session.
public struct SessionSummary: Equatable, Sendable {
    public let id: String
    public let url: String
    public let attached: Bool
    public let needed: String?

    public init(id: String, url: String, attached: Bool, needed: String?) {
        self.id = id
        self.url = url
        self.attached = attached
        self.needed = needed
    }
}

/// Which session a command without --session is after, when several exist.
public enum SelectionIntent: Equatable, Sendable {
    /// Only an only session will do.
    case any
    /// The owner's attach and peek: the one session waiting on the owner.
    case needed
    /// The owner's detach: the one attached session.
    case attached
}

public enum SessionSelection: Equatable, Sendable {
    case named(String)
    case only(String)
    case none
    case ambiguous([SessionSummary])
    case invalid(String)
}

public enum SessionRules {
    public static let maxScreens = 4
    public static let screenPrefix = "Agent Screen"

    public static func screenName(slot: Int) -> String { "\(screenPrefix) \(slot)" }

    /// agent-screen's session id pattern: a letter or digit, then up to 63
    /// letters, digits, `_` or `-`. It becomes a directory name.
    public static func isValidSessionID(_ id: String) -> Bool {
        guard let first = id.unicodeScalars.first, id.unicodeScalars.count <= 64 else { return false }
        func alnum(_ c: Unicode.Scalar) -> Bool { c.isASCII && CharacterSet.alphanumerics.contains(c) }
        return alnum(first) && id.unicodeScalars.dropFirst().allSatisfy { alnum($0) || $0 == "_" || $0 == "-" }
    }

    /// agent-screen's rules: an explicit id wins; with none, the only
    /// session; with several, the owner's commands take the one session
    /// matching their intent, and anything else is ambiguous (exit 2),
    /// because guessing would act on another agent's window.
    public static func select(explicit: String?, sessions: [SessionSummary], intent: SelectionIntent) -> SessionSelection {
        if let explicit {
            return isValidSessionID(explicit) ? .named(explicit) : .invalid(explicit)
        }
        switch sessions.count {
        case 0: return .none
        case 1: return .only(sessions[0].id)
        default: break
        }
        let matching: [SessionSummary]
        switch intent {
        case .any: matching = []
        case .needed: matching = sessions.filter { !($0.needed ?? "").isEmpty }
        case .attached: matching = sessions.filter(\.attached)
        }
        return matching.count == 1 ? .only(matching[0].id) : .ambiguous(sessions)
    }

    /// One line per session for the ambiguity message, as agent-screen prints.
    public static func ambiguityLines(_ sessions: [SessionSummary]) -> [String] {
        sessions.map { s in
            var line = "  \(s.id)  \(s.url)"
            if s.attached { line += "  (attached)" }
            if let n = s.needed, !n.isEmpty { line += "  needs: \(n)" }
            return line
        }
    }

    public static func firstFreeSlot(used: Set<Int>, max: Int = maxScreens) -> Int? {
        (1...max).first { !used.contains($0) }
    }
}
