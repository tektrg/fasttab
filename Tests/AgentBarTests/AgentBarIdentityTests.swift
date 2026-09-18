import Testing
@testable import AgentBar

struct AgentBarIdentityTests {
    @Test func bundleIdentifierIsDistinctFromFastTab() {
        #expect(AgentBarIdentity.bundleIdentifier == "app.theindie.AgentBar")
    }
}
