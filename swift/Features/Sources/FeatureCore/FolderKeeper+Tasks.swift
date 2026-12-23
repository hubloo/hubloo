import Foundation
import Kit

/// The folders of the tasks. The agent of a small chat adds some without a word to the app, so the
/// list of the user follows those the tasks touch.
extension FolderKeeper {
    /// followTasks adds to the folders of settings those the tasks of store touch, until the task that
    /// runs it is cancelled, but for those TaskFolders keeps out. It waits for the settings to have met
    /// those of the other devices, which may have removed some, and for the machine of the tasks to be
    /// live. A folder that is gone from the disk, or that the machine cannot tell after retryDelays, is
    /// left out until the app launches again.
    public static func followTasks(
        store: Store, settings: SettingsModel, retryDelays: [Duration] = retryDelays
    ) async {
        let touched = Observations { () -> (tasks: TaskFolders, missing: [String])? in
            guard settings.syncStatus != .pending, let machineID = store.tasks.machineID,
                store.connectionStates[machineID] == .live
            else { return nil }
            let tasks = TaskFolders(store.tasks, on: machineID)
            return (tasks, tasks.missing(from: settings.settings.folders))
        }
        var answered: [String: Set<String>] = [:]
        for await touched in touched {
            guard let (tasks, missing) = touched else { continue }
            let machineID = tasks.machineID
            let asked = missing.filter { !answered[machineID, default: []].contains($0) }
            guard !asked.isEmpty else { continue }
            let unanswered = await join(asked, of: tasks, store: store, settings: settings, retryDelays: retryDelays)
            if Task.isCancelled { return }
            // A machine that went away meanwhile is asked again once it is back.
            let isLive = store.connectionStates[machineID] == .live
            answered[machineID, default: []].formUnion(isLive ? asked : asked.filter { !unanswered.contains($0) })
        }
    }

    /// join adds to the folders of settings those at paths that still exist and belong there, once the
    /// machine of tasks told where each lies in git, the first on top. One it cannot tell is asked again
    /// after each of retryDelays, the others in the list meanwhile. It returns those it could not tell in
    /// the end.
    private static func join(
        _ paths: [String], of tasks: TaskFolders, store: Store, settings: SettingsModel, retryDelays: [Duration]
    ) async -> [String] {
        var left = paths
        for delay in [Duration.zero] + retryDelays {
            if delay > .zero, (try? await Task.sleep(for: delay)) == nil { return left }
            var found: [TaskFolders.Found] = []
            var failed: [String] = []
            for path in left {
                switch await inspect(path, on: tasks.machineID, store: store) {
                case .found(let resolved, let identity, let isRepo, let exists):
                    if exists { found.append(.init(path: resolved, identity: identity, isRepo: isRepo)) }
                case .failed: failed.append(path)
                }
                if Task.isCancelled { return left }
            }
            if !found.isEmpty {
                save(in: settings) { $0 = tasks.joining(found, to: $0, now: .now) }
            }
            left = failed
            if left.isEmpty { break }
        }
        return left
    }
}

/// TaskFolders are the folders the tasks of a machine touch, held against the list of the user, which
/// holds some and remembers those they removed.
///
/// The top of a repository stays out of the list only when the list holds it or the user removed it,
/// whatever wider folder does. A place inside a repository, which agents name, stays out too when a
/// folder of that repository it lies in is in the list, removed or named by a task. So does a folder
/// outside git or in a linked worktree, whose clone is what counts, whatever folder it lies in.
struct TaskFolders {
    /// Found is a folder as its machine told it: its path through its links, where it lies in git, and
    /// whether that is in a repository.
    struct Found {
        let path: String
        let identity: FolderIdentity
        let isRepo: Bool
    }

    /// machineID is the machine that holds the tasks and the folders.
    let machineID: String
    /// folders are the folders, in the order of the tasks, each once.
    private let folders: [Hubloo_V1_TaskFolder]
    /// named are their paths.
    private let named: Set<String>

    init(_ folders: [Hubloo_V1_TaskFolder], on machineID: String) {
        self.machineID = machineID
        var named: Set<String> = []
        self.folders = folders.filter { !$0.path.isEmpty && named.insert(FolderPath.key($0.path)).inserted }
        self.named = named
    }

    /// TaskFolders are those of the tasks of board, which machineID holds.
    @MainActor
    init(_ board: TaskBoard, on machineID: String) {
        let trees = (board.spaces ?? []).compactMap { board.tree(of: $0.id) }
        self.init(trees.flatMap(\.tasks).flatMap(\.folders), on: machineID)
    }

    /// missing are the paths list may lack. A task tells the place of a folder in its
    /// repository when it knows it: the machine tells the rest, for joining to decide.
    func missing(from list: FolderList) -> [String] {
        let known = known(to: list)
        return folders.compactMap { folder in
            let path = FolderPath.key(folder.path)
            let depth = Self.depth(of: folder.place)
            return known.contains(path) || lies(path, inside: known, within: depth) ? nil : path
        }
    }

    /// joining adds to list those of entries that belong there, the first on top: the user may have
    /// changed the list, or the machine followed a link, since they were found missing. Folders that
    /// would leave no room for a removed path are not added, since a folder whose removal is forgotten
    /// would come back from its task.
    func joining(_ entries: [Found], to list: FolderList, now: Date) -> FolderList {
        let known = known(to: list)
        var joined = list
        for entry in entries.reversed() where !known.contains(entry.path) {
            let isInClone = entry.isRepo && !entry.identity.worktree
            let depth = isInClone ? Self.depth(of: entry.identity.place) : .max
            guard !lies(entry.path, inside: known, within: depth) else { continue }
            joined.add(entry.path, on: machineID, identity: entry.identity, now: now)
        }
        return joined.fitted() == joined ? joined : list
    }

    /// known are the paths list holds, and those the user removed from it.
    private func known(to list: FolderList) -> Set<String> {
        list.paths(on: machineID).union(list.removedPaths(on: machineID))
    }

    /// depth is how many folders of its repository a folder at place lies in: none at its top.
    private static func depth(of place: String) -> Int {
        place.split(separator: "/").count
    }

    /// lies tells whether one of the depth closest folders path lies in is known, or named by a task.
    private func lies(_ path: String, inside known: Set<String>, within depth: Int) -> Bool {
        var path = path
        for _ in 0..<depth {
            let holder = (path as NSString).deletingLastPathComponent
            guard !holder.isEmpty, holder != path else { return false }
            if known.contains(holder) || named.contains(holder) { return true }
            path = holder
        }
        return false
    }
}
