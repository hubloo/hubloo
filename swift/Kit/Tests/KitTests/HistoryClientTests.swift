import Foundation
import SwiftProtobuf
import Synchronization
import Testing

@testable import Kit

private func settings(importExisting: Bool = false, autoImport: Bool = true, importedAt: Int64? = nil)
    -> Hubloo_V1_ImportSettings
{
    .with {
        $0.importExisting = importExisting
        $0.autoImport = autoImport
        if let importedAt { $0.existingImportTime = .with { $0.seconds = importedAt } }
    }
}

private func progress(running: Bool, done: Int32, total: Int32 = 10) -> Hubloo_V1_GetImportProgressResponse {
    .with {
        $0.progress = .with {
            $0.running = running
            $0.done = done
            $0.total = total
            $0.imported = done
        }
    }
}

private func respond(_ message: some SwiftProtobuf.Message) throws -> HTTPResponse {
    HTTPResponse(status: 200, headers: [:], body: try message.serializedData())
}

@Suite struct HistoryClientTests {
    private let transport = FakeHTTPTransport()
    private var client: ServiceClient { ServiceClient(transport: transport) }

    @Test func readsTheSettings() async throws {
        transport.on(
            "GET", "/v1/history/settings",
            answer: Hubloo_V1_GetImportSettingsResponse.with { $0.settings = settings(importedAt: 5) })

        let read = try await client.importSettings()

        #expect(read == settings(importedAt: 5))
    }

    @Test func sendsOnlyTheSettingsGiven() async throws {
        transport.on(
            "PATCH", "/v1/history/settings",
            answer: Hubloo_V1_UpdateImportSettingsResponse.with { $0.settings = settings(autoImport: false) })

        let changed = try await client.updateImportSettings(autoImport: false)

        #expect(changed == settings(autoImport: false))
        let request = try #require(transport.requests.first)
        #expect(request.method == "PATCH")
        let sent = try Hubloo_V1_UpdateImportSettingsRequest(serializedBytes: request.body)
        #expect(!sent.hasImportExisting)
        #expect(sent.hasAutoImport && !sent.autoImport)
    }

    @Test func readsNoProgressBeforeAnyImport() async throws {
        transport.on("GET", "/v1/history/progress", answer: Hubloo_V1_GetImportProgressResponse())

        #expect(try await client.importProgress() == nil)
    }

    @Test func throwsTheErrorOfTheService() async {
        await #expect(throws: APIError.self) { try await client.importSettings() }
    }
}

@MainActor @Suite struct StoreHistoryTests {
    let http = FakeHTTPTransport()
    let sleeper = ManualSleeper()
    let interval = Duration.seconds(42)

    func connectedStore() async -> Store {
        let store = Store(importPollInterval: interval, sleep: sleeper.sleep)
        await store.connect(machine: "m1", client: ServiceClient(transport: http), transport: FakeStreamTransport())
        return store
    }

    @Test func loadsTheSettingsAndTheProgressOfAMachine() async throws {
        let store = await connectedStore()
        http.on(
            "GET", "/v1/history/settings",
            answer: Hubloo_V1_GetImportSettingsResponse.with { $0.settings = settings(importedAt: 7) })
        http.on("GET", "/v1/history/progress", answer: progress(running: false, done: 10))

        try await store.loadImport(of: "m1")

        #expect(store.importSettings(of: "m1") == settings(importedAt: 7))
        #expect(store.importProgress(of: "m1")?.done == 10)
        #expect(!store.isFollowingImport("m1"))
        #expect(store.importSettings(of: "m2") == nil)
        await store.disconnect(machine: "m1")
        #expect(store.importSettings(of: "m1") == nil)
        #expect(store.importProgress(of: "m1") == nil)
    }

