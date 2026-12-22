import DesignSystem
import FeatureCore
import SwiftUI

/// InspectorToggle is the button at the end of the header row that hides the inspector and shows it
/// again: the twin of the "+" at the other end of the row. It stays where it is either way, so the
/// click that hid the inspector brings it back, and looks the same either way: once the inspector is
/// hidden, the filled button lies over the corner of the card of the chat. Where chats side by side
/// leave the inspector no room, which the screen cannot give it, the button is disabled and says why.
/// Beside the page of a task, it hides and shows its small chat, whose card it lies on.
struct InspectorToggle: View {
    let isShown: Bool
    var isEnabled = true
    var isTaskChat = false
    let toggle: () -> Void

    var body: some View {
        SquareIconButton(
            .inspector, help: Self.help(isShown: isShown, isEnabled: isEnabled, isTaskChat: isTaskChat),
            isOnCard: !isShown || isTaskChat, action: toggle
        )
        .disabled(!isEnabled)
        .titleBarControl()
        .layoutMark(.inspectorToggle)
    }

    /// help is the tooltip and the accessibility label of the button: what a click does, with its
    /// shortcut, or why it does nothing.
    static func help(isShown: Bool, isEnabled: Bool = true, isTaskChat: Bool = false) -> String {
        let shortcut = AppShortcut.toggleInspector.label
        guard isEnabled else {
            return isTaskChat
                ? String(localized: "No room for the chat beside this page", bundle: #bundle)
                : String(localized: "No room for the inspector beside these chats", bundle: #bundle)
        }
        if isTaskChat {
            return isShown
                ? String(localized: "Hide chat (\(shortcut))", bundle: #bundle)
                : String(localized: "Show chat (\(shortcut))", bundle: #bundle)
        }
        return isShown
            ? String(localized: "Hide inspector (\(shortcut))", bundle: #bundle)
            : String(localized: "Show inspector (\(shortcut))", bundle: #bundle)
    }

    /// menuTitle is the item of the View menu: what it does.
    static func menuTitle(isShown: Bool, isTaskChat: Bool = false) -> String {
        if isTaskChat {
            return isShown
                ? String(localized: "Hide Chat", bundle: #bundle) : String(localized: "Show Chat", bundle: #bundle)
        }
        return isShown
            ? String(localized: "Hide Inspector", bundle: #bundle)
            : String(localized: "Show Inspector", bundle: #bundle)
    }
}
