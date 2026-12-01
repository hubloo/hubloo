import SwiftUI

/// A text-only chip of the bar of the composer, such as the mode, that opens its menu above the
/// composer. The menu has labels only, and a checkmark on the active one: no icons. What the
/// entries mean belongs to the owner; the chip only draws them.
public struct SettingChip<Value: Hashable & Sendable>: View {
    let options: [MenuOption<Value>]
    let title: String?
    @Binding var selection: Value
    @State private var isPresented = false
    @State private var hoveredID: Value?
    @Environment(\.theme) private var theme

    /// A chip showing the label of the selected entry, with a menu of the given entries in order;
    /// title names what it picks for VoiceOver, which reads the label as its value.
    public init(_ options: [MenuOption<Value>], selection: Binding<Value>, title: String? = nil) {
        self.options = options
        self.title = title
        _selection = selection
    }

    public var body: some View {
        Button {
            isPresented.toggle()
        } label: {
            ChipFace(text: selectedTitle ?? title ?? "", isGrey: selectedTitle == nil)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title ?? selectedTitle ?? "")
        .accessibilityValue(title == nil ? "" : selectedTitle ?? "")
        // The arrow on the bottom edge puts the menu above the chip, over the conversation, where
        // the "/" and "@" lists also open.
        .popover(isPresented: $isPresented, arrowEdge: .bottom) {
            menu
        }
    }

    /// The label of the selection, nil when no entry is selected.
    private var selectedTitle: String? {
        options.first { $0.id == selection }?.title
    }

    private var menu: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(options) { option in
                Button {
                    selection = option.id
                    isPresented = false
                } label: {
                    MenuRow(
                        title: option.title, detail: option.subtitle, mono: false,
                        isHighlighted: hoveredID == option.id,
                        leading: MenuCheckmark(isChecked: option.id == selection, isHighlighted: hoveredID == option.id)
                    )
                }
                .buttonStyle(.plain)
                .onHover { hoveredID = $0 ? option.id : nil }
                .accessibilityAddTraits(option.id == selection ? .isSelected : [])
            }
        }
        .padding(Spacing.xxs)
        .frame(minWidth: Size.menu, alignment: .leading)
    }
}

/// ChipFace is the face of a chip of the composer: its text and a chevron on a grey capsule, the
/// text in grey for a placeholder or a value that may no longer hold.
struct ChipFace: View {
    let text: String
    let isGrey: Bool
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(spacing: Spacing.xxs) {
            Text(text)
                .textStyle(.subtitle, tone: isGrey ? .secondary : .primary)
                .lineLimit(1)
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
}

/// MenuCheckmark is the leading slot of an entry of a menu: a checkmark on the active entry, in
/// white on the highlighted one. The slot keeps its room on the other entries, so every label
/// starts at the same place.
struct MenuCheckmark: View {
    let isChecked: Bool
    let isHighlighted: Bool
    @Environment(\.theme) private var theme

    var body: some View {
        Image(.checkmark)
            .iconSize(.small)
            .foregroundStyle(isHighlighted ? theme.onAccent : theme.accent)
            .opacity(isChecked ? 1 : 0)
            .accessibilityHidden(true)
    }
}

/// ChipLabel is what a chip shows of a value its owner knows: a placeholder while unknown, and grey
/// while the owner is not sure it still holds.
public enum ChipLabel: Sendable, Equatable {
    /// What the owner knows the value stands for, such as what a setting left to the machine
    /// resolves to; nil while it is not known, which shows a placeholder.
    case known(String?)
    /// What the owner last knew the value stood for, which may no longer hold: shown in grey.
    case tentative(String)

    /// The text shown; nil while it is not known.
    public var text: String? {
        switch self {
        case .known(let text): text
        case .tentative(let text): text
        }
    }

    /// What VoiceOver reads of a text shown: not known yet while unknown, and a tentative text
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

/// A heading of a menu: a provider, or a family in grey aligned with the labels of the rows.
struct MenuHeading: View {
    let title: String
    let isPrimary: Bool

    var body: some View {
        HStack(spacing: Spacing.s) {
            if !isPrimary {
                // The empty column of the checkmarks, so the family lines up with the labels.
                Color.clear.frame(width: IconSize.large.points, height: 0)
            }
            Text(title)
                .textStyle(.subtitle, tone: .secondary, weight: isPrimary ? .semibold : nil)
                .lineLimit(1)
        }
        .padding(.horizontal, Spacing.s)
        .padding(.top, Spacing.xs)
        .padding(.bottom, Spacing.hairline)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityAddTraits(.isHeader)
    }
}

private struct SettingChipPreview: View {
    @State private var mode = ComposerSample.modes[0].id

    var body: some View {
        SettingChip(ComposerSample.modes, selection: $mode)
    }
}

#Preview("Light") { SettingChipPreview().previewSurface(.light) }

#Preview("Dark") { SettingChipPreview().previewSurface(.dark) }
