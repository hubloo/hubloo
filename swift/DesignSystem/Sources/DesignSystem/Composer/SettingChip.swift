import SwiftUI

/// A text-only chip of the bar of the composer (a model, an effort, a mode) that opens its menu
/// above the composer. The menu has labels only, and a checkmark on the active one: no icons. What
/// the entries mean belongs to the owner; the chip only draws them.
public struct SettingChip<Value: Hashable & Sendable>: View {
    let sections: [MenuSection<Value>]
    let options: [MenuOption<Value>]
    let title: String?
    @Binding var selection: Value
    let onOpen: (() -> Void)?
    @State private var isPresented = false
    @State private var hoveredID: Value?
    @Environment(\.theme) private var theme

    /// A chip showing the label of the selected entry, with a menu of the given entries in order;
    /// title names what it picks for VoiceOver, which reads the entry as its value. onOpen runs each
    /// time the menu opens, for an owner that fetches its entries then: the menu shows the new
    /// entries as they come.
    public init(
        _ options: [MenuOption<Value>], selection: Binding<Value>, title: String? = nil,
        onOpen: (() -> Void)? = nil
    ) {
        self.options = options
        self.title = title
        sections = MenuSection.sections(of: options)
        _selection = selection
        self.onOpen = onOpen
    }

    public var body: some View {
        Button {
            isPresented.toggle()
            if isPresented { onOpen?() }
        } label: {
            HStack(spacing: Spacing.xxs) {
                Text(selectedTitle).textStyle(.subtitle, tone: .primary)
                Image(.chevronDown)
                    .iconSize(.small)
                    .foregroundStyle(theme.textSecondary)
                    .accessibilityHidden(true)
            }
            .padding(.vertical, Spacing.xxs)
            .padding(.horizontal, Spacing.s)
            .background(theme.surfaceSecondary, in: .capsule)
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title ?? selectedTitle)
        .accessibilityValue(title == nil ? "" : selectedTitle)
        // The arrow on the bottom edge puts the menu above the chip, over the conversation, where
        // the "/" and "@" lists also open.
        .popover(isPresented: $isPresented, arrowEdge: .bottom) {
            menu
        }
    }

    private var selectedTitle: String {
        options.first { $0.id == selection }?.title ?? ""
    }

    private var menu: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(sections) { section in
                if let title = section.title {
                    MenuHeading(title: title, isPrimary: section.level == .primary)
                }
                ForEach(section.options) { option in
                    Button {
                        selection = option.id
                        isPresented = false
                    } label: {
                        MenuRow(
                            title: option.title, detail: option.subtitle, mono: false,
                            isHighlighted: hoveredID == option.id,
                            leading: checkmark(for: option))
                    }
                    .buttonStyle(.plain)
                    .onHover { hoveredID = $0 ? option.id : nil }
                    .accessibilityAddTraits(option.id == selection ? .isSelected : [])
                }
            }
        }
        .padding(Spacing.xxs)
        .frame(minWidth: Size.menu, alignment: .leading)
    }

    @ViewBuilder private func checkmark(for option: MenuOption<Value>) -> some View {
        if option.id == selection {
            Image(.checkmark)
                .iconSize(.small)
                .foregroundStyle(hoveredID == option.id ? theme.onAccent : theme.accent)
        }
    }
}

/// A heading of a menu: a provider in the primary color, or a family in grey aligned with the
/// labels of the rows.
private struct MenuHeading: View {
    let title: String
    let isPrimary: Bool

    var body: some View {
        HStack(spacing: Spacing.s) {
            if !isPrimary {
                // The empty column of the checkmarks, so the family lines up with the labels.
                Color.clear.frame(width: IconSize.large.points, height: 0)
            }
            Text(title).textStyle(isPrimary ? .heading : .subtitle)
        }
        .padding(.horizontal, Spacing.s)
        .padding(.top, Spacing.xs)
        .padding(.bottom, Spacing.hairline)
    }
}

private struct SettingChipPreview: View {
    @State private var model = ComposerSample.models[2].id
    @State private var effort = ComposerSample.efforts[2].id

    var body: some View {
        HStack(spacing: Spacing.xs) {
            SettingChip(ComposerSample.models, selection: $model)
            SettingChip(ComposerSample.efforts, selection: $effort)
        }
    }
}

#Preview("Light") { SettingChipPreview().previewSurface(.light) }

#Preview("Dark") { SettingChipPreview().previewSurface(.dark) }
