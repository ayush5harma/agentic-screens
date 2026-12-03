import Testing
@testable import AgenticScreensCore

@Suite("Input policy, URL redaction, selftest verdicts")
struct PolicyTests {
    // Virtual key codes (US layout positions): Q 12, W 13, N 45, T 17, M 46, H 4, A 0.
    @Test("Command shortcuts that act on the owner's Safari are never forwarded", arguments: [
        (UInt16(12), true), (13, true), (45, true), (17, true), (46, true), (4, true), (0, false), (8, false),
    ])
    func blocked(code: UInt16, blocked: Bool) {
        #expect(InputPolicy.isBlocked(keyCode: code, command: true) == blocked)
        // Shift and Option variants (Shift+Cmd+W, Option+Cmd+W) are the same keys with Command.
        #expect(InputPolicy.isBlocked(keyCode: code, command: false) == false)
    }

    @Test("timeline URLs keep scheme, host, port and path; drop credentials, query and fragment", arguments: [
        ("https://u:p@app.example.com:8443/a/b?token=SECRET#frag", "https://app.example.com:8443/a/b"),
        ("https://example.com/?q=1", "https://example.com/"),
        ("https://example.com", "https://example.com"),
        ("file:///tmp/page.html?x=1", "file:///tmp/page.html"),
        ("about:blank", "about:blank"),
        ("not a url ?x", "not a url"),
    ])
    func redaction(url: String, expected: String) {
        #expect(RecordingName.redactedURL(url) == expected)
    }

    @Test("the selftest's exit status is agent-screen's code for the first failure")
    func verdicts() {
        #expect(SelftestVerdict.exitCode(failures: []) == 0)
        #expect(SelftestVerdict.exitCode(failures: [.screen, .pageNotVisible]) == 11)
        #expect(SelftestVerdict.exitCode(failures: [.automation]) == 12)
        #expect(SelftestVerdict.exitCode(failures: [.bridgeTab]) == 13)
        #expect(SelftestVerdict.exitCode(failures: [.pageNotVisible]) == 14)
        #expect(SelftestVerdict.exitCode(failures: [.pipBlank]) == 15)
        #expect(SelftestVerdict.exitCode(failures: [.pipMissing]) == 16)
        #expect(SelftestVerdict.exitCode(failures: [.busy]) == 4)
        #expect(SelftestVerdict.exitCode(failures: [.unavailable]) == 3)
        #expect(SelftestVerdict.exitCode(failures: [.other, .screen]) == 1)
        #expect(SelftestVerdict.recorded(code: 4) == false)
        #expect(SelftestVerdict.recorded(code: 11) == true)
    }
}
