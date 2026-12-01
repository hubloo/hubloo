import Foundation

/// GitHubDeviceChallenge is what the user needs to authorize the app on GitHub: a code to type on a
/// page of GitHub. Its descriptions and mirror leave out the device code.
public struct GitHubDeviceChallenge: Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible,
    CustomReflectable
{
    /// The code the user types on the verification page.
    public let userCode: String
    /// The page of GitHub where the user types the code.
    public let verificationURI: URL
    /// How long to wait between two polls of the token endpoint.
    public let interval: Duration
    /// How long the code stays valid.
    public let expiresIn: Duration
    /// The secret half of the challenge, sent only to the token endpoint; never shown.
    let deviceCode: String
    /// When the code stops being valid, on the clock of the flow that issued it.
    let expiresAt: ContinuousClock.Instant

    /// description shows the code for the user and where to type it, never the device code.
    public var description: String {
        "GitHubDeviceChallenge(userCode: \(userCode), verificationURI: \(verificationURI), deviceCode: <redacted>)"
    }

    /// debugDescription is description: the device code stays out of debug output too.
    public var debugDescription: String { description }

    /// customMirror lists the public fields only, so dump and the debugger never show the device code.
    public var customMirror: Mirror {
        Mirror(
            self,
            children: [
                "userCode": userCode, "verificationURI": verificationURI, "interval": interval,
                "expiresIn": expiresIn,
            ])
    }
}

/// GitHubToken is a user access token of the OAuth App. OAuth Apps issue tokens that never expire, so
/// there is nothing to refresh and several services holding the same token never race to rotate
/// it. Its descriptions and mirror never show the value.
public struct GitHubToken: Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible,
    CustomReflectable
{
    /// The secret itself, to send as a bearer token and to keep in a SecretStore.
    public let value: String

    /// Wraps value.
    public init(_ value: String) {
        self.value = value
    }

    /// description hides the value.
    public var description: String { "GitHubToken(<redacted>)" }

    /// debugDescription hides the value.
    public var debugDescription: String { description }

    /// customMirror has no children, so dump and the debugger never show the value.
    public var customMirror: Mirror { Mirror(self, children: [:]) }
}

/// GitHubAuthError is what can end a GitHub login without a token.
public enum GitHubAuthError: Error, Equatable {
    /// No client id is configured: the OAuth App of Hubloo is not set up in this build.
    case missingClientID
    /// The user refused the authorization on GitHub.
    case accessDenied
    /// The code expired before the user authorized it; the flow has to start again.
    case expired
    /// GitHub answered with a status other than success.
    case unexpectedStatus(Int)
    /// GitHub answered something that is not the expected JSON.
    case malformedResponse
    /// GitHub answered an error this flow does not know, with its code.
    case github(String)
}

