import DesignSystem
import Foundation
import Kit

/// ModuleCatalogue is the version of the catalogue of components the app draws.
public enum ModuleCatalogue {
    /// The highest component version the app knows. A node that needs a later one is hidden rather
    /// than drawn wrong; a node without a version is drawn as the first one.
    public static let version: Int32 = 1

    /// How many children a list shows while folded when the module leaves it unset.
    static let defaultVisibleCount = 5
}

extension ModuleNode {
    /// The node of view, nil when there is nothing to draw: a component unknown to this app or that
    /// needs a later version of the catalogue, an enum value it does not know where the value is the
    /// whole content, or a node empty once its own hidden parts are gone. An unknown enum value that
    /// only qualifies a node, such as a tone, falls back to its default.
    public init?(_ view: Hubloo_V1_View) {
        guard view.componentVersion <= ModuleCatalogue.version, let component = view.component,
            let node = Self.node(component)
        else { return nil }
        self = node
    }

    // One case per component of the catalogue: the switch grows with it, and stays exhaustive.
    // swiftlint:disable:next cyclomatic_complexity
    private static func node(_ component: Hubloo_V1_View.OneOf_Component) -> ModuleNode? {
        switch component {
        case .section(let section): ModuleSection(section).map(ModuleNode.section)
        case .row(let row): ModuleRow(row).map(ModuleNode.row)
        case .progressRow(let row): ModuleProgressRow(row).map(ModuleNode.progressRow)
        case .collapsibleList(let list): ModuleCollapsibleList(list).map(ModuleNode.collapsibleList)
        case .statusIcon(let icon): ActivityStatus(icon.kind).map(ModuleNode.status)
        case .diffStats(let stats): ModuleDiffStats(stats).map(ModuleNode.diffStats)
        case .tile(let tile): ModuleTile(tile).map(ModuleNode.tile)
        case .externalLink(let link): ModuleExternalLink(link).map(ModuleNode.externalLink)
        case .actionButton(let button): ModuleActionButton(button).map(ModuleNode.actionButton)
        case .stack(let stack): nodes(stack.children).map(ModuleNode.stack)
        case .hStack(let stack):
            nodes(stack.children).map { ModuleNode.hStack(ModuleHStack(children: $0, divided: stack.divided)) }
        }
    }

    /// The nodes of children that have something to draw, nil when none has.
    static func nodes(_ children: [Hubloo_V1_View]) -> [ModuleNode]? {
        let nodes = children.compactMap(ModuleNode.init)
        return nodes.isEmpty ? nil : nodes
    }
}

extension ModuleSection {
    init?(_ section: Hubloo_V1_Section) {
        guard let children = ModuleNode.nodes(section.children) else { return nil }
        self.init(
            title: section.title.nonEmpty, trailingText: section.trailingText.nonEmpty,
            link: URL(webAddress: section.link), children: children)
    }
}

extension ModuleRow {
    init?(_ row: Hubloo_V1_Row) {
        let code = row.code.nonEmpty
        guard !row.text.isEmpty || code != nil else { return nil }
        self.init(
            text: row.text, code: code, mono: row.mono, muted: row.muted, leading: ModuleRowLeading(row),
            trailingValue: row.trailingValue.nonEmpty, trailingTone: ModuleTone(row.trailingTone),
            trailingDiff: row.hasTrailingDiff ? ModuleDiffStats(row.trailingDiff) : nil,
            link: URL(webAddress: row.link), trailingSince: row.hasTrailingSince ? row.trailingSince.date : nil,
            tooltip: row.tooltip.nonEmpty)
    }
}

extension ModuleRowLeading {
    /// The state of row when it has one the app knows, else its symbol when the design system has
    /// it: a state stands in place of the symbol.
    init?(_ row: Hubloo_V1_Row) {
        if let status = ActivityStatus(row.status) {
            self = .status(status)
        } else if let symbol = Symbol(moduleName: row.symbol) {
            self = .symbol(symbol, tone: ModuleTone(row.symbolTone))
        } else {
            return nil
        }
    }
}

extension ModuleProgressRow {
    init?(_ row: Hubloo_V1_ProgressRow) {
        guard !row.label.isEmpty else { return nil }
        self.init(
            label: row.label, fraction: Double(clamping: row.fraction), value: row.valueText.nonEmpty,
            tone: ModuleTone(row.tone))
    }
}

extension ModuleCollapsibleList {
    init?(_ list: Hubloo_V1_CollapsibleList) {
        guard let children = ModuleNode.nodes(list.children) else { return nil }
        let visible = list.visibleCount > 0 ? Int(list.visibleCount) : ModuleCatalogue.defaultVisibleCount
        self.init(visibleCount: visible, moreLabel: list.moreLabel.nonEmpty, children: children)
    }
}

