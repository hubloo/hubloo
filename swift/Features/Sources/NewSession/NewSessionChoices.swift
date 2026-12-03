import DesignSystem
import FeatureCore
import Foundation
import Kit

/// MachineChoice is a machine a new session may run on.
public struct MachineChoice: Identifiable, Hashable, Sendable {
    public let id: String
    /// name is the name the machine gives itself.
    public let name: String
    /// symbol is the symbol of the machine, as the settings of the machines draw it.
    public let symbol: Symbol
    /// isConnected says the app follows the machine live: a session starts only on such a machine.
    public let isConnected: Bool
    /// isLocal says the app reaches the machine through a socket of this Mac, whose disk the file
    /// panel of the Mac shows; another machine is browsed through its service.
    public let isLocal: Bool
    /// failure is why the stream of a machine not connected last failed to open, nil while unknown.
    public let failure: ConnectionFailure?

    /// MachineChoice describes the machine id, named name, drawn with symbol.
    public init(
        id: String, name: String, symbol: Symbol = .laptop, isConnected: Bool = true, isLocal: Bool = false,
        failure: ConnectionFailure? = nil
    ) {
        self.id = id
        self.name = name
        self.symbol = symbol
        self.isConnected = isConnected
        self.isLocal = isLocal
        self.failure = failure
    }
}

/// FolderChoice is a folder a new session may work in.
public struct FolderChoice: Identifiable, Hashable, Sendable {
    /// id is the path of the folder.
    public let id: String
    /// name is the name of the folder.
    public let name: String
    /// detail is the folder that holds it, abbreviated.
    public let detail: String

    /// FolderChoice describes the folder at path, named name, else after its path.
    public init(path: String, name: String? = nil, home: String = NSHomeDirectory()) {
        id = FolderIndex.key(ofFolder: path)
        self.name = name ?? FolderIndex.name(ofFolder: path) ?? path
        detail = PathDisplay.parent(of: path, home: home)
    }
}

/// NewSessionChoices lists the machines and the folders of the "Machine ⌄ / Dossier ⌄" line, and the
/// ones it starts on.
public enum NewSessionChoices {
    /// machines are the machines of the settings and those the app is connected to: this Mac, reached
    /// through its socket, first, then the machines of the settings in their order, then the others
    /// by name. isLive tells a machine the app follows live, isLocal one it reaches through a socket
    /// of this Mac, failure why the stream of a machine last failed to open.
    public static func machines(
        info: [String: Hubloo_V1_Machine], entries: [MachineEntry], isLive: (String) -> Bool,
        isLocal: (String) -> Bool, failure: (String) -> ConnectionFailure? = { _ in nil }
    ) -> [MachineChoice] {
        var listed: Set<String> = []
        var ids: [String] = []
        for id in entries.map(\.id) + info.keys.sorted(by: { byName($0, $1, info: info) })
        where listed.insert(id).inserted {
            ids.append(id)
        }
        let choices = ids.map { id in
            let told = info[id]?.name ?? ""
            let entry = entries.first { $0.id == id }
            let isConnected = isLive(id)
            let local = isLocal(id)
            var throughNetwork = false
            if !local, case .network = entry?.transport { throughNetwork = true }
            return MachineChoice(
                id: id, name: told.isEmpty ? (entry?.name ?? id) : told,
                symbol: .machine(throughNetwork: throughNetwork, info[id]), isConnected: isConnected,
                isLocal: local, failure: isConnected ? nil : failure(id))
        }
        return choices.filter(\.isLocal) + choices.filter { !$0.isLocal }
    }

    private static func byName(_ lhs: String, _ rhs: String, info: [String: Hubloo_V1_Machine]) -> Bool {
        let left = info[lhs]?.name ?? ""
        let right = info[rhs]?.name ?? ""
        return left != right ? left < right : lhs < rhs
    }

    /// folders are the folders of the user with a path on machineID, at that path, in the order of
    /// their list.
    public static func folders(
        on machineID: String?, folders: FolderList, home: String = NSHomeDirectory()
    ) -> [FolderChoice] {
        guard let machineID else { return [] }
        return folders.folders.compactMap { folder in
            folder.paths[machineID].map { FolderChoice(path: $0, name: folder.name, home: home) }
        }
    }

