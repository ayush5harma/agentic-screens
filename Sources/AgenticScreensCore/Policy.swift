import Foundation

/// What the PiP's input mode refuses to pass on.
public enum InputPolicy {
    /// Command+Q, W (with or without Shift or Option), N, T, M and H act on
    /// Safari as a whole -- quit, close the owner's tabs or windows, open,
    /// minimise, hide -- so they are never forwarded, whatever window has
    /// Safari's focus. Virtual key codes of the US layout positions.
    public static let blockedWithCommand: Set<UInt16> = [12, 13, 45, 17, 46, 4]

    public static func isBlocked(keyCode: UInt16, command: Bool) -> Bool {
        command && blockedWithCommand.contains(keyCode)
    }
}

/// The selftest's exit status keeps agent-screen's meaning, so `bootstrap`
/// and `pending` read it the same way: the code of the first failure.
public enum SelftestVerdict {
    public enum Failure: Sendable {
        /// Virtual displays missing (agent-screen: BetterDisplay missing).
        case unavailable
        /// All agent screens in use; not recorded as a verdict.
        case busy
        /// The screen never appeared.
        case screen
        /// Safari automation denied (-1743).
        case automation
        /// The optional Safari bridge answered but did not list the agent tab.
        case bridgeTab
        /// The page is not visible or is throttled.
        case pageNotVisible
        /// The picture-in-picture is blank.
        case pipBlank
        /// The picture-in-picture could not be found or captured.
        case pipMissing
        /// Anything else agentic-screens checks (input, attach, recording...).
        case other

        public var code: Int32 {
            switch self {
            case .unavailable: return 3
            case .busy: return 4
            case .screen: return 11
            case .automation: return 12
            case .bridgeTab: return 13
            case .pageNotVisible: return 14
            case .pipBlank: return 15
            case .pipMissing: return 16
            case .other: return 1
            }
        }
    }

    public static func exitCode(failures: [Failure]) -> Int32 { failures.first?.code ?? 0 }

    /// agent-screen does not record a busy run as the Mac's verdict.
    public static func recorded(code: Int32) -> Bool { code != Failure.busy.code }
}
