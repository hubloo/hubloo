import DesignSystem
import FeatureCore
import Kit
import SwiftUI

/// ShellCommands are the menu commands of the window and their shortcuts: ⌘N for a new session, ⌘K
/// for the search, ⌘↑ and ⌘↓ for the session before or after the open one in the sidebar.
public struct ShellCommands: Commands {
    let navigation: Navigation

    /// ShellCommands drive navigation.
    public init(navigation: Navigation) {
        self.navigation = navigation
    }

    public var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("Nouvelle session") { navigation.startNewSession() }
                .keyboardShortcut("n", modifiers: .command)
        }
        CommandMenu("Session") {
            Button("Rechercher") { navigation.focusSearch() }
                .keyboardShortcut("k", modifiers: .command)
            Divider()
            Button("Session précédente") { navigation.step(.previous) }
                .keyboardShortcut(.upArrow, modifiers: .command)
            Button("Session suivante") { navigation.step(.next) }
                .keyboardShortcut(.downArrow, modifiers: .command)
        }
    }
}

/// AppearanceScheme picks the appearance the windows follow from the settings.
public enum AppearanceScheme {
    /// colorScheme is the forced appearance of theme, nil to follow the Mac.
    public static func colorScheme(for theme: Appearance.Theme) -> ColorScheme? {
        switch theme {
        case .light: .light
        case .dark: .dark
        case .auto: nil
        }
    }

    /// readingSize is the size the conversation is read at, from the size of the text of the chat.
    public static func readingSize(for size: Appearance.TextSize) -> ReadingSize {
        switch size {
        case .small: .small
        case .medium: .medium
        case .large: .large
        }
    }
}

extension View {
    /// appearance makes a window follow the theme and the size of the text of the chat of settings,
    /// and drops every animation, implicit or explicit, when the user turned them off.
    public func appearance(of settings: AppSettings) -> some View {
        preferredColorScheme(AppearanceScheme.colorScheme(for: settings.appearance.theme))
            .environment(\.readingSize, AppearanceScheme.readingSize(for: settings.appearance.chatTextSize))
            .transaction { transaction in
                // Both, so the explicit withAnimation of a view stops too, not only the implicit
                // animations.
                if !settings.appearance.animations {
                    transaction.disablesAnimations = true
                    transaction.animation = nil
                }
            }
    }
}
