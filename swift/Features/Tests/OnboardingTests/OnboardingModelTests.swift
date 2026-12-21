import DesignSystem
import FeatureCore
import Kit
import Testing

@testable import Onboarding

@MainActor @Suite struct OnboardingModelTests {
    @Test func needsAFirstNameToStart() {
        let model = OnboardingModel()
        #expect(!model.canStart)
        model.firstName = "   "
        #expect(!model.canStart)
        model.firstName = "Maxime"
        #expect(model.canStart)
    }

    @Test func savesTheProfile() throws {
        let settings = PreviewFixtures.settingsModel(firstName: "")
        let model = OnboardingModel()
        model.firstName = "  Maxime "
        model.avatarColor = .ink

        try model.start(in: settings)

        #expect(settings.settings.profile.firstName == "Maxime")
        #expect(settings.settings.profile.onboarded)
        #expect(settings.settings.profile.avatarColor == .ink)
    }

    @Test func savesNothingWithoutAFirstName() throws {
        let settings = PreviewFixtures.settingsModel(firstName: "")
        let model = OnboardingModel()
        model.avatarColor = .blue
        try model.start(in: settings)
        #expect(settings.settings.profile.backgroundColorID == Profile().backgroundColorID)
        #expect(!settings.settings.profile.onboarded)
    }

    @Test func startsFromTheGivenProfile() {
        var profile = Profile()
        profile.firstName = "Léa"
        profile.backgroundColorID = "teal"
        let model = OnboardingModel(profile: profile)
        #expect(model.firstName == "Léa")
        #expect(model.avatarColor == .teal)
    }
}
