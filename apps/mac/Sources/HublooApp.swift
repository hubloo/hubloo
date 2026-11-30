import ServiceSetup
import SwiftUI

/// The app: one window, and a small menu in the menu bar that keeps the app reachable once the
/// window is closed.
@main
struct HublooApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        Window("Hubloo", id: HomeView.windowID) {
            HomeView()
                .environment(delegate.monitor)
        }
        MenuBarExtra("Hubloo", systemImage: "point.3.connected.trianglepath.dotted") {
            StatusMenu()
                .environment(delegate.monitor)
        }
    }
}
