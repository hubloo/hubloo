import SwiftUI

/// TextSwitcher switches between a few views named in words: "Chats / Tasks" at the top of the
/// sidebar, whose segments share its width, or the kinds of the files of a page, each segment as wide
/// as its word.
public struct TextSwitcher<Value: Hashable & Sendable>: View {
    let options: [MenuOption<Value>]
    @Binding var selection: Value
    let fillsWidth: Bool
    @Namespace private var namespace

    /// A switcher among options, bound to the one shown; fillsWidth gives its segments an equal share
    /// of the width it is offered.
    public init(_ options: [MenuOption<Value>], selection: Binding<Value>, fillsWidth: Bool = true) {
        self.options = options
        _selection = selection
        self.fillsWidth = fillsWidth
    }

    public var body: some View {
        HStack(spacing: 0) {
            ForEach(options) { option in
                SwitcherSegment(isSelected: option.id == selection, namespace: namespace) {
                    selection = option.id
                } label: { tone in
                    Text(option.title)
                        .textStyle(.heading, tone: tone)
                        .lineLimit(1)
                        .padding(.horizontal, fillsWidth ? 0 : Spacing.sm)
                        .frame(maxWidth: fillsWidth ? .infinity : nil)
                        .frame(height: Size.sidebarLine)
                        .padding(.vertical, Spacing.xs)
                }
            }
        }
        .segmentedTrack(selection: selection)
    }
}

/// SymbolOption is a segment of a SymbolSwitcher: what it selects, its symbol and its name.
public struct SymbolOption<Value: Hashable & Sendable>: Identifiable, Sendable {
    public let id: Value
    let symbol: Symbol
    let help: String

    /// The segment that selects id, drawn as symbol and named by help.
    public init(_ id: Value, symbol: Symbol, help: String) {
        self.id = id
        self.symbol = symbol
        self.help = help
    }
}

/// SymbolSwitcher switches between a few ways to show the same thing, each a small symbol.
public struct SymbolSwitcher<Value: Hashable & Sendable>: View {
    let options: [SymbolOption<Value>]
    @Binding var selection: Value
    @Namespace private var namespace
    @Environment(\.theme) private var theme

    /// A switcher among options, bound to the one shown.
    public init(_ options: [SymbolOption<Value>], selection: Binding<Value>) {
        self.options = options
        _selection = selection
    }

    public var body: some View {
        HStack(spacing: 0) {
            ForEach(options) { option in
                SwitcherSegment(isSelected: option.id == selection, namespace: namespace) {
                    selection = option.id
                } label: { tone in
                    Image(option.symbol)
                        .iconSize(.small)
                        .foregroundStyle(tone.color(in: theme))
                        .frame(width: Size.control, height: Size.smallControl)
                }
                .help(option.help)
                .accessibilityLabel(option.help)
            }
        }
        .segmentedTrack(selection: selection)
    }
}

// The previews show their samples as they are.
// swiftlint:disable design_system_text
private struct SwitchersPreview: View {
    @State private var tab = 1
    @State private var mode = 0

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.m) {
            TextSwitcher([MenuOption(0, title: "Chats"), MenuOption(1, title: "Tasks")], selection: $tab)
            SymbolSwitcher(
                [SymbolOption(0, symbol: .columns, help: "Board"), SymbolOption(1, symbol: .branch, help: "Graph")],
                selection: $mode)
        }
    }
}

#Preview("Light") { SwitchersPreview().previewSurface(.light, on: .background, width: Size.sidebar) }

#Preview("Dark") { SwitchersPreview().previewSurface(.dark, on: .background, width: Size.sidebar) }
// swiftlint:enable design_system_text
