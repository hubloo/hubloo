import Foundation

/// LoginItem opens the app at login: registered once, on the first launch, so that a user who
/// removes it from System Settings is not overruled at the next launch.
@MainActor
public struct LoginItem {
    /// The label the registration of the app is recorded under.
    public static let label = "com.hubloo.app"

    private let installer: any ServiceInstaller
    private let record: any RegistrationRecord
    private let build: String

    /// A login item registering the app through installer.
    public init(installer: any ServiceInstaller, record: any RegistrationRecord, build: String) {
        self.installer = installer
        self.record = record
        self.build = build
    }

    /// Registers the app as a login item, unless it was done before.
    public func enableOnce() {
        guard record.registeredBuild(of: Self.label) == nil else { return }
        if installer.status != .enabled {
            try? installer.register()
        }
        if [.enabled, .requiresApproval].contains(installer.status) {
            record.record(build, for: Self.label)
        }
    }
}