extension ModuleDiffStats {
    /// The counts of a diff, nil when neither side has a line: a zero side is not shown.
    init?(_ stats: Hubloo_V1_DiffStats) {
        guard stats.added > 0 || stats.removed > 0 else { return nil }
        self.init(added: Int(max(stats.added, 0)), removed: Int(max(stats.removed, 0)))
    }
}

extension ModuleTile {
    init?(_ tile: Hubloo_V1_Tile) {
        guard !tile.value.isEmpty else { return nil }
        self.init(
            label: tile.label, value: tile.value, unit: tile.unit.nonEmpty,
            fraction: tile.hasFraction ? Double(clamping: tile.fraction) : nil)
    }
}

extension ModuleExternalLink {
    init?(_ link: Hubloo_V1_ExternalLink) {
        guard let url = URL(webAddress: link.url) else { return nil }
        self.init(url: url, label: Self.label(link.label, of: url))
    }

    /// The text to show for a link to url labelled label: the label, followed by the host of url
    /// when a word of the label reads as the address of another site, which would hide where the
    /// link leads. No label shows the address itself.
    static func label(_ label: String, of url: URL) -> String {
        let label = label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !label.isEmpty else { return url.absoluteString }
        let host = url.host()?.lowercased() ?? ""
        let misleading = label.split(whereSeparator: \.isWhitespace).contains { word in
            guard let named = namedHost(String(word)) else { return false }
            return named != host
        }
        return misleading ? "\(label) (\(host))" : label
    }

    /// The host word reads as an address of, nil when it does not read as one: a word with a
    /// scheme, or a host followed by a path, such as github.com/x. A file name such as README.md
    /// is not an address.
    private static func namedHost(_ word: String) -> String? {
        if word.contains("://") {
            return URLComponents(string: word)?.host?.lowercased() ?? ""
        }
        guard let slash = word.firstIndex(of: "/"), slash != word.startIndex else { return nil }
        let host = word[..<slash]
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count >= 2, parts.allSatisfy({ !$0.isEmpty }), let last = parts.last, last.count >= 2,
            last.allSatisfy(\.isLetter)
        else { return nil }
        return host.lowercased()
    }
}

extension ModuleActionButton {
    init?(_ button: Hubloo_V1_ActionButton) {
        guard !button.actionID.isEmpty, !button.label.isEmpty else { return nil }
        self.init(
            actionID: button.actionID, label: button.label, style: ActionButtonStyle(button.style),
            disabled: button.disabled, confirm: button.confirm.nonEmpty)
    }
}

extension ActivityStatus {
    /// The state of kind, nil when it is unset or unknown to this app.
    init?(_ kind: Hubloo_V1_StatusKind) {
        switch kind {
        case .pending: self = .pending
        case .running: self = .working
        case .succeeded: self = .done
        case .failed: self = .failed
        case .cancelled: self = .cancelled
        case .skipped: self = .skipped
        case .taskPending: self = .taskPending
        case .taskActive: self = .taskActive
        case .taskDone: self = .taskDone
        case .unspecified, .UNRECOGNIZED: return nil
        }
    }
}

extension ActionButtonStyle {
    /// The emphasis of style; secondary when it is unset or unknown to this app.
    init(_ style: Hubloo_V1_ActionButtonStyle) {
        switch style {
        case .primary: self = .primary
        case .destructive: self = .destructive
        case .secondary, .unspecified, .UNRECOGNIZED: self = .secondary
        }
    }
}

extension ModuleTone {
    /// The tone of tone, nil for the default color: unset, or unknown to this app.
    init?(_ tone: Hubloo_V1_Tone) {
        switch tone {
        case .secondary: self = .secondary
        case .accent: self = .accent
        case .success: self = .success
        case .warning: self = .warning
        case .danger: self = .danger
        case .merged: self = .merged
        case .unspecified, .UNRECOGNIZED: return nil
        }
    }
}

extension URL {
    /// The web page of address, nil unless it is an http or https URL with a host: a view never
    /// opens a file or another app.
    init?(webAddress address: String) {
        guard let components = URLComponents(string: address),
            let scheme = components.scheme?.lowercased(), scheme == "http" || scheme == "https",
            components.host?.isEmpty == false, let url = components.url
        else { return nil }
        self = url
    }
}

extension Double {
    /// A fraction from 0 to 1 of value; NaN, which min and max let through, reads as 0.
    init(clamping value: Double) {
        self = value.isNaN ? 0 : Swift.min(Swift.max(value, 0), 1)
    }
}

extension String {
    /// The string, nil when it is empty: the empty string of protobuf means unset.
    var nonEmpty: String? { isEmpty ? nil : self }
}
