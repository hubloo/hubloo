import FeatureTesting
import Foundation
import Kit
import Observation
import Testing

@testable import FeatureCore

private let now = Date(timeIntervalSince1970: 1_000_000)

@MainActor @Suite struct ChatGroupKeeperTests {
    @Test func takesTheSessionsTheUserArchivesOutOfTheirGroups() async {
        let kept = PreviewFixtures.session("a", "A", cwd: "/a", state: .done, now: now)
        let other = PreviewFixtures.session("b", "B", cwd: "/b", state: .done, now: now)
        let store = Store(snapshot: StoreSnapshot(machines: ["m": .init(sessions: [kept, other])]))
        let transport = FakeTransport()
        transport.on(
            "GET", "/v1/sessions", answer: Hubloo_V1_ListSessionsResponse.with { $0.sessions = [kept, other] })
        let stream = ScriptedStreamTransport()
        await store.connect(machine: "m", client: ServiceClient(transport: transport), transport: stream)
        let navigation = Navigation(
            selection: .session("a"), groups: ChatGroups([ChatGroup(id: "g", sessionIDs: ["a", "b"])]))

        let keeper = Task { await ChatGroupKeeper.run(store: store, navigation: navigation) }
        var archived = other
        archived.archived = true
        stream.connection.pushSession(archived, seq: 1)
        await eventually("the group to dissolve") { navigation.groups.isEmpty }
        keeper.cancel()
        await store.disconnect(machine: "m")

        #expect(navigation.groups.isEmpty, "the group left with one chat dissolves")
        #expect(navigation.selection == .session("a"))
    }

    @Test func keepsTheSessionsTheServiceArchivedOnItsOwn() async {
        let reading = PreviewFixtures.session("a", "A", cwd: "/a", state: .done, now: now)
        let merged = PreviewFixtures.session("b", "B", cwd: "/b", state: .done, now: now)
        var mergedBefore = PreviewFixtures.session("c", "C", cwd: "/c", state: .done, archived: true, now: now)
        mergedBefore.archivedAutomatically = true
        let store = Store(snapshot: StoreSnapshot(machines: ["m": .init(sessions: [reading, merged])]))
        let transport = FakeTransport()
        transport.on(
            "GET", "/v1/sessions", answer: Hubloo_V1_ListSessionsResponse.with { $0.sessions = [reading, merged] })
        transport.on("GET", "/v1/sessions/c", answer: Hubloo_V1_GetSessionResponse.with { $0.session = mergedBefore })
        let stream = ScriptedStreamTransport()
        await store.connect(machine: "m", client: ServiceClient(transport: transport), transport: stream)
        let navigation = Navigation(
            selection: .session("b"), groups: ChatGroups([ChatGroup(id: "g", sessionIDs: ["a", "b", "c"])]))

        let keeper = Task { await ChatGroupKeeper.run(store: store, navigation: navigation) }
        await eventually("c read") { store.session("c") != nil }
        var archived = merged
        archived.archived = true
        archived.archivedAutomatically = true
        stream.connection.pushSession(archived, seq: 1)
        await eventually("b archived") { store.session("b")?.archived == true }
        await letRun(turns: 50)
        keeper.cancel()

        #expect(store.session("c")?.archived == true, "read at launch, archived when its pull request merged")
        #expect(navigation.shownSessionIDs == ["a", "b", "c"], "the group reopens as it was left")
        await store.disconnect(machine: "m")
        #expect(navigation.selection == .session("b"))
    }

