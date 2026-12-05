import Foundation
import Testing

@testable import Kit

private let start = Date(timeIntervalSinceReferenceDate: 1000)
private let hubloo = FolderIdentity(remote: "github.com/hubloo/hubloo")

/// ids makes the ids f1, f2… in turn.
private final class IDs: @unchecked Sendable {
    private var next = 0

    func make() -> String {
        next += 1
        return "f\(next)"
    }
}

@Suite struct FolderListTests {
    @Test func addsANewFolderOnTopNamedAfterItsPath() {
        let ids = IDs()
        var list = FolderList()

        let first = list.add("/work/api/", on: "mch_a", identity: .none, now: start, makeID: ids.make)
        let second = list.add("/work/docs", on: "mch_a", identity: hubloo, now: start, makeID: ids.make)

        #expect(list.folders.map(\.id) == [second, first])
        let api = list.folder(first)
        #expect(api?.name == "api")
        #expect(api?.paths == ["mch_a": "/work/api"])
        #expect(api?.created == start)
        #expect(list.folder(second)?.remote == "github.com/hubloo/hubloo")
    }

    @Test func aPathItHoldsChangesNothing() {
        let ids = IDs()
        var list = FolderList()
        let id = list.add("/work/api", on: "mch_a", identity: .none, now: start, makeID: ids.make)
        let before = list

        #expect(list.add("/work/api/", on: "mch_a", identity: hubloo, now: start, makeID: ids.make) == id)
        #expect(list == before)
    }

    @Test func thePathOfAnotherMachineJoinsTheFolderOfTheSameRepositoryAndPlace() {
        let ids = IDs()
        var list = FolderList()
        let root = list.add("/Users/a/hubloo", on: "mch_a", identity: hubloo, now: start, makeID: ids.make)
        let mac = list.add(
            "/Users/a/hubloo/apps/mac", on: "mch_a",
            identity: FolderIdentity(remote: "github.com/hubloo/hubloo", place: "apps/mac"), now: start,
            makeID: ids.make)

        let joinedRoot = list.add("/Users/b/dev/code", on: "mch_b", identity: hubloo, now: start, makeID: ids.make)
        let joinedMac = list.add(
            "/Users/b/dev/code/apps/mac", on: "mch_b",
            identity: FolderIdentity(remote: "github.com/hubloo/hubloo", place: "apps/mac"), now: start,
            makeID: ids.make)

        #expect(joinedRoot == root)
        #expect(joinedMac == mac)
        #expect(list.folders.count == 2)
        #expect(list.folder(root)?.paths == ["mch_a": "/Users/a/hubloo", "mch_b": "/Users/b/dev/code"])
        #expect(list.folder(root)?.name == "hubloo", "the folder keeps its name")
    }

    @Test func anotherRemoteIsAnotherFolderWhateverTheName() {
        let ids = IDs()
        var list = FolderList()
        let mine = list.add("/work/api", on: "mch_a", identity: hubloo, now: start, makeID: ids.make)

        let theirs = list.add(
            "/work/api", on: "mch_b", identity: FolderIdentity(remote: "github.com/other/api"), now: start,
            makeID: ids.make)

        #expect(theirs != mine)
        #expect(list.folders.count == 2)
    }

    @Test func outsideGitTheSameNameIsTheSameFolder() {
        let ids = IDs()
        var list = FolderList()
        let notes = list.add("/Users/a/notes", on: "mch_a", identity: .none, now: start, makeID: ids.make)

        #expect(list.add("/Volumes/b/notes", on: "mch_b", identity: .none, now: start, makeID: ids.make) == notes)
    }

    @Test func aRepositoryAndAFolderOutsideGitAreTwoFolders() {
        let ids = IDs()
        var list = FolderList()
        let repo = list.add("/work/api", on: "mch_a", identity: hubloo, now: start, makeID: ids.make)

        #expect(list.add("/work/api", on: "mch_b", identity: .none, now: start, makeID: ids.make) != repo)
    }

