import Foundation
import Kit

/// ToolsAndEditsCommand is the item of the View menu that hides the work of the agent in every chat,
/// its tools, the files it changes, its sub-agents and its messages to them, and shows it again. It
/// turns the setting of the appearance itself, so the menu and the settings never disagree, and
/// iCloud carries the choice to the other devices as it carries the setting.
enum ToolsAndEditsCommand {
    /// menuTitle is the item of the View menu: what a click does.
    static func menuTitle(isShown: Bool) -> String {
        isShown
            ? String(localized: "Hide Tools and Edits", bundle: #bundle)
            : String(localized: "Show Tools and Edits", bundle: #bundle)
    }

    /// isShown tells whether the chats show the work of the agent.
    @MainActor static func isShown(in settings: SettingsModel) -> Bool {
        settings.settings.appearance.showToolsAndEdits
    }

    /// toggle hides the work of the agent where the chats show it, and shows it where they hide it,
    /// as the setting stands when the command runs: two presses before the menu updates come back
    /// to where they started. A change the store refuses leaves the setting as it was.
    @MainActor static func toggle(_ settings: SettingsModel) {
        try? settings.update { $0.appearance.showToolsAndEdits.toggle() }
    }
}
