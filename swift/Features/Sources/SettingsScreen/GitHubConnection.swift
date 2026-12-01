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

    /// opensInBrowser tells whether the app may open verificationURI by itself: a page of GitHub.
    /// Any other address is only shown, for the user to judge.
    public var opensInBrowser: Bool { GitHubDeviceFlow.isVerificationPage(verificationURI) }
}

/// GitHubConnector runs the device flow of GitHub, so the settings can be tested without network.
public protocol GitHubConnector: Sendable {
    /// start asks GitHub for the code to show to the user.
    func start() async throws -> GitHubDeviceCode
    /// authorize waits until the user typed the code of the last start, and returns their login.
    func authorize() async throws -> String
    /// disconnect forgets the token, on every device the iCloud Keychain shares it with.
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

/// GitHubRowContent is what the GitHub row of the integrations offers.
enum GitHubRowContent: Equatable {
    /// notConfigured says this build was made without the client id of the OAuth App, so it cannot
    /// log in to GitHub.
    case notConfigured
    /// connected shows the login of the account, with a button to disconnect it when this build
    /// can log in again.
    case connected(login: String, canDisconnect: Bool)
    /// connecting offers to give up the device flow under way.
    case connecting
    /// disconnected offers to connect an account.
    case disconnected

    /// notConfiguredTitle is what the row says in place of a button when the build cannot log in.
    static var notConfiguredTitle: String { String(localized: "Not set up in this build", bundle: #bundle) }
    /// notConfiguredDetail says what is missing and what does not work without it.
    static var notConfiguredDetail: String {
        String(
            localized: """
                This build of Hubloo was made without the id of its GitHub app: signing in to GitHub, \
                following pull requests and checks, and archiving on merge are unavailable.
                """,
            bundle: #bundle)
    }

    /// GitHubRowContent is what the row offers for the login of the settings and the phase of the
    /// connection; phase is nil when the build has no client id.
    init(login: String?, phase: GitHubConnectionModel.Phase?) {
        if let login {
            self = .connected(login: login, canDisconnect: phase != nil)
            return
        }
        switch phase {
        case nil: self = .notConfigured
        case .starting, .waiting: self = .connecting
        case .idle, .failed: self = .disconnected
        }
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
