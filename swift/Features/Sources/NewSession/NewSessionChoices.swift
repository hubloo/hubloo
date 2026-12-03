import FeatureCore
import Foundation
import Kit

/// MachineChoice is a machine a new session may run on.
public struct MachineChoice: Identifiable, Hashable, Sendable {
    public let id: String
    /// name is the name the machine gives itself.
    public let name: String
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
    /// machines are the machines connected to the app a session may be created on, as canCreate says,
    /// in the order of the settings, then the others by name.
    public static func machines(
        info: [String: Hubloo_V1_Machine], entries: [MachineEntry], canCreate: (String) -> Bool = { _ in true }
    ) -> [MachineChoice] {
        let rank = Dictionary(entries.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
        return info.filter { canCreate($0.key) }.map { id, machine in
            MachineChoice(
                id: id, name: machine.name.isEmpty ? (entries.first { $0.id == id }?.name ?? id) : machine.name)
        }
        .sorted { lhs, rhs in
            switch (rank[lhs.id], rank[rhs.id]) {
            case (let left?, let right?): left < right
            case (.some, nil): true
            case (nil, .some): false
            case (nil, nil): lhs.name != rhs.name ? lhs.name < rhs.name : lhs.id < rhs.id
            }
        }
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

    /// typedPath is the folder query names when the user pasted or typed a path, "~" expanded; nil for
    /// a search.
    public static func typedPath(_ query: String, home: String = NSHomeDirectory()) -> String? {
        let path = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if path == "~" { return home }
        if path.hasPrefix("~/") { return FolderIndex.key(ofFolder: home + path.dropFirst(1)) }
        return path.hasPrefix("/") ? FolderIndex.key(ofFolder: path) : nil
    }

    /// defaultMachine is the machine a new session starts on: the one of the latest session if it is
    /// still connected, else the first one.
    public static func defaultMachine(_ machines: [MachineChoice], sessions: [Hubloo_V1_Session]) -> String? {
        let latest = sessions.max { $0.creation < $1.creation }?.machineID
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
