import Foundation
import Observation

/// ServiceSetup keeps the service of this Mac registered with launchd, for the build embedded in
/// the app.
///
/// launchd keeps running the executable it started: when the app brings another build, the job is
/// unregistered, which stops the old service, then registered again, which starts the new one.
@MainActor
@Observable
public final class ServiceSetup {
    /// State is how far the service is from running.
    public enum State: Equatable, Sendable {
        /// Being registered.
        case installing
        /// Registered, waiting for the user to allow it in System Settings.
        case requiresApproval
        /// Registered and allowed: launchd runs it.
        case enabled
        /// macOS refused the registration, with its reason.
        case failed(String)
    }

    /// The label of the LaunchAgent of the service.
    public static let label = "com.hubloo.service"

    /// Where the service stands.
    public private(set) var state: State = .installing

    private let installer: any ServiceInstaller
    private let record: any RegistrationRecord
    private let build: @Sendable () -> String
    private var failure: String?

    /// A setup registering, with installer, the build of the service embedded in the app, which
    /// build reads anew each time, off the main actor: the helpers may be rebuilt while the app
    /// runs, and reading their signatures takes a while.
    public init(
        installer: any ServiceInstaller, record: any RegistrationRecord,
        build: @escaping @Sendable () -> String
    ) {
        self.installer = installer
        self.record = record
        self.build = build
    }

    /// A setup registering, with installer, a build that never changes.
    public convenience init(installer: any ServiceInstaller, record: any RegistrationRecord, build: String) {
        self.init(installer: installer, record: record) { build }
    }

    /// Whether the app embeds another build than the one registered.
    public var isRebuilt: Bool {
        get async {
            let embedded = await embeddedBuild()
            return record.registeredBuild(of: Self.label) != embedded
        }
    }

    /// Registers the service unless the build embedded in the app is already registered. The build
    /// is read once, after the state says the service is being installed.
    public func install() async {
        startInstalling()
        let build = await embeddedBuild()
        await register(build, again: record.registeredBuild(of: Self.label) != build)
    }

    /// The build embedded in the app, read off the main actor.
    private func embeddedBuild() async -> String {
        let build = build
        return await Task.detached(priority: .utility) { build() }.value
    }

    /// Registers the service again, whatever build is recorded: launchd may hold a job it will
    /// never start, such as one booted out by hand, or one whose launch constraint it failed to
    /// repair after refusing the code of the service, and only a new registration replaces it.
    public func registerAgain() async {
        startInstalling()
        await register(await embeddedBuild(), again: true)
    }

    private func startInstalling() {
        state = .installing
        failure = nil
    }

    private func register(_ build: String, again: Bool) async {
        var stale = false
        do {
            switch installer.status {
            case .enabled, .requiresApproval:
                if again {
                    stale = await !unregister()
                    if !stale { try installer.register() }
                }
            case .notRegistered, .notFound:
                try installer.register()
            }
        } catch {
            failure = error.localizedDescription
        }
        if !stale && Self.registered.contains(installer.status) {
            record.record(build, for: Self.label)
        }
        refresh()
    }

    /// The statuses of a job launchd holds.
    private static let registered: Set<ServiceStatus> = [.enabled, .requiresApproval]

    /// Unregisters the old build, and says whether it is gone. An error is fine when the job went
    /// anyway; when it is still there, the old build keeps running and the next launch tries again.
    private func unregister() async -> Bool {
        do {
            try await installer.unregister()
            return true
        } catch {
            return !Self.registered.contains(installer.status)
        }
    }

    /// Reads the status again, after the user went to System Settings.
    public func refresh() {
        switch installer.status {
        case .enabled: state = .enabled
        case .requiresApproval: state = .requiresApproval
        case .notRegistered, .notFound: state = failure.map(State.failed) ?? .installing
        }
    }
}
