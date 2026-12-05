import DesignSystem
import Foundation
import Kit

/// SuggestionTrigger is the token of the text the "/" or "@" list completes.
public struct SuggestionTrigger: Sendable, Equatable {
    /// What a trigger completes.
    public enum Kind: Sendable, Equatable {
        /// "/" at the start of the text: a command or a skill.
        case command
        /// "@" starting the last word: a file.
        case file
    }

    public let kind: Kind
    /// What was typed after the sign.
    public let query: String
    /// Where the token, its sign included, starts in the text.
    public let start: String.Index

    /// The trigger the end of the text holds, if any: "/rev" alone, or "… @src/ro".
    public static func detect(in text: String) -> SuggestionTrigger? {
        if text.hasPrefix("/"), !text.contains(where: \.isWhitespace) {
            return SuggestionTrigger(kind: .command, query: String(text.dropFirst()), start: text.startIndex)
        }
        let wordStart = text.lastIndex(where: \.isWhitespace).map(text.index(after:)) ?? text.startIndex
        guard text[wordStart...].hasPrefix("@") else { return nil }
        return SuggestionTrigger(kind: .file, query: String(text[text.index(after: wordStart)...]), start: wordStart)
    }

    /// The text with the token replaced by the chosen name and a space; a folder keeps the token
    /// open, without the space, so the list goes on with what it holds.
    public func complete(_ text: String, with name: String, isOpen: Bool = false) -> String {
        String(text[..<start]) + name + (isOpen ? "" : " ")
    }
}

/// SuggestionSource gives the entries of the "/" and "@" lists.
@MainActor
public protocol SuggestionSource {
    /// The entries for the trigger, in the session sessionID.
    func suggestions(for trigger: SuggestionTrigger, in sessionID: String) async -> [Suggestion]
    /// Asks again for the commands of the session sessionID when they are old, and tells whether
    /// the list of commands changed.
    func refreshCommands(in sessionID: String) async -> Bool
}

extension SuggestionSource {
    public func refreshCommands(in sessionID: String) async -> Bool { false }
}

/// SessionSuggestionSource asks the machine of the session for its commands, its skills and the
/// files of its folder. The commands never wait for the machine, which may start an agent to list
/// them: those last known for the session or its folder, else for another folder of its machine,
/// which the Store keeps, answer at once and are filtered as the user types; they are asked again
/// at most every Store.menuRefreshInterval. The files are searched on each keystroke. While no
/// commands are known, or when the machine cannot answer, it suggests what the session already
/// used: the files the agent read or changed, the skills it loaded.
@MainActor
public final class SessionSuggestionSource: SuggestionSource {
    let store: Store

    public init(store: Store) {
        self.store = store
    }

    public func suggestions(for trigger: SuggestionTrigger, in sessionID: String) async -> [Suggestion] {
        switch trigger.kind {
        case .command:
            if let commands = knownCommands(for: sessionID), !commands.isEmpty {
                return SessionSuggestions.suggestions(for: trigger.query, commands: commands)
            }
        case .file:
            if let files = try? await store.suggestFiles(
                for: sessionID, query: trigger.query, limit: Int32(SessionSuggestions.limit))
            {
                return files.map(SessionSuggestions.suggestion(for:))
            }
        }
        return SessionSuggestions.suggestions(for: trigger, items: store.ownItems(of: sessionID))
    }

    public func refreshCommands(in sessionID: String) async -> Bool {
        let before = knownCommands(for: sessionID)
        await store.refreshCommands(for: sessionID)
        return knownCommands(for: sessionID) != before
    }

    /// The commands the list draws from: those kept for the session or its folder, else those of
    /// another folder of its machine, which stand for them until its own come.
    private func knownCommands(for sessionID: String) -> [Hubloo_V1_Command]? {
        store.keptCommands(for: sessionID) ?? store.keptMachineCommands(for: sessionID)
    }
}

/// SessionSuggestions writes the entries of the lists: from the menus of the service, or from the
/// items of a session.
public enum SessionSuggestions {
    /// The most entries a list shows.
    public static let limit = 8

    /// The commands whose name or alias holds query, those that start with it first, then in the
    /// order of the service.
    public static func suggestions(for query: String, commands: [Hubloo_V1_Command]) -> [Suggestion] {
        let names = { (command: Hubloo_V1_Command) in [command.name] + command.aliases }
        let matching = commands.filter { command in
            query.isEmpty || names(command).contains { $0.localizedCaseInsensitiveContains(query) }
        }
        let starting = matching.filter { command in
            names(command).contains { $0.lowercased().hasPrefix(query.lowercased()) }
        }
        let others = matching.filter { command in !starting.contains { $0.name == command.name } }
        return (starting + others).prefix(limit).map { command in
            let isSkill = command.kind == .skill
            return Suggestion(
                id: command.name, symbol: isSkill ? .book : .terminal, name: "/" + command.name,
                detail: command.description_p.isEmpty
                    ? (isSkill ? String(localized: "Skill", bundle: #bundle) : nil) : command.description_p)
        }
    }

    /// The entry of a file or a folder of the folder of the session: its name, and the folder it is
    /// in. A folder ends with a slash, which keeps the list open on what it holds.
    public static func suggestion(for file: Hubloo_V1_FileSuggestion) -> Suggestion {
        let path = file.path.hasSuffix("/") ? String(file.path.dropLast()) : file.path
        let parts = path.split(separator: "/")
        let name = parts.last.map(String.init) ?? path
        let folder = parts.dropLast().joined(separator: "/")
        let slash = file.directory ? "/" : ""
        return Suggestion(
            id: path + slash, symbol: file.directory ? .folder : .document, name: "@" + name + slash,
            detail: folder.isEmpty ? nil : folder)
    }

    /// The entries matching the trigger, the most recently used first.
    public static func suggestions(for trigger: SuggestionTrigger, items: [Hubloo_V1_Item]) -> [Suggestion] {
        let calls = items.reversed().compactMap { item -> Hubloo_V1_ToolCall? in
            if case .toolCall(let call) = item.content { return call }
            return nil
        }
        var seen = Set<String>()
        var result: [Suggestion] = []
        for call in calls {
            guard let suggestion = suggestion(from: call, kind: trigger.kind),
                matches(suggestion.name, trigger.query), seen.insert(suggestion.id).inserted
            else { continue }
            result.append(suggestion)
            if result.count == limit { break }
        }
        return result
    }

    /// The entry a call names. Its input is read only when needed: the "/" list opens on these
    /// entries as the user types, and a long session holds thousands of calls.
    private static func suggestion(from call: Hubloo_V1_ToolCall, kind: SuggestionTrigger.Kind) -> Suggestion? {
        switch kind {
        case .file:
            let path =
                call.filePath.isEmpty
                ? ToolInput(call.inputJson).string(anyOf: ["file_path", "notebook_path"]) : call.filePath
            guard let path, !path.isEmpty else { return nil }
            let url = URL(fileURLWithPath: path)
            return Suggestion(
                id: path, symbol: .document, name: "@" + url.lastPathComponent,
                detail: url.deletingLastPathComponent().lastPathComponent)
        case .command:
            guard call.name == "Skill",
                let skill = ToolInput(call.inputJson).string(anyOf: ["skill", "command", "name"])
            else {
                return nil
            }
            return Suggestion(
                id: skill, symbol: .book, name: "/" + skill, detail: String(localized: "Skill", bundle: #bundle))
        }
    }

    private static func matches(_ name: String, _ query: String) -> Bool {
        query.isEmpty || name.localizedCaseInsensitiveContains(query)
    }
}
