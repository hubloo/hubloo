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
    /// avatar is the avatar picked so far.
    public private(set) var avatar: MascotStyle

    /// OnboardingModel starts from profile, empty on a first launch.
    public init(profile: Profile = Profile()) {
        firstName = profile.firstName
        avatar = profile.avatar
    }

    /// canStart tells whether the profile has a first name.
    public var canStart: Bool { !trimmedName.isEmpty }

    /// pick selects mascot.
    public func pick(mascot: Mascot) {
        avatar.mascot = mascot
    }

    /// pick selects background; a mascot color that would melt into it is swapped for one that
    /// stands out, so the avatar never ends up invisible.
    public func pick(background: MascotBackground) {
        avatar = avatar.on(background)
    }

    /// pick selects the color of the mascot, unless it would melt into the background.
    public func pick(color: MascotColor) {
        avatar = avatar.colored(color)
    }

    /// canPick tells whether color stands out from the background enough to be picked.
    public func canPick(color: MascotColor) -> Bool {
        MascotStyle.isLegible(color, on: avatar.background)
    }

    /// start saves the first name and the avatar into the profile of settings.
    public func start(in settings: SettingsModel) throws {
        guard canStart else { return }
        let name = trimmedName
        let avatar = avatar
        try settings.update { settings in
            settings.profile.firstName = name
            settings.profile.avatar = avatar
            settings.profile.onboarded = true
        }
    }

    private var trimmedName: String {
        firstName.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
