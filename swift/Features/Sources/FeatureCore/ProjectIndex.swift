import DesignSystem
import Foundation
import Kit

/// ProjectGroup is a project and the sessions working in it.
public struct ProjectGroup: Identifiable, Sendable, Equatable {
    /// id is the key of the project: its remote, the same on every machine, or the machine and the
    /// folder of a local one.
    public let id: String
    /// name is the name of the project.
    public let name: String
    /// folder is the main working tree of the project, where its latest session works.
    public let folder: String
    /// remote is the remote of the project as `owner/repo`, nil for a local project.
    public let remote: String?
    /// branch is the branch of the main working tree, as its latest session there saw it.
    public let branch: String?
    /// sessions are its sessions, the most recently changed first.
    public let sessions: [Hubloo_V1_Session]
    /// openPullRequests is the number of its pull requests still open, drafts included.
    public let openPullRequests: Int

    /// ProjectGroup describes the project id; folder defaults to id, the key of a local project.
    public init(
        id: String, name: String, folder: String? = nil, remote: String? = nil, branch: String? = nil,
        sessions: [Hubloo_V1_Session], openPullRequests: Int = 0
    ) {
        self.id = id
        self.name = name
        self.folder = folder ?? id
        self.remote = remote
        self.branch = branch
        self.sessions = sessions
        self.openPullRequests = openPullRequests
    }

    /// lastActivity is when one of its sessions last changed.
    public var lastActivity: Date { sessions.map(\.lastChange).max() ?? .distantPast }

    /// creation is when its first session was created.
    public var creation: Date { sessions.map(\.creation).min() ?? .distantPast }

    /// status is the most important state among its sessions: something to read first, then a
    /// failure, then work in progress, then a finished session.
    public var status: ActivityStatus? {
        let statuses = Set(sessions.compactMap(SessionPresentation.status(of:)))
        return [ActivityStatus.unread, .failed, .working, .done].first { statuses.contains($0) }
    }

    /// summary is the block of the project in the sidebar at now.
    public func summary(now: Date) -> ProjectSummary {
        ProjectSummary(
            id: id, name: name, branch: branch, remote: remote, age: Format.age(of: lastActivity, now: now),
            status: status, sessionCount: sessions.count, pullRequestCount: openPullRequests)
    }
}

/// ProjectPlace is where a session stands among the projects.
public struct ProjectPlace: Equatable, Sendable {
    /// key is the key of its project.
    public let key: String
    /// name is the name of its project.
    public let name: String
    /// folder is the main working tree of its project.
    public let folder: String
    /// remote is the remote of its project as `owner/repo`, nil for a local project.
    public let remote: String?
    /// branch is the branch of the session when it works in the main working tree, nil in a worktree.
    public let branch: String?
}

/// ProjectLookup knows the git state of the sessions and the projects of the machines, which place a
/// session in its repository. A session whose git state is still unknown counts its folder as its
/// project; one known to work outside any repository has none.
public struct ProjectLookup: Sendable {
    /// gitStates are the git states of the sessions, by session.
    public var gitStates: [String: Hubloo_V1_GitState]
    /// projects are the projects of the machines, by ProjectLookup.projectKey.
    public var projects: [String: Hubloo_V1_Project]

    /// ProjectLookup knows the given git states and projects; an empty one places every session by
    /// its folder.
    public init(gitStates: [String: Hubloo_V1_GitState] = [:], projects: [String: Hubloo_V1_Project] = [:]) {
        self.gitStates = gitStates
        self.projects = projects
    }

    /// ProjectLookup knows, of every git state of gitStates, those of sessions, and the projects of
    /// projectsByMachine they work in: the pure half of init(store:sessions:), which a caller runs
    /// off the main thread.
    public init(
        sessions: [Hubloo_V1_Session], gitStates allStates: [String: Hubloo_V1_GitState],
        projectsByMachine: [String: [String: Hubloo_V1_Project]]
    ) {
        self.init()
        for session in sessions {
            guard let git = allStates[session.id] else { continue }
            gitStates[session.id] = git
            if !git.projectID.isEmpty, let project = projectsByMachine[session.machineID]?[git.projectID] {
                projects[Self.projectKey(machineID: session.machineID, projectID: git.projectID)] = project
            }
        }
    }

    /// ProjectLookup reads in store the git states of sessions and the projects they work in.
    @MainActor
    public init(store: Store, sessions: [Hubloo_V1_Session]) {
        self.init(sessions: sessions, gitStates: store.gitStates(), projectsByMachine: store.projectsByMachineID())
    }

    /// projectKey is the key of the project projectID of the machine machineID in projects.
    public static func projectKey(machineID: String, projectID: String) -> String {
        "\(machineID)/\(projectID)"
    }

    /// git is the git state of session, nil while unknown.
    public func git(of session: Hubloo_V1_Session) -> Hubloo_V1_GitState? {
        gitStates[session.id]
    }