    @Test func takesOutTheSessionsNoMachineHas() async {
        let kept = PreviewFixtures.session("a", "A", cwd: "/a", state: .done, now: now)
        let archived = PreviewFixtures.session("b", "B", cwd: "/b", state: .done, archived: true, now: now)
        let found = PreviewFixtures.session("c", "C", cwd: "/c", state: .done, now: now)
        let store = Store()
        let transport = FakeTransport()
        transport.on("GET", "/v1/sessions", answer: Hubloo_V1_ListSessionsResponse.with { $0.sessions = [kept] })
        transport.on("GET", "/v1/sessions/b", answer: Hubloo_V1_GetSessionResponse.with { $0.session = archived })
        transport.on("GET", "/v1/sessions/c", answer: Hubloo_V1_GetSessionResponse.with { $0.session = found })
        transport.on("GET", "/v1/sessions/gone", failWith: "SESSION_NOT_FOUND")
        await store.connect(
            machine: "m", client: ServiceClient(transport: transport), transport: ScriptedStreamTransport())
        let navigation = Navigation(
            groups: ChatGroups([
                ChatGroup(id: "g1", sessionIDs: ["a", "b", "c"]), ChatGroup(id: "g2", sessionIDs: ["gone", "d", "e"]),
            ]))
        transport.on("GET", "/v1/sessions/d", failWith: "UNAVAILABLE")
        transport.on("GET", "/v1/sessions/e", failWith: "UNAVAILABLE")

        let keeper = Task {
            await ChatGroupKeeper.run(store: store, navigation: navigation, retryDelays: [.milliseconds(1)])
        }
        await eventually("g1 to drop b") { navigation.groups.group(id: "g1")?.sessionIDs == ["a", "c"] }
        await eventually("g2 to drop gone") { navigation.groups.group(id: "g2")?.sessionIDs == ["d", "e"] }
        keeper.cancel()
        await store.disconnect(machine: "m")

        #expect(
            navigation.groups.group(id: "g1")?.sessionIDs == ["a", "c"], "archived by the user while the app was closed"
        )
        #expect(
            navigation.groups.group(id: "g2")?.sessionIDs == ["d", "e"],
            "a session no machine has leaves, one a machine fails to read stays")
        #expect(transport.requests.filter { $0.path == "/v1/sessions/gone" }.count == 1)
    }

    @Test func waitsForAMachineBeforeAsking() async {
        let store = Store()
        let navigation = Navigation(groups: ChatGroups([ChatGroup(id: "g", sessionIDs: ["a", "b"])]))

        let keeper = Task { await ChatGroupKeeper.run(store: store, navigation: navigation) }
        await letRun(turns: 50)
        keeper.cancel()

        #expect(navigation.groups.group(id: "g")?.sessionIDs == ["a", "b"], "unknown is not gone")
    }

    @Test func waitsUntilItMayAskWithAMachineLive() async {
        // A machine of the settings not followed yet may hold the session: it is not gone yet.
        let kept = PreviewFixtures.session("a", "A", cwd: "/a", state: .done, now: now)
        let store = Store()
        let transport = FakeTransport()
        transport.on("GET", "/v1/sessions", answer: Hubloo_V1_ListSessionsResponse.with { $0.sessions = [kept] })
        transport.on("GET", "/v1/sessions/far", failWith: "SESSION_NOT_FOUND")
        await store.connect(
            machine: "m", client: ServiceClient(transport: transport), transport: ScriptedStreamTransport())
        await eventually("the machine to be live") { store.connectionState(of: "m") == .live }
        let navigation = Navigation(groups: ChatGroups([ChatGroup(id: "g", sessionIDs: ["a", "far"])]))
        let gate = AskGate()

        let keeper = Task { await ChatGroupKeeper.run(store: store, navigation: navigation, canAsk: { gate.isOpen }) }
        await letRun(turns: 50)
        #expect(!transport.requests.contains { $0.path == "/v1/sessions/far" })
        #expect(navigation.groups.group(id: "g")?.sessionIDs == ["a", "far"])

        gate.isOpen = true
        await eventually("the session no machine has to leave") { navigation.groups.group(id: "g") == nil }
        keeper.cancel()
        await store.disconnect(machine: "m")
    }

    /// letRun lets the main actor run for turns of a millisecond, for a check that something does not
    /// happen.
    private func letRun(turns: Int) async {
        for _ in 0..<turns {
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(1))
        }
    }
}

/// AskGate tells a keeper when it may ask for the sessions the store lacks, as the app does.
@MainActor @Observable
final class AskGate {
    var isOpen = false
}
