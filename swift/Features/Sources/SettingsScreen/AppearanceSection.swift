import DesignSystem
import FeatureCore
import Kit
import SwiftUI

/// AppearanceSection edits how the app looks.
struct AppearanceSection: View {
    @Environment(SettingsModel.self) private var settings

    var body: some View {
        SettingsGroup {
            SettingsRow("Thème") {
                SegmentedPicker(
                    "Thème", options: AppearanceChoices.themes,
                    selection: AppearanceChoices.id(settings.binding(\.appearance.theme)))
            }
            SettingsRow("Taille du texte du chat") {
                SegmentedPicker(
                    "Taille du texte du chat", options: AppearanceChoices.textSizes,
                    selection: AppearanceChoices.id(settings.binding(\.appearance.chatTextSize)))
            }
            SettingsRow("Afficher la ligne d'activité") {
                SettingsToggle("Afficher la ligne d'activité", isOn: settings.binding(\.appearance.showActivityLine))
            }
            SettingsRow("Animations") {
                SettingsToggle("Animations", isOn: settings.binding(\.appearance.animations))
            }
        }
    }
}

/// AppearanceChoices are the options of the appearance.
public enum AppearanceChoices {
    /// themes are the options of the theme.
    public static let themes = [
        MenuOption(Appearance.Theme.light.rawValue, title: "Clair"),
        MenuOption(Appearance.Theme.dark.rawValue, title: "Sombre"),
        MenuOption(Appearance.Theme.auto.rawValue, title: "Auto"),
    ]

    /// textSizes are the options of the size of the text of the chat.
    public static let textSizes = [
        MenuOption(Appearance.TextSize.small.rawValue, title: "S"),
        MenuOption(Appearance.TextSize.medium.rawValue, title: "M"),
        MenuOption(Appearance.TextSize.large.rawValue, title: "L"),
    ]

    /// id reads a choice as the id of its option; an unknown id changes nothing.
    public static func id<Choice: RawRepresentable>(_ choice: Binding<Choice>) -> Binding<String>
    where Choice.RawValue == String {
        Binding(
            get: { choice.wrappedValue.rawValue },
            set: { id in Choice(rawValue: id).map { choice.wrappedValue = $0 } })
    }
}

/// ShortcutsSection lists the shortcuts of the app and of the chat.
struct ShortcutsSection: View {
    var body: some View {
        SettingsGroup("Sessions") {
            SettingsRow("Nouvelle session") { KeyCap("⌘N") }
            SettingsRow("Rechercher") { KeyCap("⌘K") }
            SettingsRow("Session suivante / précédente") { KeyCap("⌘↓ / ⌘↑") }
        }
        SettingsGroup("Dans le chat") {
            SettingsRow("Arrêter Claude / envoyer les messages en attente") { KeyCap("Échap") }
            SettingsRow("Revenir à un message (rewind)") { KeyCap("Échap Échap") }
            SettingsRow("Autoriser / valider") { KeyCap("↩") }
            SettingsRow("Changer de mode") { KeyCap("⇧Tab") }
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
