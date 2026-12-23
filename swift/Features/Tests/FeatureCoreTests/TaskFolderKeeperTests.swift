import FeatureTesting
import Foundation
import Kit
import Synchronization
import Testing

@testable import FeatureCore

private let now = Date(timeIntervalSince1970: 1_000_000)

/// Disk is what git says of the folders of the machine: each lies in the closest of its repositories, or
/// outside git.
private struct Disk: Sendable {
    /// repositories are the remotes of the repositories, by the path of their top; empty without one.
    let repositories = [
        "/work/api": "github.com/hubloo/api", "/work/app": "github.com/hubloo/app",
        "/work/device": "github.com/hubloo/device", "/work/hubloo": "github.com/hubloo/hubloo",
        "/work/hubloo-site": "github.com/hubloo/site", "/work/hubloo/.worktrees/feat": "github.com/hubloo/hubloo",
        "/work/local": "",
    ]

    /// inspect is what the machine answers of the folder at path.
    func inspect(_ path: String) -> Hubloo_V1_InspectFolderResponse {
        .with {
            $0.path = path
            $0.exists = path != "/work/gone"
            let above = repositories.keys.filter { path == $0 || path.hasPrefix($0 + "/") }
            guard let top = above.max(by: { $0.count < $1.count }) else { return }
            $0.isRepo = true
            $0.remote = repositories[top] ?? ""
            $0.place = String(path.dropFirst(top.count + 1))
            $0.worktree = top.contains("/.worktrees/")
        }
    }

    /// folder is the folder at path as the service keeps it in a task.
    func folder(_ path: String) -> Hubloo_V1_TaskFolder {
        let inspected = inspect(FolderPath.key(path))
        return .with {
            $0.name = FolderPath.name(of: path) ?? path
            $0.path = path
            $0.remote = inspected.remote
            $0.place = inspected.place
        }
    }
}

private func task(_ id: String, folders paths: [String]) -> Hubloo_V1_Task {
    .with {
        $0.id = id
        $0.spaceID = "spc_1"
        $0.folders = paths.map(Disk().folder)
    }
}

/// Desk is an app whose tasks a scripted service holds, on the machine of Disk.
@MainActor private final class Desk {
    let transport = FakeTransport()
    let stream = ScriptedStreamTransport()
    let store = Store()
    let settings: SettingsModel
    private var changes: Int64 = 0
    private var keeper: Task<Void, Never>?

    init(
        settings: SettingsModel = SettingsModel(store: KeyValueSettingsStore(store: MemoryKeyValueStore())),
        tasks: [Hubloo_V1_Task] = []
    ) async {
        self.settings = settings
        transport.on("GET", "/v1/sessions", answer: Hubloo_V1_ListSessionsResponse())
        transport.on(
            "GET", "/v1/spaces", answer: Hubloo_V1_ListSpacesResponse.with { $0.spaces = [.with { $0.id = "spc_1" }] })
        transport.on("GET", "/v1/folders/inspect") { request in
            Disk().inspect(String(request.path.split(separator: "=", maxSplits: 1).last ?? ""))
        }
        hold(tasks)
        await store.connect(machine: "m", client: ServiceClient(transport: transport), transport: stream)
        store.followTasks(of: "m")
        await eventually("the tasks read, the machine live") {
            store.tasks.tree(of: "spc_1")?.tasks.count == tasks.count && store.connectionStates["m"] == .live
        }
    }

    private func hold(_ tasks: [Hubloo_V1_Task]) {
        transport.on("GET", "/v1/spaces/spc_1/tasks", answer: Hubloo_V1_ListTasksResponse.with { $0.tasks = tasks })
    }

    /// change makes the service hold tasks and say that they changed, as after the tool of an agent.
    func change(_ tasks: [Hubloo_V1_Task]) {
        hold(tasks)
        changes += 1
        stream.connection.push(
            .event(
                .with {
                    $0.seq = changes
                    $0.taskChanged = .with { $0.spaceID = "spc_1" }
                }))
    }

    func keep(retryDelays: [Duration] = [.milliseconds(1)]) {
        keeper = Task { [store, settings] in
            await FolderKeeper.followTasks(store: store, settings: settings, retryDelays: retryDelays)
        }
    }

    /// list puts the folder at path in the list of the user, who then removes it when asked.
    func list(_ path: String, removed: Bool = false) {
        try? settings.update { settings in
            let id = settings.folders.add(path, on: "m", identity: FolderIdentity(Disk().inspect(path)), now: now)
            if removed { settings.folders.remove(id) }
        }
    }

