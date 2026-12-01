import Foundation
import Testing

@testable import Kit

@Suite struct GitHubDeviceFlowTests {
    @Test func startsWithTheChallengeOfGitHub() async throws {
        let client = FakeWebClient(["/login/device/code": [.json(200, deviceCode)]])
        let clock = FakeClock()
        let challenge = try await makeFlow(client, clock: clock).start()
        #expect(challenge.userCode == "ABCD-1234")
        #expect(challenge.verificationURI == URL(string: "https://github.com/login/device"))
        #expect(challenge.interval == .seconds(5))
        #expect(challenge.expiresIn == .seconds(900))
        #expect(challenge.deviceCode == "dev-123")
        #expect(challenge.expiresAt == clock.now() + .seconds(900))
        let request = try #require(client.requests.first)
        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "Accept") == "application/json")
        #expect(form(request) == ["client_id": "Ov23liHubloo", "scope": "repo"])
    }

    @Test func asksForTheScopesItIsGivenSeparatedBySpaces() async throws {
        let client = FakeWebClient(["/login/device/code": [.json(200, deviceCode)]])
        let flow = GitHubDeviceFlow(
            clientID: "Ov23liHubloo", scopes: ["repo", "read:org"], client: client,
            webURL: URL(string: "https://github.test")!)
        _ = try await flow.start()
        let request = try #require(client.requests.first)
        #expect(form(request)["scope"] == "repo read:org")
    }

    @Test func pollsThroughPendingAndSlowDownUntilTheToken() async throws {
        let client = FakeWebClient([
            "/login/device/code": [.json(200, deviceCode)],
            "/login/oauth/access_token": [.json(200, pending), .json(200, slowDown), .json(200, granted)],
        ])
        let clock = FakeClock()
        let flow = makeFlow(client, clock: clock)
        #expect(try await flow.authorize(try await flow.start()) == GitHubToken("gho_secret"))
        #expect(clock.sleeps == [.seconds(5), .seconds(5), .seconds(10)])
        #expect(client.requests.count == 4)
        #expect(
            form(client.requests[1]) == [
                "client_id": "Ov23liHubloo", "device_code": "dev-123",
                "grant_type": "urn:ietf:params:oauth:grant-type:device_code",
            ])
    }

    @Test func readsTheAccountOfAToken() async throws {
        let client = FakeWebClient(["/user": [.json(200, user)]])
        #expect(try await makeFlow(client).account(token: "gho_secret") == octocat)
        let request = try #require(client.requests.first)
        #expect(request.url == URL(string: "https://api.github.test/user"))
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer gho_secret")
    }

    @Test func slowDownTakesTheIntervalGitHubGives() async throws {
        let client = FakeWebClient([
            "/login/device/code": [.json(200, deviceCode)],
            "/login/oauth/access_token": [.json(200, #"{"error":"slow_down","interval":12}"#), .json(200, granted)],
        ])
        let clock = FakeClock()
        let flow = makeFlow(client, clock: clock)
        _ = try await flow.authorize(try await flow.start())
        #expect(clock.sleeps == [.seconds(5), .seconds(12)])
    }

    @Test func stopsWhenTheUserRefuses() async throws {
        let client = FakeWebClient([
            "/login/device/code": [.json(200, deviceCode)],
            "/login/oauth/access_token": [.json(200, pending), .json(200, #"{"error":"access_denied"}"#)],
        ])
        let flow = makeFlow(client)
        let challenge = try await flow.start()
        await #expect(throws: GitHubAuthError.accessDenied) { try await flow.authorize(challenge) }
    }

    @Test func stopsWhenGitHubSaysTheCodeExpired() async throws {
        let client = FakeWebClient([
            "/login/device/code": [.json(200, deviceCode)],
            "/login/oauth/access_token": [.json(200, #"{"error":"expired_token"}"#)],
        ])
        let flow = makeFlow(client)
        let challenge = try await flow.start()
        await #expect(throws: GitHubAuthError.expired) { try await flow.authorize(challenge) }
    }

    @Test func stopsPollingOnceTheCodeHasExpired() async throws {
        let shortLived = """
            {"device_code":"dev-123","user_code":"ABCD-1234","verification_uri":"https://github.com/login/device",\
            "expires_in":10,"interval":5}
            """
        let client = FakeWebClient([
            "/login/device/code": [.json(200, shortLived)],
            "/login/oauth/access_token": [.json(200, pending), .json(200, pending)],
        ])
        let flow = makeFlow(client)
        let challenge = try await flow.start()
        await #expect(throws: GitHubAuthError.expired) { try await flow.authorize(challenge) }
        #expect(client.requests.count == 3)
    }

    @Test func countsTheTimeSpentOutsideTheSleeps() async throws {
        let client = FakeWebClient(["/login/device/code": [.json(200, deviceCode)]])
        let clock = FakeClock()
        let flow = makeFlow(client, clock: clock)
        let challenge = try await flow.start()
        clock.advance(by: .seconds(900))
        await #expect(throws: GitHubAuthError.expired) { try await flow.authorize(challenge) }
        #expect(clock.sleeps.isEmpty)
        #expect(client.requests.count == 1)
    }

    @Test func stopsWhenCancelledWhileWaiting() async throws {
        let client = FakeWebClient(["/login/device/code": [.json(200, deviceCode)]])
        let checkpoint = Checkpoint()
        let flow = makeFlow(client, sleep: { _ in try await checkpoint.hold() })
        let challenge = try await flow.start()
        let polling = Task { try await flow.authorize(challenge) }
        for await _ in checkpoint.reached { break }
        polling.cancel()
        await #expect(throws: CancellationError.self) { try await polling.value }
        #expect(client.requests.count == 1)
    }

    @Test func stopsWhenCancelledDuringARequest() async throws {
        let checkpoint = Checkpoint()
        let client = FakeWebClient([
            "/login/device/code": [.json(200, deviceCode)],
            "/login/oauth/access_token": [.untilCancelled(checkpoint)],
        ])
        let flow = makeFlow(client)
        let challenge = try await flow.start()
        let polling = Task { try await flow.authorize(challenge) }
        for await _ in checkpoint.reached { break }
        polling.cancel()
        await #expect(throws: CancellationError.self) { try await polling.value }
        #expect(client.requests.count == 2)
    }

    @Test func stopsWhenCancelledDuringTheAccountRead() async throws {
        let checkpoint = Checkpoint()
        let client = FakeWebClient(["/user": [.untilCancelled(checkpoint)]])
        let flow = makeFlow(client)
        let reading = Task { try await flow.account(token: "gho_secret") }
        for await _ in checkpoint.reached { break }
        reading.cancel()
        await #expect(throws: CancellationError.self) { try await reading.value }
    }

    @Test func passesTheNetworkErrorOn() async throws {
        let client = FakeWebClient([
            "/login/device/code": [.json(200, deviceCode)],
            "/login/oauth/access_token": [.failure(URLError(.notConnectedToInternet))],
        ])
        let flow = makeFlow(client)
        let challenge = try await flow.start()
        await #expect(throws: URLError(.notConnectedToInternet)) { try await flow.authorize(challenge) }
    }

    @Test(arguments: [
        ("https://github.com/login/device", true),
        ("HTTPS://GitHub.com/login/device", true),
        ("http://github.com/login/device", false),
        ("https://github.com.example.org/login/device", false),
        ("https://evil.example/login/device", false),
        ("https://user@github.com/login/device", false),
        ("https://github.com:8443/login/device", false),
        ("javascript:alert(1)", false),
        ("file:///etc/passwd", false),
    ])
    func opensOnlyAPageOfGitHub(address: String, opens: Bool) throws {
        #expect(GitHubDeviceFlow.isVerificationPage(try #require(URL(string: address))) == opens)
    }

    @Test func refusesAnEmptyClientID() async throws {
        let client = FakeWebClient([:])
        let flow = makeFlow(client, clientID: "")
        await #expect(throws: GitHubAuthError.missingClientID) { try await flow.start() }
        let challenge = GitHubDeviceChallenge(
            userCode: "A", verificationURI: GitHubDeviceFlow.gitHubURL, interval: .seconds(5),
            expiresIn: .seconds(900), deviceCode: "d", expiresAt: .now + .seconds(900))
        await #expect(throws: GitHubAuthError.missingClientID) { try await flow.authorize(challenge) }
        #expect(client.requests.isEmpty)
    }

    @Test func reportsAnUnexpectedStatus() async throws {
        let client = FakeWebClient(["/login/device/code": [.json(404, #"{"error":"Not Found"}"#)]])
        await #expect(throws: GitHubAuthError.unexpectedStatus(404)) { try await makeFlow(client).start() }
    }

    @Test func reportsAnUnknownErrorOfGitHub() async throws {
        let client = FakeWebClient([
            "/login/device/code": [.json(200, deviceCode)],
            "/login/oauth/access_token": [.json(200, #"{"error":"incorrect_client_credentials"}"#)],
        ])
        let flow = makeFlow(client)
        let challenge = try await flow.start()
        await #expect(throws: GitHubAuthError.github("incorrect_client_credentials")) {
            try await flow.authorize(challenge)
        }
    }

    @Test func reportsAMalformedAnswer() async throws {
        let client = FakeWebClient(["/login/device/code": [.json(200, "<html>")]])
        await #expect(throws: GitHubAuthError.malformedResponse) { try await makeFlow(client).start() }
    }

    @Test func neverPrintsTheToken() {
        let token = GitHubToken("gho_secret")
        var dumped = ""
        dump(token, to: &dumped)
        for printed in [String(describing: token), String(reflecting: token), dumped] {
            #expect(!printed.contains("gho_secret"))
        }
    }

    @Test func neverPrintsTheDeviceCode() async throws {
        let client = FakeWebClient(["/login/device/code": [.json(200, deviceCode)]])
        let challenge = try await makeFlow(client).start()
        var dumped = ""
        dump(challenge, to: &dumped)
        for printed in [String(describing: challenge), String(reflecting: challenge), dumped] {
            #expect(!printed.contains("dev-123"))
            #expect(printed.contains("ABCD-1234"))
        }
    }
}