    @Test func refusesAMachineItDoesNotFollow() async {
        let store = Store()

        await #expect(throws: StoreError.unknownMachine("m9")) { try await store.loadImport(of: "m9") }
        await #expect(throws: StoreError.unknownMachine("m9")) {
            try await store.updateImport(of: "m9", autoImport: false)
        }
    }

    @Test func followsTheProgressOfAnImportItStartsUntilItEnds() async throws {
        let store = await connectedStore()
        let polls = Mutex(0)
        http.on("PATCH", "/v1/history/settings") { _ in
            try respond(Hubloo_V1_UpdateImportSettingsResponse.with { $0.settings = settings(importExisting: true) })
        }
        http.on("GET", "/v1/history/progress") { _ in
            let count = polls.withLock { count in
                count += 1
                return count
            }
            return try respond(progress(running: count < 3, done: Int32(count * 4)))
        }
        http.on("GET", "/v1/history/settings") { _ in
            try respond(
                Hubloo_V1_GetImportSettingsResponse.with { $0.settings = settings(importExisting: true, importedAt: 9) }
            )
        }

        try await store.updateImport(of: "m1", importExisting: true)

        #expect(store.importSettings(of: "m1")?.importExisting == true)
        #expect(store.isFollowingImport("m1"))
        await eventually("the first progress") { store.importProgress(of: "m1")?.done == 4 }
        #expect(store.importProgress(of: "m1")?.running == true)
        await sleeper.fire(interval)
        await eventually("the second progress") { store.importProgress(of: "m1")?.done == 8 }
        await sleeper.fire(interval)
        await eventually("the end") { !store.isFollowingImport("m1") }
        #expect(store.importProgress(of: "m1")?.running == false)
        // The poll lets go of the machine before it reads the settings a last time.
        await eventually("the settings read again") { store.importSettings(of: "m1")?.existingImportTime.seconds == 9 }
        #expect(polls.withLock { $0 } == 3)
        await store.disconnect(machine: "m1")
    }

    @Test func followsAnImportRunningWhenItLoads() async throws {
        let store = await connectedStore()
        http.on("GET", "/v1/history/settings", answer: Hubloo_V1_GetImportSettingsResponse())
        http.on("GET", "/v1/history/progress", answer: progress(running: true, done: 1))

        try await store.loadImport(of: "m1")

        #expect(store.isFollowingImport("m1"))
        await store.disconnect(machine: "m1")
        #expect(!store.isFollowingImport("m1"))
    }

    @Test func doesNotFollowTheProgressOfAChangeThatStartsNothing() async throws {
        let store = await connectedStore()
        http.on(
            "PATCH", "/v1/history/settings",
            answer: Hubloo_V1_UpdateImportSettingsResponse.with { $0.settings = settings(autoImport: false) })

        try await store.updateImport(of: "m1", importExisting: false, autoImport: false)

        #expect(store.importSettings(of: "m1") == settings(autoImport: false))
        #expect(!store.isFollowingImport("m1"))
        await store.disconnect(machine: "m1")
    }

    @Test func keepsTheAnswerOfTheLatestChangeOnly() async throws {
        let store = Store(importPollInterval: interval, sleep: sleeper.sleep)
        let gate = AsyncGate()
        http.on(
            "PATCH", "/v1/history/settings",
            answer: Hubloo_V1_UpdateImportSettingsResponse.with { $0.settings = settings(autoImport: true) })
        http.on("GET", "/v1/history/progress", answer: Hubloo_V1_GetImportProgressResponse())
        let slow = SlowTransport(inner: http, gate: gate, slowPath: "/v1/history/settings", slowMethod: "GET")
        await store.connect(machine: "m1", client: ServiceClient(transport: slow), transport: FakeStreamTransport())
        http.on(
            "GET", "/v1/history/settings",
            answer: Hubloo_V1_GetImportSettingsResponse.with { $0.settings = settings(autoImport: false) })

        let load = Task { try await store.loadImport(of: "m1") }
        await eventually("the read sent") { gate.isWaiting }
        try await store.updateImport(of: "m1", autoImport: true)
        gate.open()
        try await load.value

        #expect(store.importSettings(of: "m1")?.autoImport == true)
        await store.disconnect(machine: "m1")
    }

    @Test func followsAnImportAskedForEvenWhenALaterReadAnsweredFirst() async throws {
        let store = Store(importPollInterval: interval, sleep: sleeper.sleep)
        let gate = AsyncGate()
        http.on(
            "PATCH", "/v1/history/settings",
            answer: Hubloo_V1_UpdateImportSettingsResponse.with { $0.settings = settings(importExisting: true) })
        http.on("GET", "/v1/history/settings", answer: Hubloo_V1_GetImportSettingsResponse())
        http.on("GET", "/v1/history/progress", answer: progress(running: false, done: 1))
        let slow = SlowTransport(inner: http, gate: gate, slowPath: "/v1/history/settings", slowMethod: "PATCH")
        await store.connect(machine: "m1", client: ServiceClient(transport: slow), transport: FakeStreamTransport())

        let change = Task { try await store.updateImport(of: "m1", importExisting: true) }
        await eventually("the change sent") { gate.isWaiting }
        try await store.loadImport(of: "m1")
        #expect(store.importSettings(of: "m1")?.importExisting == false)
        gate.open()
        try await change.value

        await eventually("the progress followed") {
            http.requests.filter { $0.path == "/v1/history/progress" }.count == 2
        }
        #expect(store.importSettings(of: "m1")?.importExisting == false)
        await store.disconnect(machine: "m1")
    }

    @Test func followsAnImportStartedWhileTheLastPollEnds() async throws {
        let store = Store(importPollInterval: interval, sleep: sleeper.sleep)
        let gate = AsyncGate()
        let ended = Flag()
        http.on("GET", "/v1/history/progress") { [ended] _ in
            try respond(progress(running: !ended.value, done: 1))
        }
        http.on("GET", "/v1/history/settings", answer: Hubloo_V1_GetImportSettingsResponse())
        http.on(
            "PATCH", "/v1/history/settings",
            answer: Hubloo_V1_UpdateImportSettingsResponse.with { $0.settings = settings(importExisting: true) })
        let slow = SlowTransport(inner: http, gate: gate, slowPath: "/v1/history/settings", slowMethod: "GET")
        await store.connect(machine: "m1", client: ServiceClient(transport: slow), transport: FakeStreamTransport())

        try await store.updateImport(of: "m1", importExisting: true)
        await eventually("the first poll") { sleeper.pending.contains(interval) }
        ended.value = true
        await sleeper.fire(interval)
        await eventually("the last read of the settings") { gate.isWaiting }
        #expect(!store.isFollowingImport("m1"))
        ended.value = false
        try await store.updateImport(of: "m1", importExisting: true)
        gate.open()

        #expect(store.isFollowingImport("m1"))
        await eventually("a new poll") { sleeper.requested.filter { $0 == interval }.count == 2 }
        await store.disconnect(machine: "m1")
    }
}

