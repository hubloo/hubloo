import Foundation

/// PlanOutline is a plan of the agent read from its Markdown: its title, and its steps, the items
/// of its numbered or bulleted lists.
public struct PlanOutline: Sendable, Equatable {
    /// The first heading, or the first line before the steps; nil when the plan starts with them.
    public let title: String?
    /// The steps, in order, their inline Markdown kept.
    public let steps: [String]

    /// The outline of the given Markdown. A plan without a list is a single step: its text.
    public init(markdown: String) {
        var title: String?
        var steps: [String] = []
        for raw in markdown.split(separator: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if let step = Self.step(in: line) {
                steps.append(step)
            } else if title == nil, steps.isEmpty, !line.isEmpty {
                title = String(line.drop { $0 == "#" }).trimmingCharacters(in: .whitespaces)
            }
        }
        if steps.isEmpty, let only = title {
            steps = [only]
            title = nil
        }
        self.title = title?.trimmingCharacters(in: CharacterSet(charactersIn: ":").union(.whitespaces))
        self.steps = steps
    }

    /// The text of a list item: "1. x", "1) x", "- x", "* x".
    private static func step(in line: String) -> String? {
        if line.hasPrefix("- ") || line.hasPrefix("* ") {
            return String(line.dropFirst(2))
        }
        let digits = line.prefix { $0.isNumber }
        guard !digits.isEmpty else { return nil }
        let rest = line.dropFirst(digits.count)
        guard rest.hasPrefix(". ") || rest.hasPrefix(") ") else { return nil }
        return String(rest.dropFirst(2))
    }
}
