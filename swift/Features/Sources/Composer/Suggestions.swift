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

    /// The text with the token replaced by the chosen name and a space.
    public func complete(_ text: String, with name: String) -> String {
        String(text[..<start]) + name + " "
    }
}

/// SuggestionSource gives the entries of the "/" and "@" lists. The service will list the commands,
/// the skills and the files of a session; until it does, SessionSuggestionSource offers what the
/// session already used.
@MainActor
public protocol SuggestionSource {
    /// The entries for the trigger, in the session sessionID.
    func suggestions(for trigger: SuggestionTrigger, in sessionID: String) -> [Suggestion]
}

/// SessionSuggestionSource suggests the files the agent read or changed in the session, and the
/// skills it loaded.
public struct SessionSuggestionSource: SuggestionSource {
    let store: Store

    public init(store: Store) {
        self.store = store
    }

    public func suggestions(for trigger: SuggestionTrigger, in sessionID: String) -> [Suggestion] {
        SessionSuggestions.suggestions(for: trigger, items: store.items(for: sessionID) ?? [])
    }
}

/// SessionSuggestions finds the entries of the lists in the items of a session.
public enum SessionSuggestions {
    /// The most entries a list shows.
    public static let limit = 8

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

    private static func suggestion(from call: Hubloo_V1_ToolCall, kind: SuggestionTrigger.Kind) -> Suggestion? {
        let input = ToolInput(call.inputJson)
        switch kind {
        case .file:
            let path = call.filePath.isEmpty ? input.string(anyOf: ["file_path", "notebook_path"]) : call.filePath
            guard let path, !path.isEmpty else { return nil }
            let url = URL(fileURLWithPath: path)
            return Suggestion(
                id: path, symbol: .document, name: "@" + url.lastPathComponent,
                detail: url.deletingLastPathComponent().lastPathComponent)
        case .command:
            guard call.name == "Skill", let skill = input.string(anyOf: ["skill", "command", "name"]) else {
                return nil
            }
            return Suggestion(id: skill, symbol: .book, name: "/" + skill, detail: "Skill")
        }
    }

    private static func matches(_ name: String, _ query: String) -> Bool {
        query.isEmpty || name.localizedCaseInsensitiveContains(query)
    }
}
