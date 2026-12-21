import DesignSystem
import ServiceSetup
import SettingsScreen
import Shell
import SwiftUI

/// The app: the main window, the settings window, and a small menu in the menu bar that keeps the
/// app reachable once the window is closed, which a scratch instance leaves out of the menu bar of
/// the user. The app menu and the menu bar menu check for updates.
@main
struct HublooApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        Window(Text(verbatim: "Hubloo"), id: HomeView.windowID) {
            HomeView()
                .environment(delegate.monitor)
                .environment(delegate.services)
                .environment(delegate.services.store)
                .environment(delegate.services.settings)
                .environment(delegate.services.navigation)
                .environment(delegate.services.machines)
                .environment(\.pinnedKeys, delegate.services.machines)
        }
        .windowStyle(.hiddenTitleBar)
        // The window holds the empty unified toolbar the main window installs: a header row that
        // centres the traffic lights.
        .windowToolbarStyle(.unified(showsTitle: false))
        .defaultSize(width: Size.windowWidth, height: Size.windowHeight)
        .commands {
            ShellCommands(
                navigation: delegate.services.navigation, zoom: delegate.services.zoom,
                settings: delegate.services.settings)
            CommandGroup(after: .appInfo) {
                CheckForUpdatesButton(updater: delegate.updater)
            }
        }
        // A click on a notification opens the window through the link of its session.
        .handlesExternalEvents(matching: ["session"])

        Settings {
            if let secrets = delegate.services.secrets {
                SettingsView(
                    secrets: secrets.store, gitHubLogin: secrets.gitHubLogin, machineAccess: secrets.machineAccess
                )
                .environment(delegate.services.store)
                .environment(delegate.services.settings)
                .environment(delegate.services.machines)
                .environment(\.pinnedKeys, delegate.services.machines)
                .environment(delegate.services.keyChange)
                .appearance(of: delegate.services.settings.settings)
            }
        }
        .windowStyle(.hiddenTitleBar)
        .windowToolbarStyle(.unified(showsTitle: false))

        MenuBarExtra(isInserted: .constant(delegate.scratch == nil)) {
            StatusMenu(updater: delegate.updater)
                .environment(delegate.monitor)
        } label: {
            Label {
                Text(verbatim: "Hubloo")
            } icon: {
                // The head of the robot of the icon, a template the menu bar colors to its
                // appearance.
                Image(.menuBarMark)
            }
        }
    }
}
