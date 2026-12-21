import DesignSystem
import FeatureCore
import Foundation
import Kit
import Observation

/// OnboardingModel holds the profile the user builds on the first launch, until they start.
@MainActor @Observable
public final class OnboardingModel {
    /// firstName is the first name typed so far.
    public var firstName: String
    /// avatarColor is the color of the avatar picked so far.
    public var avatarColor: AvatarColor

    /// OnboardingModel starts from profile, empty on a first launch.
    public init(profile: Profile = Profile()) {
        firstName = profile.firstName
        avatarColor = profile.avatarColor
    }

    /// canStart tells whether the profile has a first name.
    public var canStart: Bool { !trimmedName.isEmpty }

    /// start saves the first name and the color of the avatar into the profile of settings.
    public func start(in settings: SettingsModel) throws {
        guard canStart else { return }
        let name = trimmedName
        let avatarColor = avatarColor
        try settings.update { settings in
            settings.profile.firstName = name
            settings.profile.avatarColor = avatarColor
            settings.profile.onboarded = true
        }
    }

    private var trimmedName: String {
        firstName.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