    @Test func aLinkedWorktreeJoinsNoFolderAndNoneJoinsIt() {
        let ids = IDs()
        var list = FolderList()
        let worktree = FolderIdentity(remote: "github.com/hubloo/hubloo", worktree: true)
        let root = list.add("/work/hubloo", on: "mch_a", identity: hubloo, now: start, makeID: ids.make)

        let linked = list.add("/tmp/wt-feat", on: "mch_b", identity: worktree, now: start, makeID: ids.make)
        let other = list.add("/Users/c/hubloo", on: "mch_c", identity: hubloo, now: start, makeID: ids.make)

        #expect(linked != root)
        #expect(other == root, "the root joins the root, not the worktree")
        #expect(list.folder(linked)?.paths == ["mch_b": "/tmp/wt-feat"])
    }

    @Test func aFolderWithAPathOnTheMachineIsNoCandidate() {
        let ids = IDs()
        var list = FolderList()
        let first = list.add("/work/hubloo", on: "mch_a", identity: hubloo, now: start, makeID: ids.make)

        let clone = list.add("/other/hubloo", on: "mch_a", identity: hubloo, now: start, makeID: ids.make)

        #expect(clone != first)
        #expect(list.folders.count == 2)
    }

    @Test func theFirstCandidateInTheOrderOfTheListWins() {
        let ids = IDs()
        var list = FolderList()
        let older = list.add("/a/hubloo", on: "mch_a", identity: hubloo, now: start, makeID: ids.make)
        let newer = list.add("/b/hubloo", on: "mch_a", identity: hubloo, now: start, makeID: ids.make)
        #expect(list.folders.map(\.id) == [newer, older])

        #expect(list.add("/c/hubloo", on: "mch_b", identity: hubloo, now: start, makeID: ids.make) == newer)
    }

    @Test func removingForgetsTheFolderOnEveryMachineAndRemembersItsPaths() {
        let ids = IDs()
        var list = FolderList()
        let id = list.add("/a/hubloo", on: "mch_a", identity: hubloo, now: start, makeID: ids.make)
        list.add("/b/hubloo", on: "mch_b", identity: hubloo, now: start, makeID: ids.make)

        list.remove(id)

        #expect(list.folders.isEmpty)
        #expect(list.isRemoved("/a/hubloo/", on: "mch_a"))
        #expect(list.isRemoved("/b/hubloo", on: "mch_b"))
        #expect(!list.isRemoved("/b/hubloo", on: "mch_a"))
    }

    @Test func aNewChatInARemovedFolderAddsItAgain() {
        let ids = IDs()
        var list = FolderList()
        list.remove(list.add("/a/hubloo", on: "mch_a", identity: hubloo, now: start, makeID: ids.make))

        let again = list.add("/a/hubloo", on: "mch_a", identity: hubloo, now: start, makeID: ids.make)

        #expect(list.folders.map(\.id) == [again])
        #expect(!list.isRemoved("/a/hubloo", on: "mch_a"))
    }

    @Test func remembersTheLatestRemovedPathsOnly() {
        var list = FolderList()
        for index in 0...FolderList.maximumRemoved {
            list.remove(list.add("/f\(index)", on: "mch_a", identity: .none, now: start))
        }

        #expect(list.removed.count == FolderList.maximumRemoved)
        #expect(!list.isRemoved("/f0", on: "mch_a"))
        #expect(list.isRemoved("/f\(FolderList.maximumRemoved)", on: "mch_a"))
    }

    @Test func movesAsADragDoes() {
        let ids = IDs()
        var list = FolderList()
        for name in ["c", "b", "a"] { list.add("/\(name)", on: "mch_a", identity: .none, now: start, makeID: ids.make) }
        #expect(list.folders.map(\.name) == ["a", "b", "c"])

        list.move(fromOffsets: IndexSet(integer: 0), toOffset: 3)

        #expect(list.folders.map(\.name) == ["b", "c", "a"])
    }

    @Test func trimsTheOldestRemovedPathsToFit() {
        var list = FolderList()
        list.removed = (0..<8).map { RemovedFolder(machineID: "mch_a", path: "/r\($0)") }
        list.add("/kept", on: "mch_a", identity: .none, now: start)

        let trimmed = list.trimmed(toFit: 5) { $0.removed.count }

        #expect(trimmed?.removed.map(\.path) == ["/r3", "/r4", "/r5", "/r6", "/r7"])
        #expect(trimmed?.folders == list.folders)
        #expect(list.trimmed(toFit: 0) { $0.folders.count } == nil, "the folders alone are too many")
    }

