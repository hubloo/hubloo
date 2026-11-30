import Foundation
import ServiceSetup

/// A launchd job in memory: register and unregister move its status the way macOS does, and each
/// call is recorded.
final class FakeInstaller: ServiceInstaller, @unchecked Sendable {
    enum Call: Equatable {
        case register
        case unregister
    }

    private let lock = NSLock()
    private var current: ServiceStatus
    private var log: [Call] = []
    /// The status a successful register leaves.
    var statusAfterRegister: ServiceStatus = .enabled
    /// The error register throws, after moving to statusAfterRegister.
    var registerError: (any Error)?
    /// The status unregister leaves, even when it throws.
    var statusAfterUnregister: ServiceStatus = .notRegistered
    /// The error unregister throws, after moving to statusAfterUnregister.
    var unregisterError: (any Error)?

    init(status: ServiceStatus) {
        current = status
    }

    var status: ServiceStatus {
        lock.withLock { current }
    }

    var calls: [Call] {
        lock.withLock { log }
    }

    func set(_ status: ServiceStatus) {
        lock.withLock { current = status }
    }

    func register() throws {
        try lock.withLock {
            log.append(.register)
            current = statusAfterRegister
            if let registerError { throw registerError }
        }
    }

    func unregister() async throws {
        try lock.withLock {
            log.append(.unregister)
            current = statusAfterUnregister
            if let unregisterError { throw unregisterError }
        }
    }
}

/// Registrations in memory.
final class FakeRecord: RegistrationRecord, @unchecked Sendable {
    private let lock = NSLock()
    private var builds: [String: String]

    init(_ builds: [String: String] = [:]) {
        self.builds = builds
    }

    func registeredBuild(of label: String) -> String? {
        lock.withLock { builds[label] }
    }

    func record(_ build: String, for label: String) {
        lock.withLock { builds[label] = build }
    }
}

struct FakeError: LocalizedError {
    var errorDescription: String? { "refused" }
}
