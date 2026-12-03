import Foundation

/// What a query to the optional Safari bridge hub came back as.
public enum HubReply: Equatable, Sendable {
    /// Nothing is listening: the bridge is not installed or not running.
    case refused
    /// Slow, an error status or an unreadable body: the hub may still come up.
    case noAnswer
    case answered
}

public enum HubStep: Equatable, Sendable {
    case done, retry, giveUp
}

public enum HubPolicy {
    public static let defaultEndpoint = "http://127.0.0.1:29170"

    /// nil when AGENTIC_SCREENS_HUB=off. An empty or unset value is the
    /// default, as for every other setting.
    public static func endpoint(setting: String?) -> String? {
        guard let s = setting, !s.isEmpty else { return defaultEndpoint }
        return s.lowercased() == "off" ? nil : s
    }

    /// A refused connection fails at once and keeps failing, so waiting out
    /// the tab wait only delays `up` by 15 s on a Mac without the bridge; a
    /// hub that answers without the tab yet, or is slow, is worth retrying
    /// because a new screen makes it answer errors for a few seconds.
    public static func step(_ reply: HubReply, tabListed: Bool) -> HubStep {
        switch reply {
        case .refused: return .giveUp
        case .noAnswer: return .retry
        case .answered: return tabListed ? .done : .retry
        }
    }
}
