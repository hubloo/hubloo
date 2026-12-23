import Foundation

/// Folder is a folder of the user, where their new chats start, kept across their devices with its
/// path on each machine it was used on. The same folder on two machines is known by its git
/// repository, or by its name outside git (FolderList.add).
public struct Folder: Codable, Sendable, Equatable, Identifiable {
    /// id names the folder for good, whatever its paths.
    public var id: String
    /// name is the name shown: the last component of the first path it was given.
    public var name: String
    /// remote is the normalized remote of its repository, such as github.com/owner/repo; empty
    /// outside git or without a remote.
    public var remote: String
    /// place is where it lies in its repository, relative to the top of the working tree with
    /// slashes, such as apps/mac; empty at the top and outside git.
    public var place: String
    /// worktree tells it was added in a linked worktree, which no path of another machine joins.
    public var worktree: Bool
    /// paths are its paths, by machine id: one per machine at most.
    public var paths: [String: String]
    /// created is when it was added.
    public var created: Date

    public init(
        id: String, name: String, remote: String = "", place: String = "", worktree: Bool = false,
        paths: [String: String], created: Date
    ) {
        self.id = id
        self.name = name
        self.remote = remote
        self.place = place
        self.worktree = worktree
        self.paths = paths
        self.created = created
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, remote, place, worktree, paths, created
    }

    /// init(from:) reads a field it lacks as its default, so a folder written by another version
    /// of the app is never lost.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        paths = try container.decodeIfPresent([String: String].self, forKey: .paths) ?? [:]
        name =
            try container.decodeIfPresent(String.self, forKey: .name)
            ?? paths.values.sorted().first.flatMap(FolderPath.name(of:)) ?? ""
        remote = try container.decodeIfPresent(String.self, forKey: .remote) ?? ""
        place = try container.decodeIfPresent(String.self, forKey: .place) ?? ""
        worktree = try container.decodeIfPresent(Bool.self, forKey: .worktree) ?? false
        created = try container.decodeIfPresent(Date.self, forKey: .created) ?? .distantPast
    }
}

/// RemovedFolder is the path of a folder the user removed on a machine.
public struct RemovedFolder: Codable, Sendable, Hashable {
    public var machineID: String
    public var path: String

    public init(machineID: String, path: String) {
        self.machineID = machineID
        self.path = path
    }
}

/// FolderIdentity is what tells a path for the same folder as a path of another machine: where it
/// lies in its git repository, as the machine of the path inspects it.
public struct FolderIdentity: Sendable, Equatable {
    /// remote is the normalized remote of its repository; empty outside git or without a remote.
    public var remote: String
    /// place is where it lies in its working tree; empty at the top and outside git.
    public var place: String
    /// worktree tells it lies in a linked worktree.
    public var worktree: Bool

    public init(remote: String = "", place: String = "", worktree: Bool = false) {
        self.remote = remote
        self.place = place
        self.worktree = worktree
    }

    /// none is the identity of a folder outside git, or one no machine could inspect.
    public static let none = FolderIdentity()

    /// FolderIdentity is the identity a machine inspected.
    public init(_ inspected: Hubloo_V1_InspectFolderResponse) {
        self.init(remote: inspected.remote, place: inspected.place, worktree: inspected.worktree)
    }
}

/// FolderList is the list of the folders of the user, in the order of the Folders view, synced by
/// iCloud. It changes only by what the user does and by the folders of their tasks: a new chat adds its
/// folder, a task those it touches, the user removes one, and nothing else, so a folder outlives its
/// sessions.
public struct FolderList: Codable, Sendable, Equatable {
    /// maximumRemoved is how many removed paths the list remembers, the latest.
    public static let maximumRemoved = 500

    /// folders are the folders, in the order the user gave them, a new one on top.
    public var folders: [Folder] = []
    /// removed are the paths of the folders the user removed, the latest last: the folders a
    /// device fills the list with at its first launch leave them out, and so do those of the tasks, so a
    /// folder removed on one device never comes back through another. A new chat in one of them adds it
    /// again.
    public var removed: [RemovedFolder] = []

    public init(folders: [Folder] = [], removed: [RemovedFolder] = []) {
        self.folders = folders
        self.removed = removed
    }

    private enum CodingKeys: String, CodingKey {
        case folders, removed
    }

