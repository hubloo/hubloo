import CryptoKit
import Foundation
import Testing

@testable import Kit

private func colony(problem: String = "") -> Hubloo_V1_Tool {
    .with {
        $0.name = "colony"
        $0.title = "Colony"
        $0.version = "v0.1.0"
        $0.problem = problem
    }
}

private func remember(problem: String = "", server: String = "", name: String = "") -> Hubloo_V1_Tool {
    .with {
        $0.name = "remember"
        $0.title = "Remember"
        $0.version = "v0.4.0"
        $0.problem = problem
        if !server.isEmpty || !name.isEmpty {
            $0.account = .with {
                $0.server = server
                $0.name = name
            }
        }
    }
}

@Suite struct ToolClientTests {
    private let transport = FakeHTTPTransport()
    private var client: ServiceClient { ServiceClient(transport: transport) }

    @Test func readsTheToolsOfTheMachine() async throws {
        transport.on(
            "GET", "/v1/machine/tools", answer: Hubloo_V1_ListToolsResponse.with { $0.tools = [colony()] })

        #expect(try await client.tools() == [colony()])
    }

    @Test func throwsForAServiceOlderThanTheRoute() async {
        await #expect(throws: APIError(status: 404, code: "NOT_FOUND", message: "")) { try await client.tools() }
    }

    @Test func joinsAToolOnTheRouteOfItsName() async throws {
        let joined = remember(server: "https://100.96.140.41:7444", name: "alanturing")
        transport.on(
            "POST", "/v1/machine/tools/remember/join", answer: Hubloo_V1_JoinToolResponse.with { $0.tool = joined })

        let request = Hubloo_V1_JoinToolRequest.with {
            $0.name = "remember"
            $0.sealedCode = Data([1, 2, 3])
        }
        #expect(try await client.joinTool(request) == joined)

        let sent = try #require(transport.requests.last)
        #expect(sent.timeout == .seconds(60), "the service gives the tool 45 s to reach its server")
        #expect(sent.headers["Content-Type"] == "application/x-protobuf")
        #expect(try Hubloo_V1_JoinToolRequest(serializedBytes: sent.body) == request)
    }
}

@MainActor @Suite struct StoreToolsTests {
    let http = FakeHTTPTransport()

    func connectedStore() async -> Store {
        let store = Store()
        await store.connect(machine: "m1", client: ServiceClient(transport: http), transport: FakeStreamTransport())
        return store
    }

    @Test func keepsTheToolsOfEachMachine() async throws {
        let store = await connectedStore()
        http.on(
            "GET", "/v1/machine/tools",
            answer: Hubloo_V1_ListToolsResponse.with { $0.tools = [colony(problem: "TOOL_OUTDATED")] })

        #expect(store.tools(of: "m1") == nil)
        try await store.loadTools(of: "m1")

        #expect(store.tools(of: "m1") == [colony(problem: "TOOL_OUTDATED")])
        #expect(store.tools(of: "m2") == nil)
        await store.disconnect(machine: "m1")
        #expect(store.tools(of: "m1") == nil)
    }

    @Test func forgetsTheToolsItCannotReadAgain() async throws {
        let store = await connectedStore()
        http.on("GET", "/v1/machine/tools", answer: Hubloo_V1_ListToolsResponse.with { $0.tools = [colony()] })
        try await store.loadTools(of: "m1")
        http.on("GET", "/v1/machine/tools") { _ in HTTPResponse(status: 500, headers: [:], body: Data()) }

        await #expect(throws: APIError.self) { try await store.loadTools(of: "m1") }

        #expect(store.tools(of: "m1") == nil)
    }

    @Test func refusesAMachineItDoesNotFollow() async {
        await #expect(throws: StoreError.unknownMachine("m9")) { try await Store().loadTools(of: "m9") }
    }
}

/// How the user joins the server of a tool that is per user, the code sealed for the keys of the
/// shared vectors (docs/remote.md, Sealed secrets).
@MainActor @Suite struct StoreJoinToolTests {
    let vectors: RemoteVectors
    let http = FakeHTTPTransport()
    let code = "remember1:CgRjb2Rl"

    init() throws {
        vectors = try RemoteVectors.load()
    }

    /// store follows the machine mch_1, which said Hello with the keys of the vectors.
    private func store() async throws -> Store {
        let store = Store()
        await store.connect(machine: "mch_1", client: ServiceClient(transport: http), transport: FakeStreamTransport())
        let keys = try vectors.server.keys
        store.apply(
            .hello(
                .with {
                    $0.machine = .with {
                        $0.id = "mch_1"
                        $0.keys = keys
                    }
                }), from: "mch_1")
        return store
    }

