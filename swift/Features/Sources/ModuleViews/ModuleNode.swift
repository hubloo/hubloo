import DesignSystem
import Foundation

/// ModuleNode is one node of the view of a module, checked and ready to draw: every property the
/// app cannot draw is already gone, so the views never decide what to hide.
public enum ModuleNode: Equatable, Sendable {
    /// A titled block.
    case section(ModuleSection)
    /// A line: an icon, a text and a value on the right.
    case row(ModuleRow)
    /// A thin bar between a label and its value.
    case progressRow(ModuleProgressRow)
    /// A list that folds the children past the first ones.
    case collapsibleList(ModuleCollapsibleList)
    /// A state on its own.
    case status(ActivityStatus)
    /// Added and removed lines.
    case diffStats(ModuleDiffStats)
    /// A labelled value.
    case tile(ModuleTile)
    /// A page outside the app.
    case externalLink(ModuleExternalLink)
    /// An action of the module that holds the node.
    case actionButton(ModuleActionButton)
    /// Children from top to bottom.
    case stack([ModuleNode])
    /// Children from left to right.
    case hStack(ModuleHStack)
}

/// ModuleSection is a titled block; it always has children.
public struct ModuleSection: Equatable, Sendable {
    /// The title, nil for a block without one.
    public var title: String?
    /// The grey text right of the title, such as a reset date.
    public var trailingText: String?
    /// The page about the whole block, opened by a ↗ right of the title.
    public var link: URL?
    /// The children, never empty.
    public var children: [ModuleNode]
}

/// ModuleRowLeading is what stands before the text of a row.
public enum ModuleRowLeading: Equatable, Sendable {
    /// A state, drawn as an icon.
    case status(ActivityStatus)
    /// A symbol of the design system, grey unless toned.
    case symbol(Symbol, tone: ModuleTone?)
}

/// ModuleRow is a line of a block.
public struct ModuleRow: Equatable, Sendable {
    /// The text; empty only when a code stands in for it.
    public var text: String
    /// A short identifier before the text, such as the hash of a commit.
    public var code: String?
    /// Whether the text is set in the mono style.
    public var mono: Bool
    /// Whether the text steps back in the secondary color.
    public var muted: Bool
    /// The icon before the text; nil leaves an empty space so the texts stay aligned.
    public var leading: ModuleRowLeading?
    /// The value on the right.
    public var trailingValue: String?
    /// The color of the value on the right; nil keeps the grey.
    public var trailingTone: ModuleTone?
    /// The lines added and removed, after the value on the right.
    public var trailingDiff: ModuleDiffStats?
    /// The page the row opens when clicked.
    public var link: URL?
    /// When what the row counts started: the value on the right is then the time since, which the
    /// view keeps going.
    public var trailingSince: Date?
    /// The whole of what the row says, shown when the pointer rests on it, such as a command whose
    /// first line alone is the text.
    public var tooltip: String?

    /// trailingText is the value on the right at now: the time since trailingSince to the minute,
    /// else trailingValue.
    public func trailingText(at now: Date) -> String? {
        guard let trailingSince else { return trailingValue }
        return Format.minutes(now.timeIntervalSince(trailingSince))
    }
}

extension ModuleRow {
    /// spoken is what VoiceOver reads of a value on the right: the arrow of a branch, ↑3, as the
    /// commits to push; any other value as it is written.
    static func spoken(_ value: String) -> String {
        guard value.hasPrefix("↑"), let ahead = Int(value.dropFirst()) else { return value }
        return String(localized: "\(ahead) commits to push", bundle: #bundle)
    }
}

/// ModuleProgressRow is a thin bar between a label and its value.
public struct ModuleProgressRow: Equatable, Sendable {
    /// The label, never empty.
    public var label: String
    /// How full the bar is, from 0 to 1.
    public var fraction: Double
    /// The value right of the bar; nil writes the percentage of the fraction.
    public var value: String?
    /// The color of the bar; nil keeps the accent.
    public var tone: ModuleTone?
}

/// ModuleCollapsibleList shows its first children and folds the others.
public struct ModuleCollapsibleList: Equatable, Sendable {
    /// How many children show while folded, at least one.
    public var visibleCount: Int
    /// The text of the line that unfolds the list; nil says how many are folded.
    public var moreLabel: String?
    /// The children, never empty.
    public var children: [ModuleNode]
}

/// ModuleDiffStats are added and removed lines; at least one side is above zero.
public struct ModuleDiffStats: Equatable, Sendable {
    /// The added lines.
    public var added: Int
    /// The removed lines.
    public var removed: Int
}

/// ModuleTile is a labelled value.
public struct ModuleTile: Equatable, Sendable {
    /// The grey label above the value.
    public var label: String
    /// The value, never empty.
    public var value: String
    /// The unit after the value.
    public var unit: String?
    /// How full the thin bar under the value is, from 0 to 1; no bar when nil.
    public var fraction: Double?
}

/// ModuleExternalLink opens a web page outside the app.
public struct ModuleExternalLink: Equatable, Sendable {
    /// The page, always http or https.
    public var url: URL
    /// The text of the link.
    public var label: String
}

/// ModuleActionButton runs an action of the module that holds it.
public struct ModuleActionButton: Equatable, Sendable {
    /// The action, as the module named it.
    public var actionID: String
    /// The label, never empty.
    public var label: String
    /// The emphasis.
    public var style: ActionButtonStyle
    /// Whether the button is shown but does not answer.
    public var disabled: Bool = false
    /// The question asked before the action runs; nil runs it at once.
    public var confirm: String?
}

/// ModuleButtonTap is what a click on an action button does.
public enum ModuleButtonTap: Equatable, Sendable {
    /// Nothing: the button is disabled.
    case ignore
    /// Ask the question first, and run the action once the user agrees.
    case ask(Confirmation)
    /// Run the action at once.
    case run
}

extension ModuleActionButton {
    /// What a click on the button does.
    public var tap: ModuleButtonTap {
        if disabled { return .ignore }
        if let confirm { return .ask(Confirmation(confirm, action: label, isDestructive: style == .destructive)) }
        return .run
    }
}

/// ModuleHStack lays its children out from left to right.
public struct ModuleHStack: Equatable, Sendable {
    /// The children, never empty.
    public var children: [ModuleNode]
    /// Whether a thin separator stands between two children.
    public var divided: Bool

    /// Whether its tiles and progress rows are drawn as labelled values on one line, as the context
    /// of a session is: beside anything but a tile, a tile in its own box would squeeze the bar of
    /// a progress row out and stand taller than the line. A stack of tiles alone draws them as boxes
    /// side by side, and a stack with neither a tile nor a progress row has nothing to draw so.
    public var drawsTilesInline: Bool {
        let hasValue = children.contains {
            switch $0 {
            case .tile, .progressRow: true
            default: false
            }
        }
        let hasOther = children.contains {
            if case .tile = $0 { return false }
            return true
        }
        return hasValue && hasOther
    }
}