/// GitHubDeviceFlow logs a user in to GitHub with the device flow of the OAuth App of Hubloo: the app
/// shows a code, the user types it on GitHub, and the flow polls until GitHub gives a token.
public actor GitHubDeviceFlow {
    /// The public site of GitHub, which serves the device and token endpoints.
    public static let gitHubURL = URL(string: "https://github.com")!

    /// The scopes the flow asks for, as the connector of the service declares them. OAuth has no
    /// read-only scope for private repositories: repo is the narrowest that lets the service read
    /// their pull requests and checks, those of the organizations of the user included. It grants
    /// writing too; Hubloo only reads.
    public static let scopes = ["repo"]

    /// isVerificationPage tells whether url is a page of GitHub the app may open by itself: https on
    /// github.com, with no user nor port.
    public static func isVerificationPage(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "https" && url.host()?.lowercased() == "github.com" && url.user() == nil
            && url.port == nil
    }
    /// The REST API of GitHub.
    public static let apiURL = URL(string: "https://api.github.com")!

    private static let grantType = "urn:ietf:params:oauth:grant-type:device_code"
    private static let slowDownPenalty = Duration.seconds(5)

    private let clientID: String
    private let scopes: [String]
    private let client: any WebClient
    private let webURL: URL
    private let apiURL: URL
    private let sleep: @Sendable (Duration) async throws -> Void
    private let now: @Sendable () -> ContinuousClock.Instant

    /// Creates a flow for the OAuth App whose client id is clientID, asking for scopes. An empty
    /// client id makes every login fail with ``GitHubAuthError/missingClientID``. sleep waits between
    /// two polls and must throw when the task is cancelled; now tells the time the code expires
    /// against.
    public init(
        clientID: String = "",
        scopes: [String] = GitHubDeviceFlow.scopes,
        client: any WebClient = URLSessionWebClient(),
        webURL: URL = GitHubDeviceFlow.gitHubURL,
        apiURL: URL = GitHubDeviceFlow.apiURL,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        now: @escaping @Sendable () -> ContinuousClock.Instant = { .now }
    ) {
        self.clientID = clientID
        self.scopes = scopes
        self.client = client
        self.webURL = webURL
        self.apiURL = apiURL
        self.sleep = sleep
        self.now = now
    }

    /// Asks GitHub for a code to show to the user.
    public func start() async throws -> GitHubDeviceChallenge {
        guard !clientID.isEmpty else { throw GitHubAuthError.missingClientID }
        let issuedAt = now()
        let answer: DeviceCodeAnswer = try await post(
            "login/device/code", form: ["client_id": clientID, "scope": scopes.joined(separator: " ")])
        guard let uri = URL(string: answer.verificationURI) else { throw GitHubAuthError.malformedResponse }
        let expiresIn = Duration.seconds(answer.expiresIn)
        return GitHubDeviceChallenge(
            userCode: answer.userCode, verificationURI: uri, interval: .seconds(answer.interval),
            expiresIn: expiresIn, deviceCode: answer.deviceCode, expiresAt: issuedAt + expiresIn)
    }

    /// Polls GitHub until the user authorizes challenge and returns the token. It stops with an
    /// error when the user refuses or the code expires, and with CancellationError when the task
    /// is cancelled, even in the middle of a request. The account is read apart, with
    /// ``account(token:)``, so a failure there never loses a token GitHub will not issue again.
    public func authorize(_ challenge: GitHubDeviceChallenge) async throws -> GitHubToken {
        guard !clientID.isEmpty else { throw GitHubAuthError.missingClientID }
        var interval = challenge.interval
        while true {
            if now() >= challenge.expiresAt { throw GitHubAuthError.expired }
            try await sleep(interval)
            try Task.checkCancellation()
            let answer: TokenAnswer = try await post(
                "login/oauth/access_token",
                form: ["client_id": clientID, "device_code": challenge.deviceCode, "grant_type": Self.grantType])
            if let token = answer.accessToken { return GitHubToken(token) }
            switch answer.error {
            case "authorization_pending":
                continue
            case "slow_down":
                interval = answer.interval.map { .seconds($0) } ?? interval + Self.slowDownPenalty
            case "expired_token":
                throw GitHubAuthError.expired
            case "access_denied":
                throw GitHubAuthError.accessDenied
            case let code?:
                throw GitHubAuthError.github(code)
            case nil:
                throw GitHubAuthError.malformedResponse
            }
        }
    }

    /// Reads the account token belongs to.
    public func account(token: String) async throws -> GitHubAccount {
        var request = URLRequest(url: apiURL.appending(path: "user"))
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        let (data, response) = try await send(request)
        guard (200..<300).contains(response.statusCode) else {
            throw GitHubAuthError.unexpectedStatus(response.statusCode)
        }
        guard let user = try? JSONDecoder().decode(UserAnswer.self, from: data) else {
            throw GitHubAuthError.malformedResponse
        }
        return GitHubAccount(login: user.login, avatarURL: user.avatarURL.flatMap(URL.init(string:)))
    }

    /// Posts form to path of the site of GitHub, which answers in JSON when asked to.
    private func post<Answer: Decodable>(_ path: String, form: [String: String]) async throws -> Answer {
        var request = URLRequest(url: webURL.appending(path: path))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var components = URLComponents()
        components.queryItems = form.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        request.httpBody = Data((components.percentEncodedQuery ?? "").utf8)
        let (data, response) = try await send(request)
        guard (200..<300).contains(response.statusCode) else {
            throw GitHubAuthError.unexpectedStatus(response.statusCode)
        }
        guard let answer = try? JSONDecoder().decode(Answer.self, from: data) else {
            throw GitHubAuthError.malformedResponse
        }
        return answer
    }

    /// Sends request, reporting a request cut short by the cancellation of the task as
    /// CancellationError rather than the error of the client (URLError.cancelled for URLSession).
    private func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        do {
            return try await client.send(request)
        } catch {
            if Task.isCancelled { throw CancellationError() }
            throw error
        }
    }
}

private struct DeviceCodeAnswer: Decodable {
    let deviceCode: String
    let userCode: String
    let verificationURI: String
    let expiresIn: Int
    let interval: Int

    enum CodingKeys: String, CodingKey {
        case deviceCode = "device_code"
        case userCode = "user_code"
        case verificationURI = "verification_uri"
        case expiresIn = "expires_in"
        case interval
    }
}

/// The token endpoint answers 200 with either a token or an error code.
private struct TokenAnswer: Decodable {
    let accessToken: String?
    let error: String?
    let interval: Int?

    enum CodingKeys: String, CodingKey {
        case accessToken = "access_token"
        case error
        case interval
    }
}

private struct UserAnswer: Decodable {
    let login: String
    let avatarURL: String?

    enum CodingKeys: String, CodingKey {
        case login
        case avatarURL = "avatar_url"
    }
}
