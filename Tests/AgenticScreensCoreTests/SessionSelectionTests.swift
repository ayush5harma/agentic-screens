import Testing
@testable import AgenticScreensCore

@Suite("Session selection")
struct SessionSelectionTests {
    let a = SessionSummary(id: "a1", url: "https://a.example/", attached: false, needed: nil)
    let b = SessionSummary(id: "b2", url: "https://b.example/", attached: true, needed: nil)
    let c = SessionSummary(id: "c3", url: "https://c.example/", attached: false, needed: "a 2FA code")

    @Test("session ids follow agent-screen's pattern", arguments: [
        ("a1732700000-123", true), ("selftest-9", true), ("A", true), (String(repeating: "x", count: 64), true),
        ("", false), ("-lead", false), ("_lead", false), ("has space", false), ("dot.id", false),
        (String(repeating: "x", count: 65), false), ("../etc", false),
    ])
    func validIDs(id: String, valid: Bool) {
        #expect(SessionRules.isValidSessionID(id) == valid)
    }

    @Test("an explicit session wins, whatever exists")
    func explicit() {
        #expect(SessionRules.select(explicit: "zz9", sessions: [a, b], intent: .any) == .named("zz9"))
        #expect(SessionRules.select(explicit: "bad id", sessions: [a], intent: .any) == .invalid("bad id"))
    }

    @Test("no sessions selects none; one selects it")
    func noneAndOnly() {
        #expect(SessionRules.select(explicit: nil, sessions: [], intent: .any) == .none)
        #expect(SessionRules.select(explicit: nil, sessions: [a], intent: .any) == .only("a1"))
        #expect(SessionRules.select(explicit: nil, sessions: [a], intent: .needed) == .only("a1"))
    }

    @Test("several sessions are ambiguous for ordinary commands (exit 2)")
    func ambiguous() {
        #expect(SessionRules.select(explicit: nil, sessions: [a, b, c], intent: .any) == .ambiguous([a, b, c]))
    }

    @Test("attach and peek take the one session waiting on the owner")
    func needed() {
        #expect(SessionRules.select(explicit: nil, sessions: [a, b, c], intent: .needed) == .only("c3"))
        let c2 = SessionSummary(id: "d4", url: "x", attached: false, needed: "captcha")
        #expect(SessionRules.select(explicit: nil, sessions: [a, c, c2], intent: .needed) == .ambiguous([a, c, c2]))
        #expect(SessionRules.select(explicit: nil, sessions: [a, b], intent: .needed) == .ambiguous([a, b]))
    }

    @Test("detach takes the one attached session")
    func attached() {
        #expect(SessionRules.select(explicit: nil, sessions: [a, b, c], intent: .attached) == .only("b2"))
        #expect(SessionRules.select(explicit: nil, sessions: [a, c], intent: .attached) == .ambiguous([a, c]))
    }

    @Test("the first free screen of four, or none (exit 4)")
    func slots() {
        #expect(SessionRules.firstFreeSlot(used: []) == 1)
        #expect(SessionRules.firstFreeSlot(used: [1, 3]) == 2)
        #expect(SessionRules.firstFreeSlot(used: [2, 3, 4]) == 1)
        #expect(SessionRules.firstFreeSlot(used: [1, 2, 3, 4]) == nil)
        #expect(SessionRules.screenName(slot: 3) == "Agent Screen 3")
    }

    @Test("exit codes match agent-screen")
    func exitCodes() {
        #expect(ExitCode.ok.rawValue == 0)
        #expect(ExitCode.failed.rawValue == 1)
        #expect(ExitCode.usage.rawValue == 2)
        #expect(ExitCode.unavailable.rawValue == 3)
        #expect(ExitCode.busy.rawValue == 4)
        #expect(ExitCode.timedOut.rawValue == 5)
    }

    @Test("the ambiguity listing names url, attached and the ask")
    func listing() {
        let lines = SessionRules.ambiguityLines([a, b, c])
        #expect(lines == [
            "  a1  https://a.example/",
            "  b2  https://b.example/  (attached)",
            "  c3  https://c.example/  needs: a 2FA code",
        ])
    }
}
