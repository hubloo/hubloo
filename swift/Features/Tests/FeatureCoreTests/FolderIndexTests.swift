import DesignSystem
import Foundation
import Kit
import Testing

@testable import FeatureCore

private let now = Date(timeIntervalSince1970: 1_000_000)
private let mac = PreviewFixtures.machineID

private func session(
    _ id: String, cwd: String = "/dev/api", machine: String = mac, state: Hubloo_V1_SessionState = .done,
    minutesAgo: Double = 0
) -> Hubloo_V1_Session {
    var session = PreviewFixtures.session(id, "Title \(id)", cwd: cwd, state: state, minutesAgo: minutesAgo, now: now)
    session.machineID = machine
    return session
}

private func folder(
    _ id: String, _ paths: [String: String], remote: String = "", minutesAgo: Double = 60
) -> Folder {
    Folder(
        id: id, name: FolderPath.name(of: paths.values.sorted().first ?? "") ?? id, remote: remote, paths: paths,
        created: now.addingTimeInterval(-minutesAgo * 60))
}

private func pull(_ number: Int32, _ state: Hubloo_V1_PullRequestState) -> Hubloo_V1_PullRequest {
    .with {
        $0.number = number
        $0.state = state
    }
}

private func git(
    _ sessionID: String, root: String = "/dev/api", worktree: String = "", branch: String = "main",
    isRepo: Bool = true, pullRequest: Hubloo_V1_PullRequest? = nil
) -> Hubloo_V1_GitState {
    .with {
        $0.sessionID = sessionID
        $0.isRepo = isRepo
        $0.root = isRepo ? root : ""
        $0.cwd = root
        $0.worktree = worktree
        $0.branch = branch
        if let pullRequest { $0.pullRequest = pullRequest }
    }
}

private func lookup(_ folders: [Folder], _ states: [Hubloo_V1_GitState] = []) -> FolderLookup {
    FolderLookup(
        folders: FolderList(folders: folders),
        gitStates: Dictionary(uniqueKeysWithValues: states.map { ($0.sessionID, $0) }))
}

@Suite struct FolderIndexTests {
    @Test func listsTheFoldersOfTheUserInTheirOrderWithTheSessionsCreatedInThem() {
        let lookup = lookup([
            folder("landing", [mac: "/dev/landing"]), folder("api", [mac: "/dev/api"]),
            folder("empty", [mac: "/dev/empty"]),
        ])
        let folders = FolderIndex.folders(
            from: [
                session("a", cwd: "/dev/api", minutesAgo: 30), session("b", cwd: "/dev/api/", minutesAgo: 5),
                session("c", cwd: "/dev/landing", minutesAgo: 10), session("d", cwd: "/dev/other"),
                session("e", cwd: ""),
            ], lookup: lookup)

        #expect(folders.map(\.id) == ["landing", "api", "empty"])
        #expect(folders[1].sessions.map(\.id) == ["b", "a"])
        #expect(folders[2].sessions.isEmpty, "a folder outlives its sessions")
    }

    @Test func gathersTheSessionsOfEveryMachineByThePathOfTheFolderThere() {
        let lookup = lookup([folder("api", [mac: "/dev/api", "box": "/srv/code"])])
        let folders = FolderIndex.folders(
            from: [
                session("a", minutesAgo: 10), session("b", cwd: "/srv/code", machine: "box"),
                session("c", cwd: "/dev/api", machine: "box"),
            ], lookup: lookup)

        #expect(folders[0].sessions.map(\.id) == ["b", "a"])
    }

    @Test func aSessionBelongsToTheFolderItWasCreatedInWhereverItsAgentMoved() {
        let lookup = lookup(
            [folder("api", [mac: "/dev/api"])],
            [git("a", root: "/dev/api/.worktrees/x", worktree: "x", branch: "x"), git("b", branch: "main")])
        let folders = FolderIndex.folders(
            from: [session("a", minutesAgo: 1), session("b", minutesAgo: 5)], lookup: lookup)

        #expect(folders[0].sessions.map(\.id) == ["a", "b"])
        #expect(folders[0].branch == "main", "the branch of the main working tree")
    }

    @Test func aFolderMadeInAWorktreeShowsItsBranch() {
        var made = folder("wt", [mac: "/dev/api/.worktrees/x"])
        made.worktree = true
        let lookup = lookup([made], [git("a", root: "/dev/api/.worktrees/x", worktree: "x", branch: "feat/x")])

        let folders = FolderIndex.folders(from: [session("a", cwd: "/dev/api/.worktrees/x")], lookup: lookup)

        #expect(folders[0].branch == "feat/x")
    }

    @Test func aSubfolderIsAFolderOfItsOwn() {
        let lookup = lookup([folder("api", [mac: "/dev/api"]), folder("mac", [mac: "/dev/api/apps/mac"])])
        let folders = FolderIndex.folders(from: [session("a", cwd: "/dev/api/apps/mac")], lookup: lookup)

        #expect(folders[0].sessions.isEmpty)
        #expect(folders[1].sessions.map(\.id) == ["a"])
    }