    /// names are the folders of the list, in its order.
    var names: [String] { settings.settings.folders.folders.map(\.name) }

    /// inspected are the paths the machine was asked about, in order.
    var inspected: [String] {
        transport.requests.compactMap { request in
            request.path.hasPrefix("/v1/folders/inspect")
                ? String(request.path.split(separator: "=", maxSplits: 1).last ?? "") : nil
        }
    }

    func close() async {
        keeper?.cancel()
        await store.disconnect(machine: "m")
    }
}

/// What the agent of a small chat adds to a task joins the folders of the user, and what they removed
/// never comes back.
@MainActor @Suite struct TaskFolderKeeperTests {
    @Test func theFoldersAnAgentAddsToATaskJoinTheListInTheirOrder() async throws {
        let desk = await Desk(tasks: [task("migrate", folders: [])])
        desk.keep()

        desk.change([task("migrate", folders: ["/work/api", "/work/app", "/work/device"])])

        await eventually("the folders in the list") { desk.names.count == 3 }
        #expect(desk.names == ["api", "app", "device"])
        let first = try #require(desk.settings.settings.folders.folders.first)
        #expect(first.paths == ["m": "/work/api"])
        #expect(first.remote == "github.com/hubloo/api", "so that it joins the same folder of another machine")
        await desk.close()
    }

    @Test func aFolderTheUserRemovedNeverComesBack() async {
        let desk = await Desk(tasks: [task("migrate", folders: ["/work/api", "/work/app"])])
        desk.keep()
        await eventually("the folders in the list") { desk.names.count == 2 }

        try? desk.settings.update { settings in
            if let api = settings.folders.folder(at: "/work/api", on: "m") { settings.folders.remove(api.id) }
        }
        desk.change([
            task("migrate", folders: ["/work/api", "/work/app"]),
            task("other", folders: ["/work/api", "/work/api/apps/mac", "/work/device"]),
        ])

        await eventually("the other folder in the list") { desk.names.contains("device") }
        #expect(desk.names == ["device", "app"])
        await desk.close()
    }

