import DesignSystem
import FeatureCore
import Kit
import SwiftUI

/// ProfileSection edits the first name and the avatar of the user.
struct ProfileSection: View {
    @Environment(SettingsModel.self) private var settings

    var body: some View {
        let avatar = settings.binding(\.profile.avatar)
        HStack(spacing: Spacing.l) {
            MascotAvatar(avatar.wrappedValue, size: Size.largeAvatar)
            Text(settings.settings.profile.firstName)
                .textStyle(.heading)
        }
        SettingsGroup {
            SettingsRow("Prénom") {
                InputField("Prénom", text: settings.binding(\.profile.firstName)).frame(width: Size.field)
            }
            SettingsRow("Mascotte") {
                OptionMenuButton(
                    Mascot.allCases.map { MenuOption($0.rawValue, title: $0.title) },
                    selection: Binding(
                        get: { avatar.wrappedValue.mascot.rawValue },
                        set: { id in Mascot(rawValue: id).map { avatar.wrappedValue.mascot = $0 } }))
            }
            SettingsRow("Fond") {
                HStack(spacing: Spacing.s) {
                    ForEach(MascotBackground.allCases, id: \.self) { background in
                        ColorSwatch(
                            background.color, label: background.title,
                            isSelected: background == avatar.wrappedValue.background
                        ) { avatar.wrappedValue = avatar.wrappedValue.on(background) }
                    }
                }
            }
            SettingsRow("Mascotte (couleur)") {
                HStack(spacing: Spacing.s) {
                    ForEach(MascotColor.allCases, id: \.self) { color in
                        ColorSwatch(
                            color.color, label: color.title, isSelected: color == avatar.wrappedValue.color,
                            isEnabled: MascotStyle.isLegible(color, on: avatar.wrappedValue.background)
                        ) { avatar.wrappedValue = avatar.wrappedValue.colored(color) }
                    }
                }
            }
        }
    }
}

#Preview("Light") { VStack(alignment: .leading) { ProfileSection() }.padding(Spacing.l).previewEnvironment(.light) }

#Preview("Dark") { VStack(alignment: .leading) { ProfileSection() }.padding(Spacing.l).previewEnvironment(.dark) }