    /// place is the project session works in, nil outside any project.
    public func place(of session: Hubloo_V1_Session) -> ProjectPlace? {
        guard let git = gitStates[session.id] else {
            guard !session.cwd.isEmpty, let name = ProjectIndex.name(ofFolder: session.cwd) else { return nil }
            let folder = ProjectIndex.key(ofFolder: session.cwd)
            return ProjectPlace(
                key: ProjectIndex.key(machineID: session.machineID, folder: folder), name: name, folder: folder,
                remote: nil, branch: nil)
        }
        guard git.isRepo else { return nil }
        let project = projects[Self.projectKey(machineID: session.machineID, projectID: git.projectID)]
        let candidates = [project?.folder ?? "", git.root, git.cwd, session.cwd]
        let folder = ProjectIndex.key(ofFolder: candidates.first { !$0.isEmpty } ?? "")
        guard let folderName = ProjectIndex.name(ofFolder: folder) else { return nil }
        let remote = project.map(\.remote).flatMap { $0.isEmpty ? nil : $0 }
        let name = project.map(\.name).flatMap { $0.isEmpty ? nil : $0 } ?? folderName
        let branch = git.worktree.isEmpty && !git.branch.isEmpty ? git.branch : nil
        return ProjectPlace(
            key: remote.map(ProjectIndex.key(remote:))
                ?? ProjectIndex.key(machineID: session.machineID, folder: folder),
            name: name, folder: folder, remote: remote.map(ProjectIndex.ownerAndRepository),
            branch: branch)
    }
}

/// ProjectIndex groups the sessions into projects: the git repositories they work in, merged by
/// remote, so the worktrees of a repository and its clones on other machines make one project.
public enum ProjectIndex {
    /// projects groups sessions by project, the most recently active project first.
    public static func projects(
        from sessions: [Hubloo_V1_Session], lookup: ProjectLookup = ProjectLookup()
    ) -> [ProjectGroup] {
        let placed = sessions.compactMap { session in lookup.place(of: session).map { (session, $0) } }
        return Dictionary(grouping: placed, by: \.1.key)
            .map { key, members in
                let sorted = members.sorted { $0.0.lastChange > $1.0.lastChange }
                let latest = sorted[0].1
                return ProjectGroup(
                    id: key, name: latest.name, folder: latest.folder, remote: latest.remote,
                    branch: sorted.lazy.compactMap(\.1.branch).first, sessions: sorted.map(\.0),
                    openPullRequests: openPullRequests(of: sorted.map(\.0), lookup: lookup))
            }
            .sorted { lhs, rhs in
                lhs.lastActivity != rhs.lastActivity ? lhs.lastActivity > rhs.lastActivity : lhs.id < rhs.id
            }
    }

    /// openPullRequests counts the pull requests still open among the branches of sessions: the
    /// sessions of one branch share its pull request, counted once.
    static func openPullRequests(of sessions: [Hubloo_V1_Session], lookup: ProjectLookup) -> Int {
        Set(
            sessions.compactMap { session -> Int32? in
                guard let git = lookup.git(of: session), git.hasPullRequest else { return nil }
                switch git.pullRequest.state {
                case .open, .draft: return git.pullRequest.number
                default: return nil
                }
            }
        ).count
    }

    /// key is the key of a project with a remote: the same on every machine.
    public static func key(remote: String) -> String {
        "remote:\(remote)"
    }

    /// key is the key of a local project, known by its folder on its machine.
    public static func key(machineID: String, folder: String) -> String {
        "folder:\(machineID):\(key(ofFolder: folder))"
    }

    /// key is the folder path without its trailing slash.
    public static func key(ofFolder path: String) -> String {
        var key = path
        while key.count > 1 && key.hasSuffix("/") { key.removeLast() }
        return key
    }

    /// name is the name of the project of the folder path, nil for no folder.
    public static func name(ofFolder path: String) -> String? {
        let key = key(ofFolder: path)
        guard !key.isEmpty else { return nil }
        return key == "/" ? "/" : (key as NSString).lastPathComponent
    }

    /// ownerAndRepository writes a normalized remote, such as github.com/owner/repo, as owner/repo.
    public static func ownerAndRepository(_ remote: String) -> String {
        let parts = remote.split(separator: "/")
        return parts.count > 2 ? parts.dropFirst().joined(separator: "/") : remote
    }
}

/// PathDisplay writes a path the way the user reads it.
public enum PathDisplay {
    /// abbreviated replaces the home folder at the start of path with "~".
    public static func abbreviated(_ path: String, home: String = NSHomeDirectory()) -> String {
        guard !home.isEmpty, path == home || path.hasPrefix(home + "/") else { return path }
        return "~" + path.dropFirst(home.count)
    }

    /// parent is the abbreviated folder that holds path.
    public static func parent(of path: String, home: String = NSHomeDirectory()) -> String {
        abbreviated((ProjectIndex.key(ofFolder: path) as NSString).deletingLastPathComponent, home: home)
    }
}
