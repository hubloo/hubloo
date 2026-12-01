import AppKit
import FeatureCore
import Kit
import ServiceSetup
import Shell

/// The delegate of the app: it installs and watches the service of this Mac from the launch, sends
/// the notifications of its sessions, and keeps the app running when its window closes.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    /// The name of the LaunchAgent of the service, in Contents/Library/LaunchAgents.
    static let agentPlist = "com.hubloo.service.plist"

    /// The store, the settings, the secrets and the session in focus, one for the whole app.
    let services = AppServices()

    /// The service of this Mac, as the window and the menu show it.
    let monitor = ServiceMonitor(
        setup: ServiceSetup(
            installer: SMAppServiceInstaller.agent(plistName: agentPlist),
            record: UserDefaultsRegistrationRecord(),
            build: { Bundle.main.serviceBuild }),
        diagnose: { UnixSocketTransport.localMachine.untrustedReason },
        sleep: SystemClock.sleep,
        probe: { await MachineIdentity.localMachine() })

    /// The updates of the app.
    let updater = Updater()

    /// The shortcuts pressed with another key than the one their menu item binds: ⌘= zooms in.
    private lazy var shortcutAliases = ShortcutAliases { [services] in services.zoom.command(for: $0) }

    private var monitoring: Task<Void, Never>?
    private var observingSettings: Task<Void, Never>?
    private var keepingOrder: Task<Void, Never>?
    private var keepingGroups: Task<Void, Never>?
    private var notifying: Task<Void, Never>?
    private var terminationAllowed = false

    func applicationWillFinishLaunching(_ notification: Notification) {
        // Each window of the app is one of a kind: none is ever a tab, so no window draws a tab bar,
        // and the View menu loses its tab items.
        NSWindow.allowsAutomaticWindowTabbing = false
        // Before the launch ends, so that a click on a notification that launched the app reaches it.
        services.notifications.install()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        LoginItem(
            installer: SMAppServiceInstaller.mainApp, record: UserDefaultsRegistrationRecord(),
            build: Bundle.main.appBuild
        )
        .enableOnce()
        monitor.signals = { [services] in
            ServiceSignals(
                streamLive: services.store.connectionStates.values.contains(.live), active: NSApp.isActive)
        }
        monitoring = Task { [monitor] in await monitor.run() }
        Task { [services] in await services.prepare() }
        observingSettings = Task { [services] in await services.settings.observe() }
        keepingOrder = Task { [services] in
            await ManualOrderKeeper.run(store: services.store, settings: services.settings)
        }
        keepingGroups = Task { [services] in
            await ChatGroupKeeper.run(store: services.store, navigation: services.navigation)
        }
        notifying = Task { [services] in await services.notifications.run() }
        shortcutAliases.start()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        // The user comes back from System Settings, where the service may have been allowed.
        monitor.setup.refresh()
    }

    /// Lets the store write what its cache lacks before the app quits, for a second at most: the
    /// store writes its changes on its own a second after they happen, so little is ever left.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        Task { [services] in
            await services.store.flushCache()
            self.allowTermination(sender)
        }
        Task {
            try? await SystemClock.sleep(.seconds(1))
            self.allowTermination(sender)
        }
        return .terminateLater
    }

    /// Lets the app quit, once, whichever of the flush and its deadline comes first.
    private func allowTermination(_ sender: NSApplication) {
        guard !terminationAllowed else { return }
        terminationAllowed = true
        sender.reply(toApplicationShouldTerminate: true)
    }

    func applicationWillTerminate(_ notification: Notification) {
        monitoring?.cancel()
        observingSettings?.cancel()
        keepingOrder?.cancel()
        keepingGroups?.cancel()
        notifying?.cancel()
    }
}

extension MachineIdentity {
    /// The identity the service of this Mac gives, or nil while it does not answer.
    static func localMachine() async -> MachineIdentity? {
        guard let machine = try? await ServiceClient(transport: UnixSocketTransport.localMachine).machine() else {
            return nil
        }
        return MachineIdentity(name: machine.name, version: machine.version)
    }
}

extension Bundle {
    /// The version of the app, such as "0.1.0 (1)".
    var appBuild: String {
        let version = object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let build = object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        return "\(version) (\(build))"
    }

    /// The build of the service embedded in the app, told by the code of the helpers in
    /// Contents/Helpers, so that a rebuilt service counts as another build.
    var serviceBuild: String {
        let helpers = bundleURL.appending(path: "Contents/Helpers")
        return ServiceBuild.describe(
            appPath: bundlePath, version: appBuild,
            helpers: [helpers.appending(path: "hubloo"), helpers.appending(path: "hubloo-runner")])
    }
}