    /// recents are the folders the sessions of machineID worked in that the list of the user does
    /// not hold for it, the latest first: those of imported sessions, or of folders removed.
    public static func recents(
        on machineID: String?, sessions: [Hubloo_V1_Session], folders: FolderList,
        home: String = NSHomeDirectory()
    ) -> [FolderChoice] {
        guard let machineID else { return [] }
        let held = folders.paths(on: machineID)
        var seen: Set<String> = []
        return
            sessions
            .filter { $0.machineID == machineID && !$0.cwd.isEmpty && !held.contains(FolderPath.key($0.cwd)) }
            .sorted { $0.lastChange > $1.lastChange }
            .map { FolderChoice(path: $0.cwd, home: home) }
            .filter { seen.insert($0.id).inserted }
    }

    /// filter keeps the folders whose name or path holds every word of query, accents and case aside.
    public static func filter(_ folders: [FolderChoice], query: String) -> [FolderChoice] {
        let words = normalized(query).split(separator: " ")
        guard !words.isEmpty else { return folders }
        return folders.filter { folder in
            let haystack = normalized(folder.id)
            return words.allSatisfy { haystack.contains($0) }
        }
    }

    /// typedPath is the folder query names when the user pasted or typed a path, "~" expanded to
    /// home, the home of the machine the folder is on; nil for a search, and for a path from "~" on
    /// a machine whose home is unknown.
    public static func typedPath(_ query: String, home: String? = NSHomeDirectory()) -> String? {
        let path = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if path == "~" { return home }
        if path.hasPrefix("~/") { return home.map { FolderIndex.key(ofFolder: $0 + path.dropFirst(1)) } }
        return path.hasPrefix("/") ? FolderIndex.key(ofFolder: path) : nil
    }

    /// defaultMachine is the machine a new session starts on: the one of the latest session while it
    /// is connected, else the first one connected, else the one of the latest session, else the
    /// first one.
    public static func defaultMachine(_ machines: [MachineChoice], sessions: [Hubloo_V1_Session]) -> String? {
        let latest = sessions.max { $0.creation < $1.creation }?.machineID
        let connected = machines.filter(\.isConnected)
        if let latest, connected.contains(where: { $0.id == latest }) { return latest }
        if let first = connected.first { return first.id }
        if let latest, machines.contains(where: { $0.id == latest }) { return latest }
        return machines.first?.id
    }

    /// defaultFolder is the folder a new session starts in: the path on machineID of the folder open
    /// in the sidebar when it has one there, else the folder of the latest session on machineID.
    public static func defaultFolder(
        on machineID: String?, openFolder: String?, sessions: [Hubloo_V1_Session], folders: FolderList
    ) -> String? {
        guard let machineID else { return nil }
        if let path = openFolder.flatMap(folders.folder)?.paths[machineID] { return path }
        let onMachine = sessions.filter { $0.machineID == machineID && !$0.cwd.isEmpty }
        return onMachine.max(by: { $0.creation < $1.creation }).map { FolderIndex.key(ofFolder: $0.cwd) }
    }

    /// machine is the machine a new session stands on as the machines change: current, picked by the
    /// user or the chat beside, whatever its state while it is offered; current while it is
    /// connected; else the default machine again (defaultMachine), so a session chosen before any
    /// machine connected moves to one that did.
    public static func machine(
        current: String?, picked: Bool, machines: [MachineChoice], sessions: [Hubloo_V1_Session]
    ) -> String? {
        let shown = machines.first { $0.id == current }
        if let shown, picked || shown.isConnected { return shown.id }
        return defaultMachine(machines, sessions: sessions) ?? current
    }

    /// carried is the folder a new session takes when its machine changes from old to new, with
    /// path chosen on old: the path on new of the same folder of the list, nil when it has none there
    /// or path is in none, so the user browses to it.
    public static func carried(_ path: String, from old: String, to new: String, folders: FolderList) -> String? {
        folders.folder(at: path, on: old)?.paths[new]
    }

    private static func normalized(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }
}

extension NewSessionChoices {
    /// machines are the machines a new session may run on as store follows them, among entries: live
    /// as its connections say, local when reached through a socket of this Mac or when this Mac as
    /// this device knows it, localMachineID, offline for the reason its stream last failed.
    @MainActor
    public static func machines(in store: Store, entries: [MachineEntry], localMachineID: String?) -> [MachineChoice] {
        machines(
            info: store.machineInfo, entries: entries, isLive: { store.connectionState(of: $0) == .live },
            isLocal: { id in
                store.reachesLocally(id) || id == localMachineID
            },
            failure: store.connectionFailure)
    }
}
