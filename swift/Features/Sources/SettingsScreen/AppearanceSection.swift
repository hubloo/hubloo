import DesignSystem
import FeatureCore
import Kit
import SwiftUI

/// AppearanceSection edits how the app looks.
struct AppearanceSection: View {
    @Environment(SettingsModel.self) private var settings

    var body: some View {
        SettingsGroup {
            SettingsRow(String(localized: "Theme", bundle: #bundle)) {
                SegmentedPicker(
                    String(localized: "Theme", bundle: #bundle), options: AppearanceChoices.themes,
                    selection: AppearanceChoices.id(settings.binding(\.appearance.theme)))
            }
            SettingsRow(String(localized: "Chat text size", bundle: #bundle)) {
                SegmentedPicker(
                    String(localized: "Chat text size", bundle: #bundle), options: AppearanceChoices.textSizes,
                    selection: AppearanceChoices.id(settings.binding(\.appearance.chatTextSize)))
            }
            SettingsRow(String(localized: "Show the activity line", bundle: #bundle)) {
                SettingsToggle(
                    String(localized: "Show the activity line", bundle: #bundle),
                    isOn: settings.binding(\.appearance.showActivityLine))
            }
            SettingsRow(String(localized: "Show tools and edits", bundle: #bundle)) {
                SettingsToggle(
                    String(localized: "Show tools and edits", bundle: #bundle),
                    isOn: settings.binding(\.appearance.showToolsAndEdits))
            }
            SettingsRow(String(localized: "Animations", bundle: #bundle)) {
                SettingsToggle(
                    String(localized: "Animations", bundle: #bundle), isOn: settings.binding(\.appearance.animations))
            }
        }
    }
}

/// AppearanceChoices are the options of the appearance.
public enum AppearanceChoices {
    /// themes are the options of the theme.
    public static let themes = [
        MenuOption(Appearance.Theme.light.rawValue, title: String(localized: "Light", bundle: #bundle)),
        MenuOption(Appearance.Theme.dark.rawValue, title: String(localized: "Dark", bundle: #bundle)),
        MenuOption(Appearance.Theme.auto.rawValue, title: String(localized: "Auto", bundle: #bundle)),
    ]

    /// textSizes are the options of the size of the text of the chat, letters read alike in every
    /// language.
    public static let textSizes = [
        // swiftlint:disable design_system_text
        MenuOption(Appearance.TextSize.small.rawValue, title: "S"),
        MenuOption(Appearance.TextSize.medium.rawValue, title: "M"),
        MenuOption(Appearance.TextSize.large.rawValue, title: "L"),
        // swiftlint:enable design_system_text
    ]

    /// id reads a choice as the id of its option; an unknown id changes nothing.
    public static func id<Choice: RawRepresentable & Sendable>(_ choice: Binding<Choice>) -> Binding<String>
    where Choice.RawValue == String {
        Binding(
            get: { choice.wrappedValue.rawValue },
            set: { id in Choice(rawValue: id).map { choice.wrappedValue = $0 } })
    }
}

/// ShortcutsSection lists the shortcuts of the app and of the chat, from the table the menu bar binds.
struct ShortcutsSection: View {
    var body: some View {
        ForEach(AppShortcut.Group.allCases, id: \.self) { group in
            SettingsGroup(group.title) {
                ForEach(AppShortcut.shortcuts(in: group)) { shortcut in
                    SettingsRow(shortcut.title) { KeyCap(shortcut.label, spoken: shortcut.spokenLabel) }
                }
            }
        }
    }
}

#Preview("Light") {
    VStack(alignment: .leading) {
        AppearanceSection()
        ShortcutsSection()
    }
    .padding(Spacing.l)
    .previewEnvironment(.light)
}

#Preview("Dark") {
    VStack(alignment: .leading) {
        AppearanceSection()
        ShortcutsSection()
    }
    .padding(Spacing.l)
    .previewEnvironment(.dark)
}
