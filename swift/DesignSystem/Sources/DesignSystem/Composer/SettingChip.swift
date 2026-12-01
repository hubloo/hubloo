import SwiftUI

/// A text-only chip of the bar of the composer (a model, an effort, a mode) that opens its menu
/// above the composer. The menu has labels only, and a checkmark on the active one: no icons. What
/// the entries mean belongs to the owner; the chip only draws them.
public struct SettingChip<Value: Hashable & Sendable>: View {
    let sections: [MenuSection<Value>]
    let options: [MenuOption<Value>]
    let title: String?
    let label: ChipLabel
    @Binding var selection: Value
    let onOpen: (() -> Void)?
    @State private var isPresented = false
    @State private var hoveredID: Value?
    @Environment(\.theme) private var theme

    /// A chip showing its label, by default that of the selected entry, with a menu of the given
    /// entries in order; title names what it picks for VoiceOver, which reads the label as its
    /// value, and stands in grey for a label not known yet. onOpen runs each time the menu opens,
    /// for an owner that fetches its entries then: the menu shows the new entries as they come.
    public init(
        _ options: [MenuOption<Value>], selection: Binding<Value>, title: String? = nil,
        label: ChipLabel = .selected, onOpen: (() -> Void)? = nil
    ) {
        self.options = options
        self.title = title
        self.label = label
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
                Text(selectedTitle ?? title ?? "").textStyle(
                    .subtitle, tone: selectedTitle == nil || label.isTentative ? .secondary : .primary)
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
        .accessibilityLabel(title ?? selectedTitle ?? "")
        .accessibilityValue(title == nil ? "" : label.spoken(selectedTitle))
        // The arrow on the bottom edge puts the menu above the chip, over the conversation, where
        // the "/" and "@" lists also open.
        .popover(isPresented: $isPresented, arrowEdge: .bottom) {
            menu
        }
    }

    /// The label of the selection, nil while it is not known.
    private var selectedTitle: String? {
        label.text(selected: options.first { $0.id == selection }?.title)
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

/// ChipLabel is what a chip or a menu button shows of its selection.
public enum ChipLabel: Sendable, Equatable {
    /// The label of the selected entry.
    case selected
    /// What the owner knows the selection stands for, such as the value a setting left to the
    /// machine resolves to; nil while it is not known, which shows a placeholder.
    case known(String?)
    /// What the owner last knew the selection stood for, which may no longer hold: shown in grey.
    case tentative(String)

    /// The text shown, given the label of the selected entry; nil while it is not known.
    public func text(selected: String?) -> String? {
        switch self {
        case .selected: selected
        case .known(let text): text
        case .tentative(let text): text
        }
    }

    /// What VoiceOver reads of the text shown: not known yet while unknown, and a tentative text
    /// with a note that it is not confirmed.
    public func spoken(_ text: String?) -> String {
        guard let text else { return String(localized: "not known yet", bundle: #bundle) }
        return isTentative ? String(localized: "\(text), not confirmed", bundle: #bundle) : text
    }

    /// Whether the text shown may no longer hold, which draws it in grey.
    public var isTentative: Bool {
        if case .tentative = self { return true }
        return false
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
