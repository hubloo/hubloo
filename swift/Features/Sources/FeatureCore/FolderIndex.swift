import DesignSystem
import Foundation
import Kit

/// FolderGroup is a folder of the user and the sessions working in it.
public struct FolderGroup: Identifiable, Sendable, Equatable {
    /// folder is the folder, as the list of the user keeps it.
    public let folder: Folder
    /// sessions are its sessions, the most recently changed first.
    public let sessions: [Hubloo_V1_Session]
    /// branch is the branch of its main working tree, as its latest session there saw it.
    public let branch: String?
    /// isRepo tells it lies in a git repository, as its remote or the git state of a session says.
    public let isRepo: Bool
    /// openPullRequests is the number of its pull requests still open, drafts included.
    public let openPullRequests: Int

    public init(
        folder: Folder, sessions: [Hubloo_V1_Session], branch: String? = nil, isRepo: Bool = false,
        openPullRequests: Int = 0
    ) {
        self.folder = folder
        self.sessions = sessions
        self.branch = branch
        self.isRepo = isRepo || !folder.remote.isEmpty
        self.openPullRequests = openPullRequests
    }

    /// id is the id of the folder.
    public var id: String { folder.id }

    /// name is the name of the folder.
    public var name: String { folder.name }

    /// remote is the remote of its repository as `owner/repo`, nil without one.
    public var remote: String? {
        folder.remote.isEmpty ? nil : FolderIndex.ownerAndRepository(folder.remote)
    }

    /// lastActivity is when one of its sessions last changed, or when it was added without any.
    public var lastActivity: Date { sessions.map(\.lastChange).max() ?? folder.created }

    /// status is the most important state among its sessions: something to read first, then a
    /// failure, then work in progress, then a finished session.
    public func status(tasks: TaskLookup = TaskLookup()) -> ActivityStatus? {
        let statuses = Set(sessions.compactMap { SessionPresentation.status(of: $0, tasks: tasks) })
        return [ActivityStatus.unread, .failed, .working, .done].first { statuses.contains($0) }
    }

    /// summary is the block of the folder in the sidebar at now, its sessions being chats of tasks.
    public func summary(now: Date, tasks: TaskLookup = TaskLookup()) -> FolderSummary {
        FolderSummary(
            id: id, name: name, branch: branch, remote: remote, isRepo: isRepo,
            age: Format.age(of: lastActivity, now: now), status: status(tasks: tasks), sessionCount: sessions.count,
            pullRequestCount: openPullRequests)
    }
}

/// FolderLookup places the sessions in the folders of the user: a session belongs to the folder
/// whose path on its machine is the folder it was created in, wherever its agent moved since. It
/// knows their git states too, for their branches and pull requests.
public struct FolderLookup: Sendable {
    /// folders are the folders of the user.
    public let folders: FolderList
    /// gitStates are the git states of the sessions, by session.
    public var gitStates: [String: Hubloo_V1_GitState]
    /// byPath are the ids of the folders by machine and path.
    private let byPath: [FolderKey: String]
    /// byID are the folders by id.
    private let byID: [String: Folder]

    /// FolderLookup places sessions in folders, with gitStates; an empty one places none.
    public init(folders: FolderList = FolderList(), gitStates: [String: Hubloo_V1_GitState] = [:]) {
        self.folders = folders
        self.gitStates = gitStates
        var byPath: [FolderKey: String] = [:]
        for folder in folders.folders {
            for (machineID, path) in folder.paths {
                let key = FolderKey(machineID: machineID, path: path)
                if byPath[key] == nil { byPath[key] = folder.id }
            }
        }
        self.byPath = byPath
        byID = Dictionary(folders.folders.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    /// FolderLookup knows folders and, of every git state of allStates, those of sessions: the pure
    /// half of init(store:folders:sessions:), which a caller runs off the main thread.
    public init(
        folders: FolderList, sessions: [Hubloo_V1_Session], gitStates allStates: [String: Hubloo_V1_GitState]
    ) {
        var gitStates: [String: Hubloo_V1_GitState] = [:]
        for session in sessions {
            if let git = allStates[session.id] { gitStates[session.id] = git }
        }
        self.init(folders: folders, gitStates: gitStates)
    }

    /// FolderLookup reads in store the git states of sessions.
    @MainActor
    public init(store: Store, folders: FolderList, sessions: [Hubloo_V1_Session]) {
        self.init(folders: folders, sessions: sessions, gitStates: store.gitStates())
    }

    /// git is the git state of session, nil while unknown.
    public func git(of session: Hubloo_V1_Session) -> Hubloo_V1_GitState? {
        gitStates[session.id]
    }

    /// folderID is the id of the folder of session, nil when it is in none of the list.
    public func folderID(of session: Hubloo_V1_Session) -> String? {
        guard !session.cwd.isEmpty else { return nil }
        return byPath[FolderKey(machineID: session.machineID, path: FolderPath.key(session.cwd))]
    }

    /// folder is the folder of session, nil when it is in none of the list.
    public func folder(of session: Hubloo_V1_Session) -> Folder? {
        folderID(of: session).flatMap { byID[$0] }
    }

    /// folderName is the name of the folder of session: the one of the list, else the last
    /// component of its path; nil without a path.
    public func folderName(of session: Hubloo_V1_Session) -> String? {
        folder(of: session)?.name ?? FolderIndex.name(ofFolder: session.cwd)
    }
}

/// FolderKey is a path on a machine.
private struct FolderKey: Hashable, Sendable {
    let machineID: String
    let path: String
}

/// FolderIndex lays the sessions out in the folders of the user.
public enum FolderIndex {
    /// folders are the folders of the list of lookup, in its order, each with the sessions of
    /// sessions created in it.
    public static func folders(from sessions: [Hubloo_V1_Session], lookup: FolderLookup) -> [FolderGroup] {
        var members: [String: [Hubloo_V1_Session]] = [:]
        for session in sessions {
            if let id = lookup.folderID(of: session) { members[id, default: []].append(session) }
        }
        return lookup.folders.folders.map { folder in
            let sorted = (members[folder.id] ?? []).sorted { $0.lastChange > $1.lastChange }
            let states = sorted.compactMap { lookup.git(of: $0) }
            // The branch of the main working tree, or of the worktree a folder made in one is.
            let branch = states.lazy.first {
                $0.isRepo && !$0.branch.isEmpty && (folder.worktree || $0.worktree.isEmpty)
            }?.branch
            return FolderGroup(
                folder: folder, sessions: sorted, branch: branch, isRepo: states.contains(where: \.isRepo),
                openPullRequests: openPullRequests(of: sorted, lookup: lookup))
        }
    }

    /// openPullRequests counts the pull requests still open among the branches of sessions: the
    /// sessions of one branch share its pull request, counted once.
    static func openPullRequests(of sessions: [Hubloo_V1_Session], lookup: FolderLookup) -> Int {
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

    /// key is the folder path without its trailing slash.
    public static func key(ofFolder path: String) -> String {
        FolderPath.key(path)
    }

    /// name is the name of the folder path, nil for no folder.
    public static func name(ofFolder path: String) -> String? {
        FolderPath.name(of: path)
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
        abbreviated((FolderIndex.key(ofFolder: path) as NSString).deletingLastPathComponent, home: home)
    }
}
