import SwiftUI

/// MenuItem is an entry of a floating menu, laid out like the "/" and "@" lists and the menus of
/// the setting chips: a grey symbol, a name, a grey detail, and the accent under the pointer or the
/// arrow keys.
public struct MenuItem: View {
    let symbol: Symbol?
    let title: String
    let detail: String?
    let isChecked: Bool
    let isSelected: Bool
    let action: () -> Void
    @State private var isHovered = false
    @Environment(\.theme) private var theme

    /// MenuItem runs action. The symbol leads the row; a checked entry shows a checkmark instead;
    /// a selected entry is highlighted as if under the pointer, for the arrow keys.
    public init(
        _ title: String, symbol: Symbol? = nil, detail: String? = nil, isChecked: Bool = false,
        isSelected: Bool = false, action: @escaping () -> Void
    ) {
        self.symbol = symbol
        self.title = title
        self.detail = detail
        self.isChecked = isChecked
        self.isSelected = isSelected
        self.action = action
    }

    public var body: some View {
        let isHighlighted = isHovered || isSelected
        Button(action: action) {
            MenuRow(
                title: title, detail: detail, mono: false, isHighlighted: isHighlighted,
                leading: leading(isHighlighted: isHighlighted))
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
    }

    @ViewBuilder private func leading(isHighlighted: Bool) -> some View {
        if isChecked {
            Image(.checkmark)
                .iconSize(.small)
                .foregroundStyle(isHighlighted ? theme.onAccent : theme.accent)
        } else if let symbol {
            Image(symbol)
                .iconSize(.medium)
                .foregroundStyle(isHighlighted ? theme.onAccent : theme.textSecondary)
        }
    }
}

/// OptionMenu is the content of the popover of a menu of options: its headings and its entries,
/// a checkmark on the selected one.
struct OptionMenu<Value: Hashable & Sendable>: View {
    let options: [MenuOption<Value>]
    let selection: Value
    let onSelect: (Value) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(MenuSection.sections(of: options)) { section in
                if let title = section.title {
                    SectionLabel(title)
                }
                ForEach(section.options) { option in
                    MenuItem(option.title, detail: option.subtitle, isChecked: option.id == selection) {
                        onSelect(option.id)
                    }
                }
            }
        }
        .padding(Spacing.xxs)
        .frame(minWidth: Size.popupMenu, alignment: .leading)
    }
}

// The previews show their samples as they are.
// swiftlint:disable design_system_text
private struct MenuItemPreview: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SectionLabel("Projects")
            MenuItem("api", symbol: .folder, detail: "~/dev/api", isChecked: true) {}
            MenuItem("landing", symbol: .folder, detail: "~/dev/landing", isSelected: true) {}
            SectionLabel("Recent")
            MenuItem("Downloads", symbol: .folder, detail: "~") {}
        }
        .frame(width: Size.folderMenu)
    }
}

#Preview("Light") { MenuItemPreview().previewSurface(.light, width: Size.chatMinimum) }

#Preview("Dark") { MenuItemPreview().previewSurface(.dark, width: Size.chatMinimum) }
// swiftlint:enable design_system_text