/// Flag is a boolean the tests change while the fake service reads it.
private final class Flag: Sendable {
    private let state = Mutex(false)

    var value: Bool {
        get { state.withLock { $0 } }
        set { state.withLock { $0 = newValue } }
    }
}

/// AsyncGate holds the tasks that wait on it until it opens.
private final class AsyncGate: Sendable {
    private let state = Mutex<(open: Bool, waiters: [CheckedContinuation<Void, Never>])>((false, []))

    var isWaiting: Bool { state.withLock { !$0.waiters.isEmpty } }

    func wait() async {
        await withCheckedContinuation { continuation in
            let resume = state.withLock { state in
                if state.open { return true }
                state.waiters.append(continuation)
                return false
            }
            if resume { continuation.resume() }
        }
    }

    func open() {
        let waiters = state.withLock { state in
            state.open = true
            defer { state.waiters = [] }
            return state.waiters
        }
        waiters.forEach { $0.resume() }
    }
}

/// SlowTransport holds the requests of one route until its gate opens, and passes the others on.
private struct SlowTransport: Transport {
    let inner: FakeHTTPTransport
    let gate: AsyncGate
    let slowPath: String
    let slowMethod: String

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        if request.method == slowMethod, request.path == slowPath { await gate.wait() }
        return try await inner.send(request)
    }
}
