import DesignSystem
import FeatureCore
import Kit
import SwiftUI

/// ProfileSection edits the first name and the color of the avatar of the user. The onboarding asks
/// for a first name, so a blank one is never saved: the field keeps what is typed, and gives the
/// saved name back once the user submits it blank or leaves.
struct ProfileSection: View {
    @Environment(SettingsModel.self) private var settings
    @State private var firstName: String?

    var body: some View {
        let avatarColor = settings.binding(\.profile.avatarColor)
        HStack(spacing: Spacing.l) {
            Avatar(name: settings.settings.profile.firstName, color: avatarColor.wrappedValue, size: Size.largeAvatar)
            Text(settings.settings.profile.firstName)
                .textStyle(.heading)
        }
        SettingsGroup {
            SettingsRow(String(localized: "First name", bundle: #bundle)) {
                InputField(String(localized: "First name", bundle: #bundle), text: firstNameField)
                    .frame(width: Size.field)
                    .onSubmit { firstName = nil }
                    .onDisappear { firstName = nil }
            }
            SettingsRow(String(localized: "Background", bundle: #bundle)) {
                HStack(spacing: Spacing.s) {
                    ForEach(AvatarColor.allCases, id: \.self) { color in
                        ColorSwatch(color.color, label: color.title, isSelected: color == avatarColor.wrappedValue) {
                            avatarColor.wrappedValue = color
                        }
                    }
                }
            }
        }
    }

    /// firstNameField shows what is typed, the saved name until then, and saves every name that is
    /// not blank.
    private var firstNameField: Binding<String> {
        Binding(
            get: { firstName ?? settings.settings.profile.firstName },
            set: { typed in
                firstName = typed
                settings.saveFirstName(typed)
            })
    }
}

extension SettingsModel {
    /// saveFirstName saves typed as the first name, trimmed; a blank one is left unsaved. A name the
    /// store refuses leaves the profile as it was.
    func saveFirstName(_ typed: String) {
        let name = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name != settings.profile.firstName else { return }
        try? update { $0.profile.firstName = name }
    }
}

#Preview("Light") { VStack(alignment: .leading) { ProfileSection() }.padding(Spacing.l).previewEnvironment(.light) }

#Preview("Dark") { VStack(alignment: .leading) { ProfileSection() }.padding(Spacing.l).previewEnvironment(.dark) }
