import Foundation

/// One request to a session's helper: a JSON object on one line of its Unix
/// socket, answered by one `HelperResponse` line.
public struct HelperRequest: Codable, Equatable, Sendable {
    public enum Command: String, Codable, Sendable {
        /// Liveness, and everything `status` shows.
        case status
        /// The agent window: its Safari window id and Safari's pid.
        case window
        case peek
        /// A timeline entry (need, resume, ...).
        case event
        /// The owner holds the window: the recording follows the window.
        case attached
        /// The window is back on the virtual display.
        case detached
        /// Stop recording and move the files into place; the helper stays up.
        case finalize
        /// Release the display and exit.
        case quit
    }

    public var cmd: Command
    public var on: Bool?
    public var name: String?
    public var detail: String?
    public var windowID: Int?
    public var pid: Int32?
    /// peek: the display to show the PiP on (the owner's).
    public var display: UInt32?

    public init(_ cmd: Command, on: Bool? = nil, name: String? = nil, detail: String? = nil,
                windowID: Int? = nil, pid: Int32? = nil, display: UInt32? = nil) {
        self.cmd = cmd
        self.on = on
        self.name = name
        self.detail = detail
        self.windowID = windowID
        self.pid = pid
        self.display = display
    }

    enum CodingKeys: String, CodingKey {
        case cmd, on, name, detail, pid, display
        case windowID = "window_id"
    }
}

/// A rectangle in global top-left coordinates, as four numbers.
public struct Rect: Codable, Equatable, Sendable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    public init(_ r: CGRect) { self.init(x: r.minX, y: r.minY, width: r.width, height: r.height) }
    public var cgRect: CGRect { CGRect(x: x, y: y, width: width, height: height) }
}

public struct HelperResponse: Codable, Equatable, Sendable {
    public var ok: Bool
    public var error: String?
    public var pid: Int32?
    public var displayID: UInt32?
    public var screen: String?
    /// The virtual display's global bounds.
    public var bounds: Rect?
    /// True once Screen Recording works for the helper (CGPreflight).
    public var screenCapture: Bool?
    /// True when the helper may post events (Accessibility).
    public var accessibility: Bool?
    public var recording: Bool?
    public var recordingError: String?
    public var recordingFrames: Int?
    /// True while a finalize is running (the CLI waits rather than kill).
    public var finalizing: Bool?
    public var recordingPaused: Bool?
    public var pip: Bool?
    public var pipWindowNumber: Int?
    /// The PiP's mirror image (the aspect-fitted picture) in global coordinates.
    public var pipImage: Rect?
    public var pipFrames: Int?
    /// Distinct colours in a grid sampled from the last PiP frame.
    public var pipColours: Int?
    public var inputMode: Bool?
    /// Whether the PiP panel holds the keyboard (only in input mode).
    public var pipKey: Bool?
    public var forwardedEvents: Int?
    /// finalize: where the files went.
    public var video: String?
    public var timelineJSON: String?
    public var timelineMarkdown: String?

    public init(ok: Bool, error: String? = nil) {
        self.ok = ok
        self.error = error
    }

    enum CodingKeys: String, CodingKey {
        case ok, error, pid, screen, bounds, recording, pip, video
        case displayID = "display_id"
        case screenCapture = "screen_capture"
        case accessibility
        case recordingError = "recording_error"
        case recordingFrames = "recording_frames"
        case finalizing
        case recordingPaused = "recording_paused"
        case pipWindowNumber = "pip_window_number"
        case pipImage = "pip_image"
        case pipFrames = "pip_frames"
        case pipColours = "pip_colours"
        case inputMode = "input_mode"
        case pipKey = "pip_key"
        case forwardedEvents = "forwarded_events"
        case timelineJSON = "timeline_json"
        case timelineMarkdown = "timeline_markdown"
    }
}