    @Test(arguments: [false, true])
    func aRepositoryJoinsWhateverWiderFolderHoldsIt(removed: Bool) async {
        let desk = await Desk()
        desk.list("/work", removed: removed)
        desk.list("/work/device", removed: true)
        desk.keep()

        desk.change([
            task("migrate", folders: ["/work/api", "/work/local", "/work/device"]),
            task("mac", folders: ["/work/api/apps/mac", "/work/notes"]),
        ])

        await eventually("the repositories in the list") { desk.names.count >= (removed ? 2 : 3) }
        #expect(desk.names == ["api", "local"] + (removed ? [] : ["work"]), "with a remote or without")
        #expect(
            desk.inspected == ["/work/api", "/work/local", "/work/notes"],
            "neither the one the user removed itself nor the place in another are asked about")
        await desk.close()
    }

    @Test(arguments: [false, true])
    func aPlaceInARepositoryOfTheUserStaysOut(removed: Bool) async {
        let desk = await Desk()
        desk.list("/work/hubloo", removed: removed)
        desk.list("/work/local", removed: removed)
        desk.keep()

        desk.change([
            task(
                "mac",
                folders: ["/work/hubloo/apps/mac", "/work/hubloo/", "/work/local/apps/mac", "/work/hubloo-site"])
        ])

        await eventually("the folder beside it in the list") { desk.names.contains("hubloo-site") }
        #expect(desk.names == ["hubloo-site"] + (removed ? [] : ["local", "hubloo"]))
        #expect(desk.inspected == ["/work/hubloo-site"], "the others ask the machine nothing")
        await desk.close()
    }

    @Test func theMachineTellsWhereAFolderKeptByItsPathAloneLies() async {
        let desk = await Desk()
        desk.list("/work/local")
        desk.keep()
        let bare = Hubloo_V1_Task.with {
            ($0.id, $0.spaceID) = ("bare", "spc_1")
            $0.folders = ["/work/local/apps/mac", "/work/api"].map { path in .with { $0.path = path } }
        }

        desk.change([bare])

        await eventually("the repository in the list") { desk.names.contains("api") }
        #expect(desk.names == ["api", "local"])
        #expect(desk.inspected == ["/work/local/apps/mac", "/work/api"])
        await desk.close()
    }

    @Test func aLinkedWorktreeInAFolderOfTheListStaysOut() async {
        let desk = await Desk()
        desk.list("/work/hubloo")
        desk.keep()

        desk.change([
            task(
                "feat",
                folders: ["/work/hubloo/.worktrees/feat", "/work/hubloo/.worktrees/feat/apps/mac", "/work/api"])
        ])

        await eventually("the repository in the list") { desk.names.contains("api") }
        #expect(desk.names == ["api", "hubloo"], "its clone is there")
        await desk.close()
    }

    @Test func aFolderRemovedWhileTheMachineAnswersStaysOut() async {
        let settings = SettingsModel(store: KeyValueSettingsStore(store: MemoryKeyValueStore()))
        let desk = await Desk(settings: settings)
        desk.transport.on("GET", "/v1/folders/inspect") { request in
            Hubloo_V1_InspectFolderResponse.with {
                $0.path = request.path.hasSuffix("link") ? "/work/api" : "/work/app"
                $0.exists = true
            }
        }
        try? settings.update { settings in
            settings.folders.remove(settings.folders.add("/work/api", on: "m", identity: .none, now: now))
        }
        desk.keep()

        desk.change([task("migrate", folders: ["/work/link", "/work/app"])])

        await eventually("the other folder in the list") { !desk.names.isEmpty }
        #expect(desk.names == ["app"], "the link leads to the folder the user removed")
        await desk.close()
    }

    @Test func aFolderGoneFromTheDiskStaysOutAndIsAskedOnce() async {
        let desk = await Desk(tasks: [task("old", folders: ["/work/gone"])])
        desk.keep()
        await eventually("the folder asked") { desk.inspected == ["/work/gone"] }

        desk.change([task("old", folders: ["/work/gone"]), task("new", folders: ["/work/api"])])

        await eventually("the other folder in the list") { !desk.names.isEmpty }
        #expect(desk.names == ["api"])
        #expect(desk.inspected == ["/work/gone", "/work/api"])
        await desk.close()
    }

    @Test func aMachineThatCannotTellIsAskedAgainWithoutHoldingTheOthersBack() async {
        let desk = await Desk(tasks: [task("migrate", folders: ["/work/slow", "/work/api"])])
        let isBusy = Mutex(true)
        desk.transport.on("GET", "/v1/folders/inspect") { request in
            let slow = request.path.hasSuffix("slow")
            if slow, isBusy.withLock({ $0 }) {
                isBusy.withLock { $0 = false }
                throw FakeTransport.Failure(status: 500, code: "INTERNAL")
            }
            return Hubloo_V1_InspectFolderResponse.with {
                $0.path = slow ? "/work/slow" : "/work/api"
                $0.exists = true
            }
        }
        desk.keep()

        await eventually("both folders in the list") { desk.names.count == 2 }
        #expect(desk.names == ["slow", "api"], "the one that answered first joined first")
        await desk.close()
    }

    @Test func nothingJoinsBeforeTheSettingsMeetThoseOfTheOtherDevices() async {
        let cloud = PendingKeyValueStore()
        let settings = SettingsModel(store: KeyValueSettingsStore(store: cloud))
        let observing = Task { await settings.observe() }
        let desk = await Desk(settings: settings, tasks: [task("migrate", folders: ["/work/api"])])
        desk.keep()

        await letRun(turns: 50)
        #expect(desk.names.isEmpty)
        #expect(desk.inspected.isEmpty, "nothing asked while pending")
        cloud.endFirstSync()
        await eventually("the folder in the list") { desk.names == ["api"] }

        observing.cancel()
        await desk.close()
    }

    @Test func aListWithNoRoomLeftForgetsNoRemovedFolder() {
        var list = FolderList()
        let long = String(repeating: "x", count: 400)
        for index in 0..<600 {
            var grown = list
            let id = grown.add("/work/\(long)/f\(index)", on: "m", identity: .none, now: now)
            if index < 10 { grown.remove(id) }
            guard grown.fitted() == grown else { break }
            list = grown
        }
        let more = (0..<10).map {
            TaskFolders.Found(path: "/work/\(long)/more\($0)", identity: .none, isRepo: true)
        }

        let tasks = TaskFolders([], on: "m")
        #expect(tasks.joining(more, to: list, now: now) == list)
        #expect(tasks.joining(more, to: FolderList(), now: now).folders.count == 10)
    }
}
