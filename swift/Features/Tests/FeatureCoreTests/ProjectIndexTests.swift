import DesignSystem
import Foundation
import Kit
import Testing

@testable import FeatureCore

private let now = Date(timeIntervalSince1970: 1_000_000)

private func session(
    _ id: String, cwd: String = "/dev/api", state: Hubloo_V1_SessionState = .done, unread: Bool = false,
    minutesAgo: Double = 0, createdMinutesAgo: Double? = nil
) -> Hubloo_V1_Session {
    PreviewFixtures.session(
        id, "Title \(id)", cwd: cwd, state: state, unread: unread, minutesAgo: minutesAgo,
        createdMinutesAgo: createdMinutesAgo, now: now)
}

@Suite struct ProjectIndexTests {
    @Test func groupsTheSessionsByFolder() {
        let projects = ProjectIndex.projects(from: [
            session("a", cwd: "/dev/api", minutesAgo: 30),
            session("b", cwd: "/dev/api/", minutesAgo: 5),
            session("c", cwd: "/dev/landing", minutesAgo: 10),
            session("d", cwd: ""),
        ])
        #expect(projects.map(\.name) == ["api", "landing"])
        #expect(projects[0].sessions.map(\.id) == ["b", "a"])
        #expect(projects[0].id == ProjectIndex.key(machineID: PreviewFixtures.machineID, folder: "/dev/api"))
    }

    @Test func showsTheMostImportantState() {
        let project = ProjectGroup(
            id: "/dev/api", name: "api",
            sessions: [session("a", state: .working), session("b", state: .failed), session("c")])
        #expect(project.status == .failed)
        #expect(project.summary(now: now).remote == nil)
        #expect(project.summary(now: now).sessionCount == 3)
    }

    @Test func countsTheOpenPullRequestsOnce() {
        let pulls: [String: Hubloo_V1_PullRequest] = [
            "a": pull(7, .open), "b": pull(7, .open), "c": pull(8, .draft), "d": pull(9, .merged),
            "e": pull(10, .closed),
        ]
        let states = pulls.map { id, pullRequest in
            git(id, branch: "feat/\(pullRequest.number)", pullRequest: pullRequest)
        }
        let lookup = lookup(
            states + [git("f")],
            projects: [
                (PreviewFixtures.machineID, project("prj_api", remote: "github.com/hubloo/api", folder: "/dev/api"))
            ])
        let projects = ProjectIndex.projects(from: ["a", "b", "c", "d", "e", "f"].map { session($0) }, lookup: lookup)
        #expect(projects.count == 1)
        #expect(projects[0].openPullRequests == 2)
        #expect(projects[0].summary(now: now).pullRequestCount == 2)
        #expect(ProjectIndex.projects(from: [session("f")], lookup: lookup)[0].summary(now: now).pullRequestCount == 0)
    }

    private func pull(_ number: Int32, _ state: Hubloo_V1_PullRequestState) -> Hubloo_V1_PullRequest {
        .with {
            $0.number = number
            $0.state = state
        }
    }

    private func git(
        _ sessionID: String, project: String = "prj_api", root: String = "/dev/api", worktree: String = "",
        branch: String = "main", isRepo: Bool = true, pullRequest: Hubloo_V1_PullRequest? = nil
    ) -> Hubloo_V1_GitState {
        .with {
            $0.sessionID = sessionID
            $0.isRepo = isRepo
            $0.projectID = isRepo ? project : ""
            $0.root = isRepo ? root : ""
            $0.cwd = root
            $0.worktree = worktree
            $0.branch = branch
            if let pullRequest { $0.pullRequest = pullRequest }
        }
    }

    private func project(_ id: String, remote: String, folder: String) -> Hubloo_V1_Project {
        .with {
            $0.id = id
            $0.remote = remote
            $0.folder = folder
            $0.name = (folder as NSString).lastPathComponent
        }
    }

    private func lookup(_ states: [Hubloo_V1_GitState], projects: [(String, Hubloo_V1_Project)] = []) -> ProjectLookup {
        ProjectLookup(
            gitStates: Dictionary(uniqueKeysWithValues: states.map { ($0.sessionID, $0) }),
            projects: Dictionary(
                uniqueKeysWithValues: projects.map {
                    (ProjectLookup.projectKey(machineID: $0.0, projectID: $0.1.id), $0.1)
                }))
    }

    @Test func groupsTheWorktreesOfARepositoryIntoItsProject() {
        let lookup = lookup(
            [
                git("a", worktree: "", branch: "main"),
                git("b", root: "/dev/api/.worktrees/x", worktree: "x", branch: "x"),
            ],
            projects: [
                (PreviewFixtures.machineID, project("prj_api", remote: "github.com/hubloo/api", folder: "/dev/api"))
            ])
        let projects = ProjectIndex.projects(
            from: [
                session("a", cwd: "/dev/api", minutesAgo: 30),
                session("b", cwd: "/dev/api/.worktrees/x", minutesAgo: 5),
            ], lookup: lookup)
        #expect(projects.map(\.id) == [ProjectIndex.key(remote: "github.com/hubloo/api")])
        #expect(projects[0].name == "api")
        #expect(projects[0].folder == "/dev/api")
        #expect(projects[0].sessions.map(\.id) == ["b", "a"])
        #expect(projects[0].summary(now: now).remote == "hubloo/api")
        #expect(projects[0].summary(now: now).branch == "main")
    }

