import DesignSystem
import FeatureCore
import Kit
import SwiftUI

#if os(macOS)
    import AppKit
#endif

/// ShellCommands are the menu commands of the window, bound to the shortcuts of `AppShortcut`: a new
/// session, a new chat beside and Close in the File menu; the inspector shown or hidden, the tools
/// and the edits of the agent shown or hidden in the chats, and the zoom in the View menu; the
/// search, the steps through the sidebar and between the chats side by side, and the commands of the
/// chat in the Session menu. The commands of the chat are listed
/// without their keys, which the chat reads itself, and enabled only while the chat in front can
/// run them; those of the zoom while they would change it. ⌘↑ and ⌘↓ leave a text that holds
/// something its own move to its start and its end, whatever the text. ⌘W takes the active chat out of its group
/// while the main window shows several, and closes the window in front otherwise.
public struct ShellCommands: Commands {
    let navigation: Navigation
    let zoom: InterfaceZoom
    let settings: SettingsModel
    @FocusedValue(\.chatKeyCommands) private var focusedChat
    @FocusedValue(\.chatDockCommands) private var dock
    @FocusedValue(\.inspectorCommand) private var inspector
    @FocusedValue(\.chatColumnCommands) private var columns

    /// ShellCommands drive navigation and zoom, and turn the settings of the app the View menu
    /// shows.
    public init(navigation: Navigation, zoom: InterfaceZoom, settings: SettingsModel) {
        self.navigation = navigation
        self.zoom = zoom
        self.settings = settings
    }

    public var body: some Commands {
        CommandGroup(replacing: .newItem) {
            item(.newSession)
            item(.newChatBeside)
        }
        CommandGroup(replacing: .saveItem) {
            item(.closeChat)
        }
        CommandGroup(after: .sidebar) {
            ForEach(AppShortcut.shortcuts(in: .view).filter { !$0.isZoom }) { item($0) }
            Divider()
            ForEach(AppShortcut.shortcuts(in: .view).filter(\.isZoom)) { item($0) }
        }
        // The toolbar of the window holds no item: nothing to show, hide or customize.
        CommandGroup(replacing: .toolbar) {}
        CommandMenu(Text("Session", bundle: #bundle)) {
            ForEach(AppShortcut.shortcuts(in: .sessions).filter { $0 != .newSession }) { item($0) }
            Divider()
            item(.previousChat)
            item(.nextChat)
            Divider()
            ForEach(AppShortcut.shortcuts(in: .chat)) { item($0) }
        }
    }

    private func item(_ shortcut: AppShortcut) -> some View {
        let action = action(for: shortcut)
        return Button(title(of: shortcut)) { action?() }
            .keyboardShortcut(shortcut.keyboardShortcut)
            .disabled(action == nil)
    }

    /// title is what the menu item of shortcut says: the inspector and the tools say whether a click
    /// hides or shows them, and Close whether it closes a chat or the window, as the menus of the Mac
    /// do.
    private func title(of shortcut: AppShortcut) -> String {
        switch shortcut {
        case .toggleInspector:
            return InspectorToggle.menuTitle(
                isShown: inspector?.isShown ?? true, isTaskChat: inspector?.isTaskChat ?? false)
        case .toggleToolsAndEdits:
            return ToolsAndEditsCommand.menuTitle(isShown: ToolsAndEditsCommand.isShown(in: settings))
        case .closeChat:
            if columns?.closeChat != nil { return String(localized: "Close Chat", bundle: #bundle) }
            return String(localized: "Close", bundle: #bundle)
        default: return shortcut.title
        }
    }

    private func action(for shortcut: AppShortcut) -> (@MainActor () -> Void)? {
        switch shortcut {
        case .newSession: { navigation.startNewSession() }
        case .search: { navigation.focusSearch() }
        case .previousSession, .nextSession:
            navigation.tasks.isShown ? nil : stepSession(shortcut == .previousSession ? .previous : .next)
        case .newChatBeside, .previousChat, .nextChat, .closeChat: columnAction(for: shortcut)
        case .toggleInspector: inspector.flatMap { $0.isEnabled ? $0.toggle : nil }
        case .toggleToolsAndEdits: { [settings] in ToolsAndEditsCommand.toggle(settings) }
        case .actualSize, .zoomIn, .zoomOut: zoom.command(for: shortcut)
        case .stop, .rewind, .validate, .cycleMode:
            (focusedChat ?? ChatKeyCommands()).merging(dock).command(for: shortcut)
        }
    }
}

extension ShellCommands {
    /// columnAction is the action of a shortcut of the chats side by side: ⌘W closes the window in
    /// front where it closes no chat.
    private func columnAction(for shortcut: AppShortcut) -> (@MainActor () -> Void)? {
        switch shortcut {
        case .newChatBeside: columns?.newChatBeside
        case .previousChat: columns?.previousChat
        case .nextChat: columns?.nextChat
        case .closeChat: columns?.closeChat ?? closeWindow
        default: nil
        }
    }

    /// stepSession is ⌘↑ or ⌘↓, decided as the key runs: the text with the focus of the window in
    /// front moves its caret when it holds something, the sidebar steps otherwise (SessionStep).
    private func stepSession(_ direction: Navigation.Direction) -> (@MainActor () -> Void)? {
        let navigation = navigation
        return {
            #if os(macOS)
                SessionStep.run(direction, navigation: navigation, in: NSApp.keyWindow)
            #else
                navigation.step(direction)
            #endif
        }
    }

    /// closeWindow closes the window in front, as ⌘W does on any Mac; nil without one.
    private var closeWindow: (@MainActor () -> Void)? {
        #if os(macOS)
            guard NSApp.keyWindow != nil else { return nil }
            return { NSApp.keyWindow?.performClose(nil) }
        #else
            return nil
        #endif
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
    /// and the zoom of the app, and drops every animation, implicit or explicit, when the user turned
    /// them off or the Mac asks to reduce the motion.
    public func appearance(of settings: AppSettings) -> some View {
        modifier(AppearanceModifier(appearance: settings.appearance))
    }
}

private struct AppearanceModifier: ViewModifier {
    let appearance: Appearance

    func body(content: Content) -> some View {
        content
            .preferredColorScheme(AppearanceScheme.colorScheme(for: appearance.theme))
            .environment(\.readingSize, AppearanceScheme.readingSize(for: appearance.chatTextSize))
            .followingZoom()
            .animationsFollowing(appearance)
    }
}