    /// joins are the requests that joined a tool.
    private var joins: [Hubloo_V1_JoinToolRequest] {
        http.requests.filter { $0.method == "POST" }.compactMap {
            try? Hubloo_V1_JoinToolRequest(serializedBytes: $0.body)
        }
    }

    @Test func joinsWithTheCodeSealedAndShowsTheToolAnswered() async throws {
        let store = try await store()
        http.on(
            "GET", "/v1/machine/tools",
            answer: Hubloo_V1_ListToolsResponse.with { $0.tools = [colony(), remember(problem: "TOOL_NOT_JOINED")] })
        try await store.loadTools(of: "mch_1")
        let joined = remember(server: "https://100.96.140.41:7444", name: "alanturing")
        http.on(
            "POST", "/v1/machine/tools/remember/join", answer: Hubloo_V1_JoinToolResponse.with { $0.tool = joined })

        let tool = try await store.joinTool(
            "remember", on: "mch_1", code: code, pinnedKeyID: vectors.server.signingKeyID)

        #expect(tool == joined)
        #expect(store.tools(of: "mch_1") == [colony(), joined], "the tool answered takes the place of the one read")
        let join = try #require(joins.first)
        #expect(join.name == "remember")
        #expect(join.code.isEmpty, "no code in clear")
        #expect(try open(join.sealedCode) == Data(code.utf8))
        await store.disconnect(machine: "mch_1")
    }

    @Test func readsNoToolsForAMachineWhoseToolsItHasNotRead() async throws {
        let store = try await store()
        http.on(
            "POST", "/v1/machine/tools/remember/join",
            answer: Hubloo_V1_JoinToolResponse.with { $0.tool = remember(name: "alanturing") })

        try await store.joinTool("remember", on: "mch_1", code: code, pinnedKeyID: vectors.server.signingKeyID)

        #expect(store.tools(of: "mch_1") == nil, "its page reads them all as it shows")
        await store.disconnect(machine: "mch_1")
    }

    @Test func sendsNoCodeToAMachineWhoseKeyIsNotThePinnedOne() async throws {
        let store = try await store()

        await #expect(throws: RemoteMachineError.serverKeyMismatch) {
            try await store.joinTool("remember", on: "mch_1", code: code, pinnedKeyID: vectors.person.keyID)
        }

        #expect(http.requests.isEmpty)
        await store.disconnect(machine: "mch_1")
    }

    @Test func throwsTheRefusalOfTheServerOfTheToolAndKeepsTheToolsRead() async throws {
        let store = try await store()
        http.on(
            "GET", "/v1/machine/tools",
            answer: Hubloo_V1_ListToolsResponse.with { $0.tools = [remember(problem: "TOOL_NOT_JOINED")] })
        try await store.loadTools(of: "mch_1")
        http.on("POST", "/v1/machine/tools/remember/join") { _ in
            var envelope = Hubloo_V1_Error()
            envelope.code = "PAIRING_REFUSED"
            return HTTPResponse(status: 400, body: try envelope.serializedData())
        }

        await #expect(throws: APIError(status: 400, code: "PAIRING_REFUSED", message: "")) {
            try await store.joinTool("remember", on: "mch_1", code: code, pinnedKeyID: vectors.server.signingKeyID)
        }

        #expect(store.tools(of: "mch_1") == [remember(problem: "TOOL_NOT_JOINED")])
        await store.disconnect(machine: "mch_1")
    }

    @Test func refusesAMachineItDoesNotFollow() async {
        await #expect(throws: StoreError.unknownMachine("mch_9")) {
            try await Store().joinTool("remember", on: "mch_9", code: code, pinnedKeyID: nil)
        }
    }

    /// open opens sealed with the sealing key of the vectors, as the service opens a code.
    private func open(_ sealed: Data) throws -> Data {
        let key = try P256.KeyAgreement.PrivateKey(derRepresentation: bytes(vectors.server.sealingPrivateKeyPKCS8))
        var recipient = try HPKE.Recipient(
            privateKey: key, ciphersuite: .P256_SHA256_AES_GCM_256, info: Data("hubloo-tool-code-v1".utf8),
            encapsulatedKey: sealed.prefix(65))
        return try recipient.open(sealed.dropFirst(65))
    }
}
