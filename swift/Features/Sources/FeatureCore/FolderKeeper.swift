import Foundation
import Kit
import OSLog

/// FolderKeeper adds to the folders of the user those their new chats start in, those they pick on the
/// disk for a task and those the tasks touch, and fills the list once per device and machine with the
/// folders of the chats made in Hubloo before it existed. Nothing else changes the list: no import, no
/// session archived or deleted.
@MainActor
public enum FolderKeeper {
    /// seededKey keeps, in the defaults of the device, the machines whose chats filled the list.
    static let seededKey = "FolderKeeper.seededMachines"

    /// retryDelays are the waits before asking a machine again what a folder is, after it could not
    /// tell: its git may be backing off after a timeout, or its connection coming back.
    public static let retryDelays: [Duration] = [.seconds(1), .seconds(5), .seconds(30)]

    private static let logger = Logger(subsystem: "com.hubloo.app", category: "folders")

    /// Inspection is what a machine told of a path.
    enum Inspection: Equatable {
        /// found is the path through its links, where it lies in git, whether that is in a repository at
        /// all, which the identity of one without a remote does not tell, and whether it exists.
        case found(path: String, identity: FolderIdentity, isRepo: Bool, exists: Bool)
        /// failed says the machine could not tell, for now.
        case failed
    }

    /// add puts the folder at path on machineID in the folders of settings, as a new chat there
    /// does. The machine tells first where the folder lies in git, so the path joins the same
    /// folder of another machine; a service too old to tell leaves it a folder outside git. A
    /// machine that cannot tell is asked again after each of retryDelays, and the folder is not
    /// added when it never can: a folder saved outside git by mistake would never join its own. It
    /// tells whether the list holds the folder.
    @discardableResult
    public static func add(
        _ path: String, on machineID: String, store: Store, settings: SettingsModel, now: Date = .now,
        retryDelays: [Duration] = retryDelays
    ) async -> Bool {
        let key = FolderPath.key(path)
        guard !key.isEmpty else { return false }
        if settings.settings.folders.folder(at: key, on: machineID) != nil { return true }
        for delay in [Duration.zero] + retryDelays {
            if delay > .zero, (try? await Task.sleep(for: delay)) == nil { return false }
            if case .found(let resolved, let identity, _, _) = await inspect(key, on: machineID, store: store) {
                return save(in: settings) { $0.add(resolved, on: machineID, identity: identity, now: now) }
            }
        }
        logger.error("the machine could not tell where a folder lies in git: it was not added")
        return false
    }

    /// addFolder puts the folder of the session sessionID in the folders of settings, as a chat made
    /// from it, a duplicate or a fork, starts there.
    public static func addFolder(of sessionID: String, store: Store, settings: SettingsModel) async {
        guard let session = store.session(sessionID), !session.cwd.isEmpty else { return }
        await add(session.cwd, on: session.machineID, store: store, settings: settings)
    }

    /// run fills the folders of settings, once per device and machine, with the folders of the
    /// chats made in Hubloo on that machine, until the task that runs it is cancelled. It waits for
    /// the settings to have met those of the other devices, and for the machine to be live, so its
    /// sessions are those of the service. A filling the machine could not answer in full is tried
    /// again at the next change of either.
    public static func run(store: Store, settings: SettingsModel, defaults: UserDefaults = .standard) async {
        let readiness = Observations {
            settings.syncStatus == .pending
                ? Set<String>()
                : Set(store.connectionStates.filter { $0.value == .live }.map(\.key))
        }
        for await live in readiness {
            var seeded = Set(defaults.stringArray(forKey: seededKey) ?? [])
            for machineID in live.subtracting(seeded).sorted() {
                let complete = await seed(machineID, store: store, settings: settings)
                if Task.isCancelled { return }
                guard complete else { continue }
                seeded.insert(machineID)
                defaults.set(seeded.sorted(), forKey: seededKey)
            }
        }
    }

