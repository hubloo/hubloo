import FeatureTesting
import Foundation
import Kit
import SwiftProtobuf
import Synchronization
import Testing

@testable import FeatureCore

private let now = Date(timeIntervalSince1970: 1_000_000)

private func session(
    _ id: String, cwd: String, machine: String = "m", minutesAgo: Double = 0, imported: Bool = false,
    parent: String = ""
) -> Hubloo_V1_Session {
    var session = PreviewFixtures.session(id, "Title \(id)", cwd: cwd, state: .done, minutesAgo: minutesAgo, now: now)
    session.machineID = machine
    session.imported = imported
    session.parentSessionID = parent
    return session
}

@MainActor private func settingsModel() -> SettingsModel {
    SettingsModel(store: KeyValueSettingsStore(store: MemoryKeyValueStore()))
}

private func inspected(_ path: String, remote: String = "", exists: Bool = true) -> Hubloo_V1_InspectFolderResponse {
    .with {
        $0.path = path
        $0.exists = exists
        $0.isRepo = !remote.isEmpty
        $0.remote = remote
    }
}

/// PendingKeyValueStore syncs with iCloud and waits for its first sync until the test lets it
/// end, which it tells the observers of the store.
private final class PendingKeyValueStore: KeyValueStore {
    private let state = Mutex<(waiting: Bool, handlers: [@Sendable (KeyValueChange) -> Void])>((true, []))
    private let memory = MemoryKeyValueStore()

    var isSyncing: Bool { true }
    var isWaitingForFirstSync: Bool { state.withLock { $0.waiting } }

    func data(forKey key: String) -> Data? { memory.data(forKey: key) }
    func set(_ data: Data, forKey key: String) { memory.set(data, forKey: key) }
    func remove(forKey key: String) { memory.remove(forKey: key) }
    func synchronize() {}

    func onExternalChange(_ handler: @escaping @Sendable (KeyValueChange) -> Void) -> KeyValueObservation {
        state.withLock { $0.handlers.append(handler) }
        return KeyValueObservation {}
    }

    /// endFirstSync lets the store meet the other devices.
    func endFirstSync() {
        let handlers = state.withLock { state in
            state.waiting = false
            return state.handlers
        }
        for handler in handlers { handler(.initialSync([])) }
    }
}

/// defaults are user defaults of their own, which no other test reads.
private func defaults() throws -> UserDefaults {
    try #require(UserDefaults(suiteName: "FolderKeeperTests.\(UUID().uuidString)"))
}

@MainActor @Suite struct FolderKeeperTests {
    @Test func addsTheFolderTheMachineInspected() async throws {
        let transport = FakeTransport()
        transport.on(
            "GET", "/v1/folders/inspect",
            answer: Hubloo_V1_InspectFolderResponse.with {
                $0.path = "/private/tmp/api"
                $0.exists = true
                $0.isRepo = true
                $0.remote = "github.com/hubloo/api"
            })
        let store = await Store.connected(machine: "m", transport: transport)
        let settings = settingsModel()

        let added = await FolderKeeper.add("/tmp/api/", on: "m", store: store, settings: settings, now: now)

        #expect(added)
        let folder = try #require(settings.settings.folders.folders.first)
        #expect(folder.paths == ["m": "/private/tmp/api"], "the path the sessions of the folder are given")
        #expect(folder.remote == "github.com/hubloo/api")
        #expect(folder.name == "api")
        #expect(transport.requests.first?.path == "/v1/folders/inspect?path=/tmp/api")
        await store.disconnect(machine: "m")
    }

    @Test func aServiceTooOldToTellLeavesAFolderOutsideGit() async {
        let transport = FakeTransport()
        let store = await Store.connected(machine: "m", transport: transport)
        let settings = settingsModel()

        await FolderKeeper.add("/work/notes", on: "m", store: store, settings: settings, now: now)

        #expect(settings.settings.folders.folders.map(\.paths) == [["m": "/work/notes"]])
        #expect(settings.settings.folders.folders.first?.remote == "")
        await store.disconnect(machine: "m")
    }

