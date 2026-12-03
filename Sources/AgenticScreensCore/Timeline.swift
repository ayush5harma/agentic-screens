import Foundation

/// The reviewer's index into a recording: what happened, and when, measured
/// from the start of the video.
public struct Timeline: Codable, Equatable, Sendable {
    public struct Event: Codable, Equatable, Sendable {
        public let time: Date
        /// Seconds since the recording started.
        public let offset: Double
        public let event: String
        public let detail: String?
    }

    public var session: String
    public var url: String
    public var screen: String
    public var start: Date
    public var end: Date?
    public var video: String?
    public var events: [Event] = []

    public init(session: String, url: String, screen: String, start: Date) {
        self.session = session
        self.url = url
        self.screen = screen
        self.start = start
    }

    public mutating func add(_ event: String, detail: String?, at time: Date = Date()) {
        events.append(Event(time: time, offset: max(0, time.timeIntervalSince(start)), event: event, detail: detail))
    }

    public func encoded() throws -> Data {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        enc.dateEncodingStrategy = .iso8601
        return try enc.encode(self)
    }

    public static func decode(_ data: Data) throws -> Timeline {
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        return try dec.decode(Timeline.self, from: data)
    }

    public func markdown() -> String {
        let iso = ISO8601DateFormatter()
        var lines = [
            "# Agent screen session \(session)",
            "",
            "- URL: \(url)",
            "- Screen: \(screen)",
            "- Started: \(iso.string(from: start))",
        ]
        if let end {
            lines.append("- Ended: \(iso.string(from: end))")
            lines.append("- Duration: \(Self.clock(end.timeIntervalSince(start)))")
        }
        if let video { lines.append("- Video: \(video)") }
        lines += ["", "| at | event | detail |", "|---|---|---|"]
        for e in events {
            lines.append("| \(Self.clock(e.offset)) | \(Self.cell(e.event)) | \(Self.cell(e.detail ?? "")) |")
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// mm:ss (h:mm:ss past an hour), whole seconds.
    static func clock(_ seconds: Double) -> String {
        let s = max(0, Int(seconds))
        return s >= 3600
            ? String(format: "%d:%02d:%02d", s / 3600, (s / 60) % 60, s % 60)
            : String(format: "%02d:%02d", s / 60, s % 60)
    }

    private static func cell(_ s: String) -> String {
        s.replacingOccurrences(of: "|", with: "\\|").replacingOccurrences(of: "\n", with: " ")
    }
}
