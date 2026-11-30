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

    @Test func swapsAColorThatWouldMeltIntoTheBackground() {
        let model = OnboardingModel()
        model.pick(color: .white)
        model.pick(background: .cream)
        #expect(model.avatar.color == MascotStyle.suggestedColor(on: .cream))
        #expect(model.avatar.isLegible)
    }

    @Test func refusesAColorThatWouldMeltIntoTheBackground() {
        let model = OnboardingModel()
        model.pick(background: .cream)
        let before = model.avatar.color
        #expect(!model.canPick(color: .white))
        model.pick(color: .white)
        #expect(model.avatar.color == before)
        #expect(model.canPick(color: .ink))
    }

    @Test func keepsAColorThatStandsOut() {
        let model = OnboardingModel()
        model.pick(background: .ink)
        model.pick(color: .yellow)
        model.pick(background: .ink)
        #expect(model.avatar.color == .yellow)
    }

    @Test func savesTheProfile() throws {
        let settings = PreviewFixtures.settingsModel(firstName: "")
        let model = OnboardingModel()
        model.firstName = "  Maxime "
        model.pick(mascot: .ghost)
        model.pick(background: .ink)
        model.pick(color: .yellow)

        try model.start(in: settings)

        #expect(settings.settings.profile.firstName == "Maxime")
        #expect(settings.settings.profile.onboarded)
        #expect(settings.settings.profile.avatar == MascotStyle(mascot: .ghost, background: .ink, color: .yellow))
    }

    @Test func savesNothingWithoutAFirstName() throws {
        let settings = PreviewFixtures.settingsModel(firstName: "")
        let model = OnboardingModel()
        model.pick(mascot: .robot)
        try model.start(in: settings)
        #expect(settings.settings.profile.mascotID == Profile().mascotID)
        #expect(!settings.settings.profile.onboarded)
    }

    @Test func startsFromTheGivenProfile() {
        var profile = Profile()
        profile.firstName = "Léa"
        profile.mascotID = "kitten"
        let model = OnboardingModel(profile: profile)
        #expect(model.firstName == "Léa")
        #expect(model.avatar.mascot == .kitten)
    }
}
