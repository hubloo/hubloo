import Foundation
import Synchronization
import Testing

@testable import Kit

/// A point a fake reaches and then holds until the task is cancelled; the test waits on reached.
final class Checkpoint: Sendable {
    let reached: AsyncStream<Void>
    private let continuation: AsyncStream<Void>.Continuation

    init() {
        (reached, continuation) = AsyncStream.makeStream()
    }

    /// Signals reached, then suspends until the task is cancelled and throws CancellationError.
    func hold() async throws {
        continuation.yield()
        try await Task.sleep(for: .seconds(86_400))
    }
}

/// Answers each path with the next of its scripted answers and records every request.
final class FakeWebClient: WebClient {
    enum Answer {
        case json(Int, String)
        case failure(URLError)
        /// Holds at the checkpoint, then fails as URLSession does when its task is cancelled.
        case untilCancelled(Checkpoint)
    }

    private let answers: Mutex<[String: [Answer]]>
    private let sent = Mutex<[URLRequest]>([])

    init(_ answers: [String: [Answer]]) {
        self.answers = Mutex(answers)
    }

    var requests: [URLRequest] { sent.withLock { $0 } }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        sent.withLock { $0.append(request) }
        let url = try #require(request.url)
        let answer = answers.withLock { answers -> Answer? in
            answers[url.path]?.isEmpty == false ? answers[url.path]?.removeFirst() : nil
        }
        switch try #require(answer, "no answer left for \(url.path)") {
        case .json(let status, let body):
            let response = try #require(
                HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil))
            return (Data(body.utf8), response)
        case .failure(let error):
            throw error
        case .untilCancelled(let checkpoint):
            try? await checkpoint.hold()
            throw URLError(.cancelled)
        }
    }
}

/// A clock that moves only when the flow sleeps or the test advances it, recording every sleep.
final class FakeClock: Sendable {
    private let origin = ContinuousClock.now
    private let state = Mutex<(elapsed: Duration, sleeps: [Duration])>((.zero, []))

    var sleeps: [Duration] { state.withLock { $0.sleeps } }

    func now() -> ContinuousClock.Instant {
        origin + state.withLock { $0.elapsed }
    }

    func advance(by duration: Duration) {
        state.withLock { $0.elapsed += duration }
    }

    func sleep(_ duration: Duration) async throws {
        try Task.checkCancellation()
        state.withLock {
            $0.sleeps.append(duration)
            $0.elapsed += duration
        }
    }
}

let deviceCode = """
    {"device_code":"dev-123","user_code":"ABCD-1234","verification_uri":"https://github.com/login/device",\
    "expires_in":900,"interval":5}
    """
let pending = #"{"error":"authorization_pending"}"#
let slowDown = #"{"error":"slow_down"}"#
let granted = #"{"access_token":"gho_secret","token_type":"bearer","scope":"repo"}"#
let user = #"{"login":"octocat","avatar_url":"https://avatars.githubusercontent.com/u/1"}"#
let octocat = GitHubAccount(
    login: "octocat", avatarURL: URL(string: "https://avatars.githubusercontent.com/u/1"))

func makeFlow(
    _ client: FakeWebClient, clock: FakeClock = FakeClock(), clientID: String = "Ov23liHubloo",
    sleep: (@Sendable (Duration) async throws -> Void)? = nil
) -> GitHubDeviceFlow {
    GitHubDeviceFlow(
        clientID: clientID, client: client,
        webURL: URL(string: "https://github.test")!,
        apiURL: URL(string: "https://api.github.test")!,
        sleep: sleep ?? clock.sleep, now: clock.now)
}

func form(_ request: URLRequest) -> [String: String] {
    var components = URLComponents()
    components.percentEncodedQuery = request.httpBody.flatMap { String(bytes: $0, encoding: .utf8) }
    return Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).map { ($0.name, $0.value ?? "") })
}