    @Test func mergesTheClonesOfARemoteAcrossMachines() {
        var other = session("b", cwd: "/srv/api")
        other.machineID = "box"
        let remote = "github.com/hubloo/api"
        let lookup = lookup(
            [git("a"), git("b", project: "prj_box", root: "/srv/api")],
            projects: [
                (PreviewFixtures.machineID, project("prj_api", remote: remote, folder: "/dev/api")),
                ("box", project("prj_box", remote: remote, folder: "/srv/api")),
            ])
        let projects = ProjectIndex.projects(from: [session("a", minutesAgo: 10), other], lookup: lookup)
        #expect(projects.map(\.id) == [ProjectIndex.key(remote: remote)])
        #expect(projects[0].sessions.map(\.id) == ["b", "a"])
    }

    @Test func knowsALocalRepositoryByItsFolder() {
        let lookup = lookup(
            [git("a")], projects: [(PreviewFixtures.machineID, project("prj_api", remote: "", folder: "/dev/api"))])
        let projects = ProjectIndex.projects(from: [session("a")], lookup: lookup)
        #expect(projects.map(\.id) == [ProjectIndex.key(machineID: PreviewFixtures.machineID, folder: "/dev/api")])
        #expect(projects[0].summary(now: now).remote == nil)
    }

    @Test func aSessionOutsideARepositoryShowsItsFolder() {
        let lookup = lookup([git("a", isRepo: false)])
        let session = session("a", cwd: "/Users/maxime/Desktop/finder-kit/")
        #expect(ProjectIndex.projects(from: [session], lookup: lookup).isEmpty)
        let summary = SessionPresentation.summary(of: session, now: now, lookup: lookup)
        #expect(summary.project == nil)
        #expect(summary.folder == "finder-kit")
        #expect(summary.branch == nil)
        #expect(summary.place() == "finder-kit")
        #expect(SessionPresentation.place(of: session, lookup: lookup) == "finder-kit")
    }

    @Test func aSessionInAProjectShowsItsProjectNotItsFolder() {
        let lookup = lookup(
            [git("a")], projects: [(PreviewFixtures.machineID, project("prj_api", remote: "", folder: "/dev/api"))])
        let summary = SessionPresentation.summary(of: session("a"), now: now, lookup: lookup)
        #expect(summary.project != nil)
        #expect(summary.folder == nil)
    }

    @MainActor @Test func readsTheGitStatesAndTheProjectsOfTheStore() {
        let sessions = [session("a"), session("b")]
        let project = project("prj_api", remote: "github.com/hubloo/api", folder: "/dev/api")
        let store = Store(
            snapshot: StoreSnapshot(machines: [
                PreviewFixtures.machineID: .init(sessions: sessions, gitStates: ["a": git("a")], projects: [project])
            ]))
        let lookup = ProjectLookup(store: store, sessions: sessions)
        #expect(lookup.place(of: sessions[0])?.remote == "hubloo/api")
        #expect(lookup.git(of: sessions[1]) == nil)
    }

    @Test func aSessionWhoseGitIsUnknownCountsItsFolder() {
        #expect(
            ProjectLookup().place(of: session("a", cwd: "/dev/api/"))?.key
                == ProjectIndex.key(machineID: PreviewFixtures.machineID, folder: "/dev/api"))
    }

    @Test func keysALocalProjectByItsMachineAndARemoteByItself() {
        #expect(ProjectIndex.key(remote: "github.com/hubloo/api") == "remote:github.com/hubloo/api")
        #expect(ProjectIndex.key(machineID: "mac", folder: "/dev/api/") == "folder:mac:/dev/api")
        #expect(ProjectIndex.key(machineID: "mac", folder: "/a") != ProjectIndex.key(machineID: "box", folder: "/a"))
    }

    @Test func writesTheRemoteAsOwnerAndRepository() {
        #expect(ProjectIndex.ownerAndRepository("github.com/hubloo/api") == "hubloo/api")
        #expect(ProjectIndex.ownerAndRepository("gitlab.com/group/sub/api") == "group/sub/api")
        #expect(ProjectIndex.ownerAndRepository("hubloo/api") == "hubloo/api")
    }

    @Test func namesTheFolder() {
        #expect(ProjectIndex.name(ofFolder: "/") == "/")
        #expect(ProjectIndex.name(ofFolder: "") == nil)
        #expect(ProjectIndex.name(ofFolder: "/a/b/") == "b")
    }

    @Test func abbreviatesTheHomeFolder() {
        #expect(PathDisplay.abbreviated("/Users/me/dev", home: "/Users/me") == "~/dev")
        #expect(PathDisplay.abbreviated("/Users/me", home: "/Users/me") == "~")
        #expect(PathDisplay.abbreviated("/Users/meta", home: "/Users/me") == "/Users/meta")
        #expect(PathDisplay.parent(of: "/Users/me/dev/api", home: "/Users/me") == "~/dev")
    }
}
