import DesignSystem
import FeatureCore
import Kit
import SwiftUI

/// OnboardingView welcomes the user on the first launch: a first name, a mascot and its two colors,
/// then "Get started" saves them into the profile.
public struct OnboardingView: View {
    @State private var model = OnboardingModel()
    @Environment(SettingsModel.self) private var settings
    @Environment(\.theme) private var theme

    /// OnboardingView builds the profile of the settings of the environment.
    public init() {}

    public var body: some View {
        VStack(spacing: 0) {
            MascotAvatar(model.avatar, size: Size.welcomeAvatar)
                .padding(.bottom, Spacing.m)
            Text("Welcome", bundle: #bundle)
                .textStyle(.title)
                .padding(.bottom, Spacing.xxs)
            Text("Two seconds to make it yours, and off you go.", bundle: #bundle)
                .textStyle(.text, tone: .secondary)
                .padding(.bottom, Spacing.xl)
            VStack(alignment: .leading, spacing: 0) {
                label(LocalizedStringResource("Your first name", bundle: #bundle))
                InputField(String(localized: "First name", bundle: #bundle), text: $model.firstName, style: .onCard)
                    .onSubmit(start)
                    .padding(.bottom, Spacing.xl)
                label(LocalizedStringResource("Your mascot", bundle: #bundle))
                HStack(spacing: Spacing.sm) {
                    ForEach(Mascot.allCases, id: \.self) { mascot in
                        MascotTile(
                            MascotStyle(mascot: mascot, background: model.avatar.background, color: model.avatar.color),
                            isSelected: mascot == model.avatar.mascot
                        ) { model.pick(mascot: mascot) }
                    }
                }
                .padding(.bottom, Spacing.l)
                label(LocalizedStringResource("Background", bundle: #bundle))
                HStack(spacing: Spacing.m) {
                    ForEach(MascotBackground.allCases, id: \.self) { background in
                        ColorSwatch(
                            background.color, label: background.title, isSelected: background == model.avatar.background
                        ) { model.pick(background: background) }
                    }
                }
                .padding(.bottom, Spacing.l)
                label(LocalizedStringResource("Mascot", bundle: #bundle))
                HStack(spacing: Spacing.m) {
                    ForEach(MascotColor.allCases, id: \.self) { color in
                        ColorSwatch(
                            color.color, label: color.title, isSelected: color == model.avatar.color,
                            isEnabled: model.canPick(color: color)
                        ) { model.pick(color: color) }
                    }
                }
                .padding(.bottom, Spacing.xl)
            }
            PrimaryButton(String(localized: "Get started", bundle: #bundle), isEnabled: model.canStart, action: start)
        }
        .padding(.top, Spacing.xl + Spacing.sm)
        .padding(.bottom, Spacing.xl)
        .padding(.horizontal, Spacing.xl + Spacing.l)
        .frame(width: Size.onboarding)
        .surface(.card)
        .animation(Motion.quick, value: model.avatar)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(theme.background)
    }

    private func label(_ title: LocalizedStringResource) -> some View {
        Text(title)
            .textStyle(.subtitle, tone: .secondary, weight: .semibold)
            .padding(.bottom, Spacing.s)
    }

    private func start() {
        try? model.start(in: settings)
    }
}

#Preview("Light", traits: .fixedLayout(width: Size.settingsWidth, height: Size.windowHeight)) {
    OnboardingView().previewEnvironment(.light, settings: PreviewFixtures.settingsModel(firstName: ""))
}

#Preview("Dark", traits: .fixedLayout(width: Size.settingsWidth, height: Size.windowHeight)) {
    OnboardingView().previewEnvironment(.dark, settings: PreviewFixtures.settingsModel(firstName: ""))
}