    @Test func showsTheMostImportantStateAndTheRemote() {
        let lookup = lookup([folder("api", [mac: "/dev/api"], remote: "github.com/hubloo/api")])
        let group = FolderIndex.folders(
            from: [session("a", state: .working), session("b", state: .failed), session("c")], lookup: lookup)[0]

        #expect(group.status() == .failed)
        let summary = group.summary(now: now)
        #expect(summary.remote == "hubloo/api")
        #expect(summary.isRepo)
        #expect(summary.sessionCount == 3)
        #expect(summary.name == "api")
    }

    @Test func aFolderWithoutSessionsIsAsOldAsItsAddition() {
        let group = FolderIndex.folders(from: [], lookup: lookup([folder("api", [mac: "/dev/api"], minutesAgo: 120)]))[
            0]

        #expect(group.lastActivity == now.addingTimeInterval(-7200))
        #expect(group.status() == nil)
        #expect(!group.summary(now: now).isRepo, "nothing tells it is a repository")
    }

    @Test func aRepositoryWithoutRemoteSaysSoThroughTheGitOfItsSessions() {
        let group = FolderIndex.folders(
            from: [session("a")], lookup: lookup([folder("api", [mac: "/dev/api"])], [git("a")]))[0]

        #expect(group.summary(now: now).isRepo)
        #expect(group.summary(now: now).remote == nil)
    }

    @Test func countsTheOpenPullRequestsOnce() {
        let pulls: [String: Hubloo_V1_PullRequest] = [
            "a": pull(7, .open), "b": pull(7, .open), "c": pull(8, .draft), "d": pull(9, .merged),
            "e": pull(10, .closed),
        ]
        let states = pulls.map { id, pullRequest in
            git(id, branch: "feat/\(pullRequest.number)", pullRequest: pullRequest)
        }
        let lookup = lookup([folder("api", [mac: "/dev/api"])], states + [git("f")])
        let folders = FolderIndex.folders(from: ["a", "b", "c", "d", "e", "f"].map { session($0) }, lookup: lookup)

        #expect(folders[0].openPullRequests == 2)
        #expect(folders[0].summary(now: now).pullRequestCount == 2)
    }

    @Test func aSessionShowsTheNameOfItsFolderElseTheNameOfItsPath() {
        var renamed = folder("api", [mac: "/dev/api"])
        renamed.name = "hubloo"
        let lookup = lookup([renamed], [git("b", isRepo: false)])

        let inFolder = SessionPresentation.summary(of: session("a"), now: now, lookup: lookup)
        let outside = SessionPresentation.summary(
            of: session("b", cwd: "/Users/me/Desktop/finder-kit/"), now: now, lookup: lookup)

        #expect(inFolder.folder == "hubloo")
        #expect(outside.folder == "finder-kit")
        #expect(outside.branch == nil)
        #expect(SessionPresentation.place(of: session("a"), lookup: lookup) == "hubloo")
        #expect(lookup.folder(of: session("b", cwd: "/elsewhere")) == nil)
    }

    @MainActor @Test func readsTheGitStatesOfTheStore() {
        let sessions = [session("a"), session("b")]
        let store = Store(
            snapshot: StoreSnapshot(machines: [mac: .init(sessions: sessions, gitStates: ["a": git("a")])]))
        let lookup = FolderLookup(store: store, folders: FolderList(), sessions: sessions)

        #expect(lookup.git(of: sessions[0])?.branch == "main")
        #expect(lookup.git(of: sessions[1]) == nil)
    }

    @Test func writesTheRemoteAsOwnerAndRepository() {
        #expect(FolderIndex.ownerAndRepository("github.com/hubloo/api") == "hubloo/api")
        #expect(FolderIndex.ownerAndRepository("gitlab.com/group/sub/api") == "group/sub/api")
        #expect(FolderIndex.ownerAndRepository("hubloo/api") == "hubloo/api")
    }

    @Test func namesTheFolder() {
        #expect(FolderIndex.name(ofFolder: "/") == "/")
        #expect(FolderIndex.name(ofFolder: "") == nil)
        #expect(FolderIndex.name(ofFolder: "/a/b/") == "b")
        #expect(FolderIndex.key(ofFolder: "/a/b/") == "/a/b")
    }

    @Test func abbreviatesTheHomeFolder() {
        #expect(PathDisplay.abbreviated("/Users/me/dev", home: "/Users/me") == "~/dev")
        #expect(PathDisplay.abbreviated("/Users/me", home: "/Users/me") == "~")
        #expect(PathDisplay.abbreviated("/Users/meta", home: "/Users/me") == "/Users/meta")
        #expect(PathDisplay.parent(of: "/Users/me/dev/api", home: "/Users/me") == "~/dev")
    }
}
