import AppKit
import FeatureCore
import Kit
import ServiceSetup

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
            build: Bundle.main.serviceBuild),
        probe: { await MachineIdentity.localMachine() })

    /// The updates of the app.
    let updater = Updater()

    private var monitoring: Task<Void, Never>?
    private var observingSettings: Task<Void, Never>?
    private var keepingOrder: Task<Void, Never>?
    private lazy var notifications = NotificationController(services: services)
    private var notifying: Task<Void, Never>?

    func applicationWillFinishLaunching(_ notification: Notification) {
        // Before the launch ends, so that a click on a notification that launched the app reaches it.
        notifications.install()
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        // Each window of the app is one of a kind: none is ever a tab, so no window draws a tab bar,
        // and the View menu loses its tab items.
        NSWindow.allowsAutomaticWindowTabbing = false
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        LoginItem(
            installer: SMAppServiceInstaller.mainApp, record: UserDefaultsRegistrationRecord(),
            build: Bundle.main.appBuild
        )
        .enableOnce()
        monitoring = Task { [monitor] in await monitor.run() }
        Task { [services] in await services.prepare() }
        observingSettings = Task { [services] in await services.settings.observe() }
        keepingOrder = Task { [services] in
            await ManualOrderKeeper.run(store: services.store, settings: services.settings)
        }
        notifying = Task { [notifications] in await notifications.run() }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        // The user comes back from System Settings, where the service may have been allowed.
        monitor.setup.refresh()
    }

    func applicationWillTerminate(_ notification: Notification) {
        monitoring?.cancel()
        observingSettings?.cancel()
        keepingOrder?.cancel()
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

    /// The build of the service embedded in the app: where the app lies, since the LaunchAgent
    /// starts the service from there, its version, and the digest of the binaries the embedding
    /// phase wrote, so that a rebuilt service counts as another build.
    var serviceBuild: String {
        let digest = url(forResource: "service-build", withExtension: nil)
            .flatMap { try? String(contentsOf: $0, encoding: .utf8) }
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        return [bundlePath, appBuild, digest].compactMap(\.self).joined(separator: " ")
    }
}