    @Test func aMachineThatCannotTellIsAskedAgainThenAddsNothing() async {
        let transport = FakeTransport()
        transport.on("GET", "/v1/folders/inspect", failWith: "INTERNAL", status: 500)
        let store = await Store.connected(machine: "m", transport: transport)
        let settings = settingsModel()

        let added = await FolderKeeper.add(
            "/work/api", on: "m", store: store, settings: settings, now: now, retryDelays: [.milliseconds(1)])

        #expect(!added)
        #expect(settings.settings.folders.folders.isEmpty, "never a folder outside git by mistake")
        #expect(transport.requests.count == 2)
        await store.disconnect(machine: "m")
    }

    @Test func aMachineThatTellsOnASecondTryAddsTheFolderInGit() async {
        let transport = FakeTransport()
        let tries = Mutex(0)
        transport.on("GET", "/v1/folders/inspect") { _ in
            let attempt = tries.withLock { tries in
                tries += 1
                return tries
            }
            if attempt == 1 { throw FakeTransport.Failure(status: 500, code: "INTERNAL") }
            return inspected("/work/api", remote: "github.com/hubloo/api")
        }
        let store = await Store.connected(machine: "m", transport: transport)
        let settings = settingsModel()

        await FolderKeeper.add(
            "/work/api", on: "m", store: store, settings: settings, now: now, retryDelays: [.milliseconds(1)])

        #expect(settings.settings.folders.folders.map(\.remote) == ["github.com/hubloo/api"])
        await store.disconnect(machine: "m")
    }

    @Test func aFolderTheListHoldsAsksNothing() async {
        let transport = FakeTransport()
        let store = await Store.connected(machine: "m", transport: transport)
        let settings = settingsModel()
        try? settings.update { $0.folders.add("/work/api", on: "m", identity: .none, now: now) }

        #expect(await FolderKeeper.add("/work/api", on: "m", store: store, settings: settings))
        #expect(transport.requests.isEmpty)
        await store.disconnect(machine: "m")
    }

    @Test func addsTheFolderOfTheSessionAChatIsMadeFrom() async {
        let transport = FakeTransport()
        let store = await Store.connected(
            machine: "m", transport: transport, sessions: [session("a", cwd: "/work/api")])
        let settings = settingsModel()

        await FolderKeeper.addFolder(of: "a", store: store, settings: settings)
        await FolderKeeper.addFolder(of: "gone", store: store, settings: settings)

        #expect(settings.settings.folders.folders.map(\.paths) == [["m": "/work/api"]])
        await store.disconnect(machine: "m")
    }

    @Test func seedsWithTheFoldersOfTheChatsMadeInHubloo() async {
        let transport = FakeTransport()
        let sessions = [
            session("a", cwd: "/work/api", minutesAgo: 30), session("b", cwd: "/work/landing/", minutesAgo: 5),
            session("c", cwd: "/work/api/", minutesAgo: 1), session("imported", cwd: "/work/old", imported: true),
            session("agent", cwd: "/work/agent", parent: "a"), session("other", cwd: "/srv/box", machine: "o"),
        ]
        let store = await Store.connected(machine: "m", transport: transport, sessions: sessions)
        let settings = settingsModel()

        await FolderKeeper.seed("m", store: store, settings: settings, now: now)

        #expect(settings.settings.folders.folders.map(\.name) == ["api", "landing"], "the one active last on top")
        await store.disconnect(machine: "m")
    }

    @Test func seedsNeitherAFolderGoneNorOneTheMachineCannotTell() async {
        let transport = FakeTransport()
        transport.on("GET", "/v1/folders/inspect") { request in
            if request.path.hasSuffix("gone") { return inspected("/work/gone", exists: false) }
            if request.path.hasSuffix("slow") { throw FakeTransport.Failure(status: 500, code: "INTERNAL") }
            return inspected("/work/api")
        }
        let sessions = [
            session("a", cwd: "/work/api"), session("b", cwd: "/work/gone"), session("c", cwd: "/work/slow"),
        ]
        let store = await Store.connected(machine: "m", transport: transport, sessions: sessions)
        let settings = settingsModel()

        let complete = await FolderKeeper.seed("m", store: store, settings: settings, now: now)

        #expect(!complete, "the slow folder is asked again at the next filling")
        #expect(settings.settings.folders.folders.map(\.name) == ["api"])
        await store.disconnect(machine: "m")
    }

