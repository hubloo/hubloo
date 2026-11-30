import Foundation
import ServiceManagement

/// ServiceStatus is where macOS stands with something the app declared to launchd.
public enum ServiceStatus: Sendable, Hashable {
    /// Never registered, or unregistered since.
    case notRegistered
    /// Registered and allowed to run.
    case enabled
    /// Registered, but the user has to allow it in System Settings before it runs.
    case requiresApproval
    /// macOS finds nothing to register, or has not looked at it yet.
    case notFound
}

/// ServiceInstaller declares one launchd job of the app to macOS: the service of this Mac, or the
/// app itself as a login item.
public protocol ServiceInstaller: Sendable {
    /// The status of the job.
    var status: ServiceStatus { get }
    /// Registers the job; launchd starts it as soon as it may run.
    func register() throws
    /// Unregisters the job, stopping it if it runs.
    func unregister() async throws
}

/// SMAppServiceInstaller is a ServiceInstaller over ServiceManagement.
public struct SMAppServiceInstaller: ServiceInstaller {
    private let service: Service

    /// The LaunchAgent of the app named plistName, in Contents/Library/LaunchAgents.
    public static func agent(plistName: String) -> SMAppServiceInstaller {
        SMAppServiceInstaller(service: Service(SMAppService.agent(plistName: plistName)))
    }

    /// The app itself, opened at login.
    public static var mainApp: SMAppServiceInstaller {
        SMAppServiceInstaller(service: Service(SMAppService.mainApp))
    }

    public var status: ServiceStatus {
        switch service.value.status {
        case .enabled: .enabled
        case .requiresApproval: .requiresApproval
        case .notRegistered: .notRegistered
        case .notFound: .notFound
        @unknown default: .notFound
        }
    }

    public func register() throws {
        try service.value.register()
    }

    public func unregister() async throws {
        try await service.value.unregister()
    }

    /// Opens the Login Items of System Settings, where the user allows the service.
    @MainActor public static func openSystemSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }

    /// Carries an SMAppService across actors: it holds no state of its own, launchd does.
    private struct Service: @unchecked Sendable {
        let value: SMAppService

        init(_ value: SMAppService) {
            self.value = value
        }
    }
}
