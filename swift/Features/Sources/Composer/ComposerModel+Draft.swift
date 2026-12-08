import Foundation

/// The draft of the composer: the messages it takes back to send again.
extension ComposerModel {
    /// Adds messages that never reached the agent after the text of the composer, to send again or
    /// not: one message, as the user would have written them in a row.
    public func restore(_ messages: [String]) {
        guard messages.contains(where: { !Self.isBlank($0) }) else { return }
        text = Self.draft(joining: [text] + messages)
    }

    /// The text of a draft made of parts, the blank ones left out, each separated from the next by
    /// an empty line.
    static func draft(joining parts: [String]) -> String {
        parts.filter { !isBlank($0) }
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .joined(separator: "\n\n")
    }
}