    @Test func keepsTheLatestFoldersThatFit() {
        let long = String(repeating: "x", count: 400)
        let entries = (0..<600).map { (path: "/work/\(long)/f\($0)", identity: FolderIdentity.none) }

        let list = FolderKeeper.adding(entries, on: "m", to: FolderList(), now: now)

        #expect(!list.folders.isEmpty)
        #expect(list.folders.count < entries.count)
        #expect(list.folders.first?.paths["m"] == entries.last?.path, "the one active last on top")
        #expect(list.folder(at: entries[0].path, on: "m") == nil, "the oldest left out")
        #expect(list.fitted() == list)
        let oneMore = FolderKeeper.adding(
            Array(entries.suffix(list.folders.count + 1)), on: "m", to: FolderList(), now: now)
        #expect(oneMore.folders.count == list.folders.count, "as many as fit, no fewer")
    }

    @Test func fillsOnceAMachineIsLiveAndRemembersItOnTheDevice() async throws {
        let transport = FakeTransport()
        let sessions = [session("a", cwd: "/work/api")]
        transport.on("GET", "/v1/sessions", answer: Hubloo_V1_ListSessionsResponse.with { $0.sessions = sessions })
        transport.on("GET", "/v1/folders/inspect", answer: inspected("/work/api"))
        let store = Store()
        await store.connect(
            machine: "m", client: ServiceClient(transport: transport), transport: ScriptedStreamTransport())
        let defaults = try defaults()
        let settings = settingsModel()

        let keeper = Task { await FolderKeeper.run(store: store, settings: settings, defaults: defaults) }
        await eventually("the folder filled") { !settings.settings.folders.folders.isEmpty }
        await eventually("the machine remembered") { defaults.stringArray(forKey: FolderKeeper.seededKey) == ["m"] }
        keeper.cancel()

        let again = settingsModel()
        let second = Task { await FolderKeeper.run(store: store, settings: again, defaults: defaults) }
        await letRun(turns: 50)
        second.cancel()
        #expect(again.settings.folders.folders.isEmpty, "a machine fills the list once per device")
        await store.disconnect(machine: "m")
    }

    @Test func waitsForTheSettingsToMeetThoseOfTheOtherDevices() async throws {
        let transport = FakeTransport()
        let sessions = [session("a", cwd: "/work/api")]
        transport.on("GET", "/v1/sessions", answer: Hubloo_V1_ListSessionsResponse.with { $0.sessions = sessions })
        transport.on("GET", "/v1/folders/inspect", answer: inspected("/work/api"))
        let store = Store()
        await store.connect(
            machine: "m", client: ServiceClient(transport: transport), transport: ScriptedStreamTransport())
        await eventually("the machine live") { store.connectionStates["m"] == .live }
        let cloud = PendingKeyValueStore()
        let settings = SettingsModel(store: KeyValueSettingsStore(store: cloud))
        let observing = Task { await settings.observe() }
        let keeper = Task { await FolderKeeper.run(store: store, settings: settings, defaults: try defaults()) }

        await letRun(turns: 50)
        #expect(settings.settings.folders.folders.isEmpty)
        #expect(!transport.requests.contains { $0.path.hasPrefix("/v1/folders") }, "nothing asked while pending")
        cloud.endFirstSync()
        await eventually("the folder filled") { !settings.settings.folders.folders.isEmpty }

        keeper.cancel()
        observing.cancel()
        await store.disconnect(machine: "m")
    }

    @Test func leavesOutWhatTheListHoldsAndWhatTheUserRemoved() {
        var folders = FolderList()
        folders.add("/work/api", on: "m", identity: .none, now: now)
        folders.remove(folders.add("/work/gone", on: "m", identity: .none, now: now))
        let sessions = [
            session("a", cwd: "/work/api"), session("b", cwd: "/work/gone"), session("c", cwd: "/work/new"),
            session("d", cwd: ""),
        ]

        #expect(FolderKeeper.seedPaths(of: sessions, on: "m", folders: folders) == ["/work/new"])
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
