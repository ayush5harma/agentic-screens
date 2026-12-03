import Testing
@testable import AgenticScreensCore

@Suite("Bridge hub lookup decisions")
struct HubPolicyTests {
    @Test("nothing listening ends the wait at once")
    func refused() {
        #expect(HubPolicy.step(.refused, tabListed: false) == .giveUp)
    }

    @Test("a hub that answers without the tab yet is retried")
    func answeredWithoutTab() {
        #expect(HubPolicy.step(.answered, tabListed: false) == .retry)
    }

    @Test("a hub that answers with the tab is done")
    func answeredWithTab() {
        #expect(HubPolicy.step(.answered, tabListed: true) == .done)
    }

    @Test("a hub that is slow or errors is retried")
    func noAnswer() {
        #expect(HubPolicy.step(.noAnswer, tabListed: false) == .retry)
    }

    @Test("off turns the lookup off, in any case; unset and empty use the default")
    func endpoint() {
        #expect(HubPolicy.endpoint(setting: "off") == nil)
        #expect(HubPolicy.endpoint(setting: "OFF") == nil)
        #expect(HubPolicy.endpoint(setting: nil) == HubPolicy.defaultEndpoint)
        #expect(HubPolicy.endpoint(setting: "") == HubPolicy.defaultEndpoint)
        #expect(HubPolicy.endpoint(setting: "http://127.0.0.1:1") == "http://127.0.0.1:1")
    }
}
