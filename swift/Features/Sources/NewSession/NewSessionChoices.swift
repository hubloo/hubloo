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

    /// FolderChoice describes the folder at path.
    public init(path: String, home: String = NSHomeDirectory()) {
        id = ProjectIndex.key(ofFolder: path)
        name = ProjectIndex.name(ofFolder: path) ?? path
        detail = PathDisplay.parent(of: path, home: home)
    }
}

/// NewSessionChoices lists the machines and the folders of the "Machine ⌄ / Dossier ⌄" line, and the
/// ones it starts on.
public enum NewSessionChoices {
    /// machines are the machines connected to the app, in the order of the settings, then the others by
    /// name.
    public static func machines(info: [String: Hubloo_V1_Machine], entries: [MachineEntry]) -> [MachineChoice] {
        let rank = Dictionary(entries.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
        return info.map { id, machine in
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

    /// projects are the folders of the projects of machineID, in the manual order of the projects, a new
    /// one on top.
    public static func projects(
        on machineID: String?, sessions: [Hubloo_V1_Session], order: ManualOrder, home: String = NSHomeDirectory()
    ) -> [FolderChoice] {
        let groups = ProjectIndex.projects(from: sessions.filter { !$0.archived && $0.machineID == machineID })
        return ManualOrdering.ordered(groups, order: order.projects, id: \.id, created: \.creation)
            .map { FolderChoice(path: $0.id, home: home) }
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
        if path.hasPrefix("~/") { return ProjectIndex.key(ofFolder: home + path.dropFirst(1)) }
        return path.hasPrefix("/") ? ProjectIndex.key(ofFolder: path) : nil
    }

    /// defaultMachine is the machine a new session starts on: the one of the latest session if it is
    /// still connected, else the first one.
    public static func defaultMachine(_ machines: [MachineChoice], sessions: [Hubloo_V1_Session]) -> String? {
        let latest = sessions.max { $0.creation < $1.creation }?.machineID
        if let latest, machines.contains(where: { $0.id == latest }) { return latest }
        return machines.first?.id
    }

    /// defaultFolder is the folder a new session starts in: the project open in the sidebar, else the
    /// folder of the latest session on machineID.
    public static func defaultFolder(
        on machineID: String?, openProject: String?, sessions: [Hubloo_V1_Session]
    ) -> String? {
        if let openProject { return openProject }
        let latest = sessions.filter { $0.machineID == machineID && !$0.cwd.isEmpty }.max { $0.creation < $1.creation }
        return latest.map { ProjectIndex.key(ofFolder: $0.cwd) }
    }

    private static func normalized(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }
}