    /// init(from:) reads a missing list as empty.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        folders = try container.decodeIfPresent([Folder].self, forKey: .folders) ?? []
        removed = try container.decodeIfPresent([RemovedFolder].self, forKey: .removed) ?? []
    }

    /// folder returns the folder id, nil when the list no longer holds it.
    public func folder(_ id: String) -> Folder? {
        folders.first { $0.id == id }
    }

    /// folder returns the folder whose path on machineID is path, nil when none is.
    public func folder(at path: String, on machineID: String) -> Folder? {
        let key = FolderPath.key(path)
        return folders.first { $0.paths[machineID] == key }
    }

    /// paths are the paths the list holds for machineID, to tell many paths apart at once.
    public func paths(on machineID: String) -> Set<String> {
        Set(folders.compactMap { $0.paths[machineID] })
    }

    /// removedPaths are the paths of machineID the user removed.
    public func removedPaths(on machineID: String) -> Set<String> {
        Set(removed.lazy.filter { $0.machineID == machineID }.map(\.path))
    }

    /// isRemoved tells whether the user removed the folder at path on machineID.
    public func isRemoved(_ path: String, on machineID: String) -> Bool {
        removed.contains(RemovedFolder(machineID: machineID, path: FolderPath.key(path)))
    }

    /// add puts the folder at path on machineID in the list, as a new chat there does, and returns
    /// its id. A path the list holds for machineID changes nothing. Otherwise the path joins a folder
    /// without a path on machineID that is the same folder, the first in the order of the list: in
    /// git, the same remote and the same place in the repository, a linked worktree joining none;
    /// outside git, the same name. Else it is a new folder, on top. The path leaves the removed.
    @discardableResult
    public mutating func add(
        _ path: String, on machineID: String, identity: FolderIdentity, now: Date,
        makeID: () -> String = { UUID().uuidString.lowercased() }
    ) -> String {
        let key = FolderPath.key(path)
        removed.removeAll { $0 == RemovedFolder(machineID: machineID, path: key) }
        if let held = folder(at: key, on: machineID) { return held.id }
        let name = FolderPath.name(of: key) ?? key
        if let index = folders.firstIndex(where: { $0.paths[machineID] == nil && $0.isSame(as: identity, named: name) })
        {
            folders[index].paths[machineID] = key
            return folders[index].id
        }
        let folder = Folder(
            id: makeID(), name: name, remote: identity.remote, place: identity.remote.isEmpty ? "" : identity.place,
            worktree: identity.worktree, paths: [machineID: key], created: now)
        folders.insert(folder, at: 0)
        return folder.id
    }

    /// remove takes the folder id out of the list, on every machine, and remembers its paths as
    /// removed. Its sessions are left as they are.
    public mutating func remove(_ id: String) {
        guard let index = folders.firstIndex(where: { $0.id == id }) else { return }
        let gone = folders.remove(at: index)
        for (machineID, path) in gone.paths.sorted(by: { $0.key < $1.key }) {
            let entry = RemovedFolder(machineID: machineID, path: path)
            removed.removeAll { $0 == entry }
            removed.append(entry)
        }
        if removed.count > Self.maximumRemoved { removed.removeFirst(removed.count - Self.maximumRemoved) }
    }

    /// move moves the folders at offsets to destination, as a drag in the Folders view does.
    public mutating func move(fromOffsets offsets: IndexSet, toOffset destination: Int) {
        let moving = offsets.filter { folders.indices.contains($0) }.map { folders[$0] }
        let before = offsets.filter { $0 < destination }.count
        for offset in offsets.sorted(by: >) where folders.indices.contains(offset) { folders.remove(at: offset) }
        folders.insert(contentsOf: moving, at: min(max(destination - before, 0), folders.count))
    }

    /// trimmed returns the list without its oldest removed paths, as few as it takes for its blob to
    /// hold in maximumBytes, which size measures; nil when the folders alone do not.
    public func trimmed(toFit maximumBytes: Int, size: (FolderList) -> Int) -> FolderList? {
        var list = self
        while size(list) > maximumBytes {
            guard !list.removed.isEmpty else { return nil }
            list.removed.removeFirst(max(1, list.removed.count / 4))
        }
        return list
    }
}

extension FolderList {
    /// fitted returns the list without as many of its oldest removed paths as it takes for its
    /// section of the settings to hold in SettingsSection.maximumSize; nil when the folders alone
    /// do not.
    public func fitted() -> FolderList? {
        trimmed(toFit: SettingsSection.maximumSize) { list in
            var settings = AppSettings()
            settings.folders = list
            return (try? SettingsCodec.encode(.folders, of: settings).count) ?? .max
        }
    }
}

extension Folder {
    /// isSame tells whether a path of identity, named name, is the same folder as this one.
    fileprivate func isSame(as identity: FolderIdentity, named name: String) -> Bool {
        if !identity.remote.isEmpty {
            return !identity.worktree && !worktree && remote == identity.remote && place == identity.place
        }
        return remote.isEmpty && !worktree && !identity.worktree && self.name == name
    }
}

/// FolderPath writes the paths of the folders as the list keeps them.
public enum FolderPath {
    /// key is path without its trailing slash.
    public static func key(_ path: String) -> String {
        var key = path
        while key.utf8.count > 1 && key.hasSuffix("/") { key.removeLast() }
        return key
    }

    /// name is the name of the folder at path, its last component; nil for no path.
    public static func name(of path: String) -> String? {
        let key = key(path)
        guard !key.isEmpty else { return nil }
        return key == "/" ? "/" : (key as NSString).lastPathComponent
    }
}
