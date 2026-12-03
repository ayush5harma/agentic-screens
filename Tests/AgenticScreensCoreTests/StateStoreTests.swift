import Foundation
import Testing
@testable import AgenticScreensCore

@Suite("Session state")
struct StateStoreTests {
    let root: URL
    let store: StateStore

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("as-state-\(UUID().uuidString)")
        store = StateStore(root: root)
    }

    func sample() -> SessionState {
        var s = SessionState(session: "s1", slot: 2, screen: "Agent Screen 2", url: "https://example.com/", created: 1_700_000_000)
        s.displayID = 77
        s.windowID = 2101
        s.tabID = "42"
        s.safariPID = 501
        s.helperPID = 999
        s.needed = "a login"
        s.neededAt = 1_700_000_100
        s.helperStart = 1_700_000_000_123_456
        return s
    }

    @Test("create then load round-trips every field")
    func roundTrip() throws {
        let s = sample()
        try store.create(s)
        #expect(try store.load("s1") == s)
        #expect(store.sessions() == ["s1"])
    }

    @Test("the file uses agent-screen's snake_case names")
    func snakeCase() throws {
        try store.create(sample())
        let text = try String(contentsOf: store.stateURL("s1"), encoding: .utf8)
        for key in ["\"window_id\"", "\"tab_id\"", "\"display_id\"", "\"needed_at\"", "\"screen\"", "\"created\"", "\"attached\"", "\"waiting\"", "\"helper_start\""] {
            #expect(text.contains(key), "missing \(key)")
        }
    }

    @Test("missing optional keys decode to defaults")
    func lenientDecode() throws {
        let json = #"{"session":"s9","slot":1,"screen":"Agent Screen 1","url":"about:blank","created":5}"#
        let s = try JSONDecoder().decode(SessionState.self, from: Data(json.utf8))
        #expect(s.attached == false)
        #expect(s.peek == false)
        #expect(s.record == true)
        #expect(s.windowID == nil)
    }

    @Test("update rewrites atomically and returns the new state")
    func update() throws {
        try store.create(sample())
        let s = try store.update("s1") { $0.attached = true; $0.prevFront = "com.apple.Terminal" }
        #expect(s.attached)
        #expect(try store.load("s1").prevFront == "com.apple.Terminal")
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: store.directory("s1").path)
            .filter { $0.hasPrefix("state.json.") }
        #expect(leftovers.isEmpty)
    }

    @Test("sessions lists only directories with a state file, sorted")
    func listing() throws {
        var s = sample()
        try store.create(s)
        s.session = "a0"
        try store.create(s)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("empty"), withIntermediateDirectories: true)
        #expect(store.sessions() == ["a0", "s1"])
        store.remove("a0")
        #expect(store.sessions() == ["s1"])
    }

    @Test("the session directory is private to the user")
    func privateDirectory() throws {
        try store.create(sample())
        let attrs = try FileManager.default.attributesOfItem(atPath: store.directory("s1").path)
        #expect((attrs[.posixPermissions] as? Int) == 0o700)
    }

    @Test("only create makes the directory: a write after remove fails instead of reviving the session")
    func noGhosts() throws {
        try store.create(sample())
        store.remove("s1")
        #expect(throws: (any Error).self) { try store.save(sample()) }
        #expect(throws: (any Error).self) { try store.update("s1") { $0.attached = true } }
        #expect(store.sessions().isEmpty)
        #expect(!FileManager.default.fileExists(atPath: store.directory("s1").path))
    }

    @Test("loading a missing session throws")
    func missing() {
        #expect(throws: (any Error).self) { try store.load("nope") }
    }
}