    @Test func readsAFolderThatLacksFields() throws {
        let folder = try JSONDecoder().decode(Folder.self, from: Data(#"{"id":"f","paths":{"m":"/work/api"}}"#.utf8))

        #expect(folder.name == "api")
        #expect(folder.remote.isEmpty)
        #expect(!folder.worktree)
        #expect(folder.created == .distantPast)
    }

    @Test func takesTheIdentityAMachineInspected() {
        let inspected = Hubloo_V1_InspectFolderResponse.with {
            $0.remote = "github.com/hubloo/hubloo"
            $0.place = "apps/mac"
            $0.worktree = true
        }

        #expect(
            FolderIdentity(inspected)
                == FolderIdentity(remote: "github.com/hubloo/hubloo", place: "apps/mac", worktree: true))
    }
}

@Suite struct ProjectClientTests {
    private let transport = FakeHTTPTransport()

    @Test func inspectsAFolderWithItsPathEscaped() async throws {
        transport.on(
            "GET", "/v1/folders/inspect",
            answer: Hubloo_V1_InspectFolderResponse.with {
                $0.path = "/private/tmp/a b"
                $0.exists = true
            })

        let got = try await ServiceClient(transport: transport).inspectFolder("/tmp/a b&c")

        #expect(got.path == "/private/tmp/a b")
        #expect(transport.requests.first?.path == "/v1/folders/inspect?path=/tmp/a%20b%26c")
    }

    @Test func inspectsAFolderAskingForItsWorksites() async throws {
        transport.on(
            "GET", "/v1/folders/inspect",
            answer: Hubloo_V1_InspectFolderResponse.with {
                $0.path = "/repo"
                $0.exists = true
                $0.branch = "feat/login"
                $0.worksites = [
                    .with {
                        $0.provider = "colony"; $0.title = "Colony"; $0.base = "main"
                    }
                ]
            })

        let got = try await ServiceClient(transport: transport).inspectFolder("/repo", worksites: true)

        #expect(got.branch == "feat/login")
        #expect(got.worksites.map(\.provider) == ["colony"])
        #expect(transport.requests.first?.path == "/v1/folders/inspect?path=/repo&worksites=true")
    }
}

@Suite struct FolderListFitTests {
    private let long = String(repeating: "x", count: 400)

    @Test func dropsTheOldestRemovedPathsToHoldInItsSection() throws {
        var list = FolderList()
        list.add("/kept", on: "m", identity: .none, now: start)
        list.removed = (0..<600).map { RemovedFolder(machineID: "m", path: "/\(long)/\($0)") }

        let fitted = try #require(list.fitted())

        #expect(fitted.folders == list.folders)
        #expect(fitted.removed.count < list.removed.count)
        #expect(fitted.removed.last == list.removed.last, "the latest removed kept")
        var settings = AppSettings()
        settings.folders = fitted
        #expect(try SettingsCodec.encode(.folders, of: settings).count <= SettingsSection.maximumSize)
    }

    @Test func aListThatHoldsLeavesAsItIs() {
        var list = FolderList()
        list.add("/kept", on: "m", identity: .none, now: start)
        list.remove(list.add("/gone", on: "m", identity: .none, now: start))

        #expect(list.fitted() == list)
    }

    @Test func foldersAloneTooManyDoNotFit() {
        let folders = (0..<600).map { Folder(id: "f\($0)", name: "f", paths: ["m": "/\(long)/\($0)"], created: start) }

        #expect(FolderList(folders: folders).fitted() == nil)
    }

    @Test func tellsThePathsOfAMachineAtOnce() {
        var list = FolderList()
        list.add("/a", on: "m", identity: .none, now: start)
        list.add("/b", on: "o", identity: .none, now: start)
        list.remove(list.add("/c", on: "m", identity: .none, now: start))

        #expect(list.paths(on: "m") == ["/a"])
        #expect(list.removedPaths(on: "m") == ["/c"])
    }

    @Test func aWorktreeOutsideARemoteJoinsNoFolderOfItsName() {
        var list = FolderList()
        let plain = list.add("/work/app", on: "m", identity: .none, now: start)

        let linked = list.add("/tmp/app", on: "o", identity: FolderIdentity(worktree: true), now: start)

        #expect(linked != plain)
    }
}
