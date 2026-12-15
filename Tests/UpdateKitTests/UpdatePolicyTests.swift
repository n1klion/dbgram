import Testing
@testable import UpdateKit

@Suite struct UpdatePolicyTests {
    @Test func stableUsersGetNoExtraChannels() {
        #expect(UpdatePolicy.allowedChannels(includePreReleases: false).isEmpty)
    }

    @Test func betaOptInAddsBetaChannel() {
        #expect(UpdatePolicy.allowedChannels(includePreReleases: true) == ["beta"])
    }

    @Test func feedOverrideIgnoredInShippedBuilds() {
        let env = [UpdatePolicy.feedEnvironmentKey: "http://localhost:8000/appcast.xml"]
        #expect(UpdatePolicy.feedOverride(environment: env, isDevelopmentBuild: false) == nil)
    }

    @Test func feedOverrideHonouredInDevelopmentBuilds() {
        let env = [UpdatePolicy.feedEnvironmentKey: " http://localhost:8000/appcast.xml "]
        #expect(UpdatePolicy.feedOverride(environment: env, isDevelopmentBuild: true) == "http://localhost:8000/appcast.xml")
    }

    @Test func feedOverrideRejectsEmptyOrInvalid() {
        for value in ["", "   ", "not a url"] {
            let env = [UpdatePolicy.feedEnvironmentKey: value]
            #expect(UpdatePolicy.feedOverride(environment: env, isDevelopmentBuild: true) == nil)
        }
        #expect(UpdatePolicy.feedOverride(environment: [:], isDevelopmentBuild: true) == nil)
    }
}
