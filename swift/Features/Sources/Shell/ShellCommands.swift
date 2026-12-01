import DesignSystem
import FeatureCore
import Kit
import SwiftUI

/// ShellCommands are the menu commands of the window, bound to the shortcuts of `AppShortcut`: a new
/// session in the File menu; the inspector shown or hidden and the zoom in the View menu; the
/// search, the steps through the sidebar and the commands of the chat in the Session menu. The
/// commands of the chat are listed without their keys, which the chat reads itself, and enabled only
/// while the chat in front can run them; those of the zoom while they would change it.
public struct ShellCommands: Commands {
    let navigation: Navigation
    let zoom: InterfaceZoom
    @FocusedValue(\.chatKeyCommands) private var focusedChat
    @FocusedValue(\.chatDockCommands) private var dock
    @FocusedValue(\.inspectorCommand) private var inspector

    /// ShellCommands drive navigation and zoom.
    public init(navigation: Navigation, zoom: InterfaceZoom) {
        self.navigation = navigation
        self.zoom = zoom
    }

    public var body: some Commands {
        CommandGroup(replacing: .newItem) {
            item(.newSession)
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
            ForEach(AppShortcut.shortcuts(in: .chat)) { item($0) }
        }
    }

    private func item(_ shortcut: AppShortcut) -> some View {
        let action = action(for: shortcut)
        return Button(title(of: shortcut)) { action?() }
            .keyboardShortcut(shortcut.keyboardShortcut)
            .disabled(action == nil)
    }

    /// title is what the menu item of shortcut says: the inspector says whether a click hides or
    /// shows it, as the menus of the Mac do.
    private func title(of shortcut: AppShortcut) -> String {
        shortcut == .toggleInspector ? InspectorToggle.menuTitle(isShown: inspector?.isShown ?? true) : shortcut.title
    }

    private func action(for shortcut: AppShortcut) -> (@MainActor () -> Void)? {
        switch shortcut {
        case .newSession: { navigation.startNewSession() }
        case .search: { navigation.focusSearch() }
        case .previousSession: { navigation.step(.previous) }
        case .nextSession: { navigation.step(.next) }
        case .toggleInspector: inspector.flatMap { $0.isEnabled ? $0.toggle : nil }
        case .actualSize, .zoomIn, .zoomOut: zoom.command(for: shortcut)
        case .stop, .rewind, .validate, .cycleMode:
            (focusedChat ?? ChatKeyCommands()).merging(dock).command(for: shortcut)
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
