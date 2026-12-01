import DesignSystem

extension Symbol {
    /// The symbols a row of a module may draw, as Row.symbol lists them in the view language.
    static let moduleSymbols: Set<Symbol> = [
        .folder, .branch, .pullRequest, .merged, .worktree, .commit, .checkmark, .document, .read, .terminal, .globe,
        .plug, .book, .photo, .agents, .plan, .clock, .search, .sessions, .laptop,
    ]

    /// The symbol a module names by the name of its SF Symbol, nil when a row may not draw it: a view
    /// never reaches an SF Symbol the design system has not chosen for the modules.
    init?(moduleName name: String) {
        guard let symbol = Symbol(rawValue: name), Self.moduleSymbols.contains(symbol) else { return nil }
        self = symbol
    }
}
