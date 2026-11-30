/// An entry of a menu of the composer. The design system knows nothing of what it selects: the
/// owner gives the value, its label, and where it sits in the menu, in order.
public struct MenuOption<Value: Hashable & Sendable>: Identifiable, Hashable, Sendable {
    /// The value the entry selects.
    public let id: Value
    /// Its label.
    public let title: String
    /// A grey detail on the right, for the rare menu that needs one.
    public let subtitle: String?
    /// The first-level heading the entry sits under: a provider.
    public let section: String?
    /// The small grey heading the entry sits under: a family.
    public let group: String?

    /// An entry of the given value and label.
    public init(_ id: Value, title: String, subtitle: String? = nil, section: String? = nil, group: String? = nil) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.section = section
        self.group = group
    }
}

/// A run of entries under a heading, as a menu draws them.
public struct MenuSection<Value: Hashable & Sendable>: Identifiable, Hashable, Sendable {
    /// How a heading reads.
    public enum Level: Sendable, Hashable {
        /// A first-level heading in the primary color, without entries of its own.
        case primary
        /// A small grey heading aligned with the labels.
        case secondary
    }

    /// The position of the run in the menu.
    public let id: Int
    /// The heading, absent for a plain run.
    public let title: String?
    /// The level of the heading.
    public let level: Level
    /// The entries.
    public let options: [MenuOption<Value>]

    /// The runs of the given entries, in their order: a primary heading each time the section
    /// changes, a secondary one each time the group changes.
    public static func sections(of options: [MenuOption<Value>]) -> [MenuSection] {
        var sections: [MenuSection] = []
        var section: String?
        for option in options {
            if option.section != section, let title = option.section {
                sections.append(MenuSection(id: sections.count, title: title, level: .primary, options: []))
            }
            let continues = sections.last.map { $0.level == .secondary && $0.title == option.group } ?? false
            if continues, option.section == section, let last = sections.popLast() {
                sections.append(
                    MenuSection(id: last.id, title: last.title, level: .secondary, options: last.options + [option]))
            } else {
                sections.append(
                    MenuSection(id: sections.count, title: option.group, level: .secondary, options: [option]))
            }
            section = option.section
        }
        return sections
    }
}
