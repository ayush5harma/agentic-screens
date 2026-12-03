import Foundation
import Testing
@testable import AgenticScreensCore

@Suite("Recordings location and naming")
struct RecordingsTests {
    let home = "/Users/someone"
    let pathsEnv = """
    # Generated -- do not edit.
    SC_HOST='host-1'
    export SC_ARTIFACTS_DIR='/Drive/My Drive/[04] Artifacts & Reports'
    SC_QUOTED="/double/quoted"
    BROKEN LINE
    =novalue
    """

    @Test("paths.env lines parse as KEY=VALUE, quotes stripped, comments skipped")
    func parse() {
        let env = RecordingsLocation.parseEnvFile(pathsEnv)
        #expect(env["SC_HOST"] == "host-1")
        #expect(env["SC_ARTIFACTS_DIR"] == "/Drive/My Drive/[04] Artifacts & Reports")
        #expect(env["SC_QUOTED"] == "/double/quoted")
        #expect(env.count == 3)
    }

    @Test("AGENTIC_SCREENS_RECORDINGS_DIR comes first")
    func first() {
        let env = ["AGENTIC_SCREENS_RECORDINGS_DIR": "/tmp/rec", "SC_AGENT_RECORDINGS_DIR": "/x", "SC_ARTIFACTS_DIR": "/y"]
        let r = RecordingsLocation.resolve(env: env, pathsEnvContents: pathsEnv, home: home)
        #expect(r.directory.path == "/tmp/rec")
        #expect(r.source == "AGENTIC_SCREENS_RECORDINGS_DIR")
    }

    @Test("then SC_AGENT_RECORDINGS_DIR")
    func second() {
        let r = RecordingsLocation.resolve(env: ["SC_AGENT_RECORDINGS_DIR": "/x", "SC_ARTIFACTS_DIR": "/y"], pathsEnvContents: pathsEnv, home: home)
        #expect(r.directory.path == "/x")
    }

    @Test("then SC_ARTIFACTS_DIR from the environment, before paths.env")
    func artifactsFromEnv() {
        let r = RecordingsLocation.resolve(env: ["SC_ARTIFACTS_DIR": "/y"], pathsEnvContents: pathsEnv, home: home)
        #expect(r.directory.path == "/y/Agent Screen Recordings")
        #expect(r.source == "SC_ARTIFACTS_DIR")
    }

    @Test("then SC_ARTIFACTS_DIR from paths.env")
    func artifactsFromFile() {
        let r = RecordingsLocation.resolve(env: [:], pathsEnvContents: pathsEnv, home: home)
        #expect(r.directory.path == "/Drive/My Drive/[04] Artifacts & Reports/Agent Screen Recordings")
        #expect(r.source == "/etc/system-config/paths.env SC_ARTIFACTS_DIR")
    }

    @Test("else ~/Movies/Agentic Screens; empty values count as unset; ~ expands")
    func fallback() {
        let r = RecordingsLocation.resolve(env: ["AGENTIC_SCREENS_RECORDINGS_DIR": ""], pathsEnvContents: nil, home: home)
        #expect(r.directory.path == "/Users/someone/Movies/Agentic Screens")
        let t = RecordingsLocation.resolve(env: ["AGENTIC_SCREENS_RECORDINGS_DIR": "~/rec"], pathsEnvContents: nil, home: home)
        #expect(t.directory.path == "/Users/someone/rec")
    }

    @Test("hosts are sanitised for file names", arguments: [
        ("https://app.example.org/dashboard?x=1", "app.example.org"),
        ("https://User:pw@Example.COM:8443/", "example.com"),
        ("http://[::1]:8080/", "--1"),
        ("file:///tmp/page.html", "local-file"),
        ("about:blank", "about"),
        ("https://xn--bcher-kva.example/", "xn--bcher-kva.example"),
        ("not a url", "unknown"),
    ])
    func hosts(url: String, expected: String) {
        #expect(RecordingName.sanitizedHost(url) == expected)
    }

    @Test("the file name is YYYY-MM-DD_HHMM_<session>_<host>")
    func baseName() throws {
        let tz = try #require(TimeZone(identifier: "Asia/Kolkata"))
        // 2026-11-27 09:05:30 UTC is 14:35 in India.
        let start = Date(timeIntervalSince1970: 1_795_770_330)
        let name = RecordingName.baseName(start: start, session: "a1795770330-42", url: "https://example.com/x", timeZone: tz)
        #expect(name == "2026-11-27_1435_a1795770330-42_example.com")
    }

    @Test("an existing file gets a numbered name, never overwritten")
    func unique() {
        let dir = URL(fileURLWithPath: "/rec")
        let taken: Set<String> = ["/rec/n.mp4", "/rec/n-2.mp4"]
        let u = RecordingName.uniqueURL(in: dir, base: "n", ext: "mp4") { taken.contains($0.path) }
        #expect(u.path == "/rec/n-3.mp4")
        let free = RecordingName.uniqueURL(in: dir, base: "m", ext: "mp4") { taken.contains($0.path) }
        #expect(free.path == "/rec/m.mp4")
    }
}
