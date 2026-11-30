import Foundation
import Testing

@testable import Kit

@Suite struct ProfileTests {
    @Test func aProfileWrittenBeforeTheOnboardingFlagIsNotOnboarded() throws {
        var settings = AppSettings()
        try SettingsCodec.decode(
            .profile, from: blob(#"{"version": 1, "value": {"firstName": "Alex"}}"#), into: &settings)
        #expect(settings.profile.firstName == "Alex")
        #expect(!settings.profile.onboarded)
    }

    @Test func remembersTheOnboarding() throws {
        var settings = AppSettings()
        settings.profile.onboarded = true
        var read = AppSettings()
        try SettingsCodec.decode(.profile, from: SettingsCodec.encode(.profile, of: settings), into: &read)
        #expect(read.profile.onboarded)
    }
}
