import FeatureCore
import Foundation
import Kit
import Observation

/// GitHubDeviceCode is what the user types on GitHub to authorize the app, and where.
public struct GitHubDeviceCode: Sendable, Equatable {
    /// userCode is the code to type.
    public let userCode: String
    /// verificationURI is the page of GitHub where it is typed.
    public let verificationURI: URL

    /// GitHubDeviceCode is the code userCode, typed at verificationURI.
    public init(userCode: String, verificationURI: URL) {
        self.userCode = userCode
        self.verificationURI = verificationURI
    }
}

/// GitHubConnector runs the device flow of GitHub, so the settings can be tested without network.
public protocol GitHubConnector: Sendable {
    /// start asks GitHub for the code to show to the user.
    func start() async throws -> GitHubDeviceCode
    /// authorize waits until the user typed the code of the last start, and returns their login.
    func authorize() async throws -> String
    /// disconnect forgets the token of this device.
    func disconnect() async throws
}

/// GitHubLoginConnector runs the device flow through a GitHubLogin, keeping the challenge between the
/// two steps.
public actor GitHubLoginConnector: GitHubConnector {
    private let login: GitHubLogin
    private var challenge: GitHubDeviceChallenge?

    /// GitHubLoginConnector connects through login.
    public init(login: GitHubLogin) {
        self.login = login
    }

    public func start() async throws -> GitHubDeviceCode {
        let challenge = try await login.start()
        self.challenge = challenge
        return GitHubDeviceCode(userCode: challenge.userCode, verificationURI: challenge.verificationURI)
    }

    public func authorize() async throws -> String {
        guard let challenge else { throw GitHubAuthError.missingClientID }
        defer { self.challenge = nil }
        return try await login.connect(challenge).login
    }

    public func disconnect() async throws {
        try await login.disconnect()
    }
}

/// GitHubConnectionModel connects and disconnects the GitHub account of the user, and records its
/// login in the settings.
@MainActor @Observable
public final class GitHubConnectionModel {
    /// Phase is where the connection stands.
    public enum Phase: Equatable, Sendable {
        /// idle waits for the user.
        case idle
        /// starting asks GitHub for a code.
        case starting
        /// waiting shows the code until the user types it on GitHub.
        case waiting(GitHubDeviceCode)
        /// failed says the last attempt failed.
        case failed
    }

    /// phase is where the connection stands.
    public private(set) var phase = Phase.idle

    @ObservationIgnored private let connector: any GitHubConnector

    /// GitHubConnectionModel connects through connector.
    public init(connector: any GitHubConnector) {
        self.connector = connector
    }

    /// connect runs the device flow and records the login in settings; cancelling the task that runs
    /// it gives up.
    public func connect(in settings: SettingsModel) async {
        phase = .starting
        do {
            let code = try await connector.start()
            phase = .waiting(code)
            let login = try await connector.authorize()
            try settings.update { $0.integrations.gitHubLogin = login }
            phase = .idle
        } catch is CancellationError {
            phase = .idle
        } catch {
            phase = Task.isCancelled ? .idle : .failed
        }
    }

    /// disconnect forgets the token and the login.
    public func disconnect(in settings: SettingsModel) async {
        do {
            try await connector.disconnect()
            try settings.update { $0.integrations.gitHubLogin = nil }
            phase = .idle
        } catch {
            phase = .failed
        }
    }
}
