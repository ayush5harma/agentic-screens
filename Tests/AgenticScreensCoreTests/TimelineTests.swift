import Foundation
import Testing
@testable import AgenticScreensCore

@Suite("Timeline")
struct TimelineTests {
    @Test("events carry their offset from the recording start")
    func offsets() {
        let start = Date(timeIntervalSince1970: 1000)
        var t = Timeline(session: "s1", url: "https://example.com/", screen: "Agent Screen 1", start: start)
        t.add("need", detail: "a 2FA code", at: Date(timeIntervalSince1970: 1065.5))
        #expect(t.events.count == 1)
        #expect(t.events[0].offset == 65.5)
    }

    @Test("markdown lists every event with an mm:ss offset")
    func markdown() {
        let start = Date(timeIntervalSince1970: 1000)
        var t = Timeline(session: "s1", url: "https://example.com/", screen: "Agent Screen 1", start: start)
        t.add("up", detail: "window 12", at: start)
        t.add("attach", detail: nil, at: Date(timeIntervalSince1970: 1125))
        t.end = Date(timeIntervalSince1970: 1200)
        t.video = "x.mp4"
        let md = t.markdown()
        #expect(md.contains("# Agent screen session s1"))
        #expect(md.contains("| 00:00 |"))
        #expect(md.contains("| 02:05 | attach |"))
        #expect(md.contains("window 12"))
        #expect(md.contains("x.mp4"))
        #expect(md.contains("Duration: 03:20"))
    }

    @Test("a pipe in a detail does not break the table")
    func escaping() {
        var t = Timeline(session: "s", url: "u", screen: "S", start: Date(timeIntervalSince1970: 0))
        t.add("need", detail: "a | b", at: Date(timeIntervalSince1970: 1))
        #expect(t.markdown().contains("a \\| b"))
    }

    @Test("JSON round-trips")
    func json() throws {
        var t = Timeline(session: "s", url: "u", screen: "S", start: Date(timeIntervalSince1970: 10))
        t.add("down", detail: nil, at: Date(timeIntervalSince1970: 20))
        let back = try Timeline.decode(t.encoded())
        #expect(back == t)
    }
}
