import SwiftUI

/// SegmentedPicker picks one of a few short options inside a settings row: "Clair / Sombre / Auto",
/// "S / M / L". The selected segment is raised on a track of card color.
public struct SegmentedPicker<Value: Hashable & Sendable>: View {
    let title: String
    let options: [MenuOption<Value>]
    @Binding var selection: Value
    @Environment(\.theme) private var theme

    /// SegmentedPicker picks among options, bound to the selected value; title is its accessibility
    /// label.
    public init(_ title: String, options: [MenuOption<Value>], selection: Binding<Value>) {
        self.title = title
        self.options = options
        _selection = selection
    }

    public var body: some View {
        HStack(spacing: 0) {
            ForEach(options) { option in
                let isSelected = option.id == selection
                Button {
                    withAnimation(Motion.quick) { selection = option.id }
                } label: {
                    Text(option.title)
                        .textStyle(
                            .subtitle, tone: isSelected ? .primary : .secondary, weight: isSelected ? .medium : nil
                        )
                        .padding(.vertical, Spacing.inset)
                        .padding(.horizontal, Spacing.sm)
                        .background(
                            isSelected ? theme.surfaceSecondary : .clear, in: .rect(cornerRadius: Radius.tight)
                        )
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .padding(Spacing.xxxs)
        .background(theme.surface, in: .rect(cornerRadius: Radius.small))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
    }
}

/// OptionMenuButton is the popup of a settings row, "Opus 5.5 ⌄": the label of the selected option
/// on a field of card color, opening a menu of labels with a checkmark on the active one. Its
/// options read as those of a setting chip: headings come from their sections and groups.
public struct OptionMenuButton<Value: Hashable & Sendable>: View {
    let options: [MenuOption<Value>]
    @Binding var selection: Value
    let label: ChipLabel
    let placeholder: String
    let onOpen: (() -> Void)?
    @State private var isPresented = false
    @Environment(\.theme) private var theme

    /// OptionMenuButton picks among options, bound to the selected value, and shows its label, by
    /// default that of the selected option, placeholder in grey while it is not known. onOpen runs
    /// each time the menu opens, for an owner that fetches its options then.
    public init(
        _ options: [MenuOption<Value>], selection: Binding<Value>, label: ChipLabel = .selected,
        placeholder: String = "", onOpen: (() -> Void)? = nil
    ) {
        self.options = options
        _selection = selection
        self.label = label
        self.placeholder = placeholder
        self.onOpen = onOpen
    }

    /// The label of the selection, nil while it is not known.
    private var selectedTitle: String? {
        label.text(selected: options.first { $0.id == selection }?.title)
    }

    public var body: some View {
        Button {
            isPresented.toggle()
            if isPresented { onOpen?() }
        } label: {
            HStack(spacing: Spacing.xs) {
                Text(selectedTitle ?? placeholder)
                    .textStyle(
                        .heading, tone: selectedTitle == nil || label.isTentative ? .secondary : .primary,
                        weight: .regular
                    )
                    .lineLimit(1)
                Image(.chevronDown)
                    .iconSize(.small)
                    .foregroundStyle(theme.textSecondary)
            }
            .padding(.vertical, Spacing.xxs)
            .padding(.horizontal, Spacing.sm)
            .background(theme.surface, in: .rect(cornerRadius: Radius.tight))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityValue(selectedTitle ?? String(localized: "not known yet", bundle: #bundle))
        .popover(isPresented: $isPresented, arrowEdge: .bottom) {
            OptionMenu(options: options, selection: selection) { value in
                selection = value
                isPresented = false
            }
        }
    }
}

// The previews show their samples as they are.
// swiftlint:disable design_system_text
private struct SegmentedPickerPreview: View {
    @State private var theme = "auto"
    @State private var effort = "high"

    var body: some View {
        SettingsGroup {
            SettingsRow("Theme") {
                SegmentedPicker(
                    "Theme",
                    options: [
                        MenuOption("light", title: "Light"), MenuOption("dark", title: "Dark"),
                        MenuOption("auto", title: "Auto"),
                    ], selection: $theme)
            }
            SettingsRow("Effort") {
                OptionMenuButton(
                    [MenuOption("low", title: "Low"), MenuOption("high", title: "High")], selection: $effort)
            }
        }
    }
}

#Preview("Light") { SegmentedPickerPreview().previewSurface(.light, width: Size.chat) }

#Preview("Dark") { SegmentedPickerPreview().previewSurface(.dark, width: Size.chat) }
// swiftlint:enable design_system_text