    /// seed adds the folders of the sessions of machineID that the user started in Hubloo and that
    /// still exist, the one active last on top, but for those the user removed, and as many of the
    /// latest as the settings hold. It tells whether the machine told what every folder is.
    @discardableResult
    static func seed(_ machineID: String, store: Store, settings: SettingsModel, now: Date = .now) async -> Bool {
        let paths = seedPaths(of: store.sessions(), on: machineID, folders: settings.settings.folders)
        var found: [(path: String, identity: FolderIdentity)] = []
        var complete = true
        for path in paths {
            switch await inspect(path, on: machineID, store: store) {
            case .found(let resolved, let identity, _, let exists):
                if exists { found.append((resolved, identity)) }
            case .failed:
                complete = false
            }
            if Task.isCancelled { return false }
        }
        if !found.isEmpty {
            save(in: settings) { folders in folders = adding(found, on: machineID, to: folders, now: now) }
        }
        return complete
    }

    /// adding adds entries, the one active last at their end, to folders, but for the paths the
    /// user removed: the one active last lands on top. When they do not all fit in the settings,
    /// the oldest are left out. The fewer entries, the smaller the list, so the latest that fit are
    /// found by halving, a few encodings of the list whatever its size.
    static func adding(
        _ entries: [(path: String, identity: FolderIdentity)], on machineID: String, to folders: FolderList,
        now: Date
    ) -> FolderList {
        func list(from start: Int) -> FolderList {
            var list = folders
            for (path, identity) in entries[start...] where !list.isRemoved(path, on: machineID) {
                list.add(path, on: machineID, identity: identity, now: now)
            }
            return list
        }
        var low = 0
        var high = entries.count
        var kept: FolderList?
        while low <= high {
            let middle = (low + high) / 2
            if let fitted = list(from: middle).fitted() {
                kept = fitted
                high = middle - 1
            } else {
                low = middle + 1
            }
        }
        return kept ?? folders
    }

    /// seedPaths are the folders of the sessions of machineID the user started in Hubloo, neither
    /// imported nor sub-agents, that folders neither holds nor remembers as removed, the one
    /// active last at the end.
    static func seedPaths(of sessions: [Hubloo_V1_Session], on machineID: String, folders: FolderList) -> [String] {
        let held = folders.paths(on: machineID)
        let removed = folders.removedPaths(on: machineID)
        var latest: [String: Date] = [:]
        for session in sessions
        where session.machineID == machineID && !session.imported && !session.archived
            && session.parentSessionID.isEmpty && !session.cwd.isEmpty
        {
            let path = FolderPath.key(session.cwd)
            guard !held.contains(path), !removed.contains(path) else { continue }
            latest[path] = max(latest[path] ?? .distantPast, session.lastChange)
        }
        return latest.sorted { $0.value != $1.value ? $0.value < $1.value : $0.key < $1.key }.map(\.key)
    }

    /// inspect asks machineID what the folder at path is. A service that does not know the question
    /// predates it: the folder counts as one outside git that exists.
    static func inspect(_ path: String, on machineID: String, store: Store) async -> Inspection {
        do {
            let inspected = try await store.inspectFolder(path, on: machineID)
            return .found(
                path: inspected.path.isEmpty ? path : FolderPath.key(inspected.path),
                identity: FolderIdentity(inspected), isRepo: inspected.isRepo, exists: inspected.exists)
        } catch let error as APIError where error.status == 404 && error.code == "NOT_FOUND" {
            return .found(path: path, identity: .none, isRepo: false, exists: true)
        } catch {
            return .failed
        }
    }

    /// save applies change to the folders of settings as they are when it writes them; a list grown
    /// past what iCloud keeps for it forgets its oldest removed paths, and changes nothing when that
    /// is not enough. It tells whether the change was saved.
    @discardableResult
    static func save(in settings: SettingsModel, _ change: (inout FolderList) -> Void) -> Bool {
        var fits = true
        do {
            try settings.update { current in
                var folders = current.folders
                change(&folders)
                guard let fitted = folders.fitted() else {
                    fits = false
                    return
                }
                current.folders = fitted
            }
        } catch {
            logger.error("save the folders: \(error.localizedDescription, privacy: .public)")
            return false
        }
        if !fits { logger.error("the folders no longer fit in the settings: no folder was added") }
        return fits
    }
}
