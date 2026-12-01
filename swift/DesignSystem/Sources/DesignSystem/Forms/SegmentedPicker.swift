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

/// OptionMenuButton is the popup of a settings row, "Auto ⌄": the label of the selected option on a
/// field of card color, opening a menu of labels with a checkmark on the active one. Its options
/// read as those of a setting chip: headings come from their sections and groups.
public struct OptionMenuButton<Value: Hashable & Sendable>: View {
    let options: [MenuOption<Value>]
    @Binding var selection: Value
    @State private var isPresented = false

    /// OptionMenuButton picks among options, bound to the selected value, and shows the label of
    /// the selected option.
    public init(_ options: [MenuOption<Value>], selection: Binding<Value>) {
        self.options = options
        _selection = selection
    }

    public var body: some View {
        let selectedTitle = options.first { $0.id == selection }?.title
        Button {
            isPresented.toggle()
        } label: {
            FieldFace(text: selectedTitle ?? "", isGrey: false)
        }
        .buttonStyle(.plain)
        .accessibilityValue(selectedTitle ?? "")
        .popover(isPresented: $isPresented, arrowEdge: .bottom) {
            OptionMenu(options: options, selection: selection) { value in
                selection = value
                isPresented = false
            }
        }
    }
}

/// FieldFace is the face of a popup of a settings row: its text and a chevron on a field of card
/// color, the text in grey for a placeholder or a value that may no longer hold.
struct FieldFace: View {
    let text: String
    let isGrey: Bool
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(spacing: Spacing.xs) {
            Text(text)
                .textStyle(.heading, tone: isGrey ? .secondary : .primary, weight: .regular)
                .lineLimit(1)
            Image(.chevronDown)
                .iconSize(.small)
                .foregroundStyle(theme.textSecondary)
                .accessibilityHidden(true)
        }
        .padding(.vertical, Spacing.xxs)
        .padding(.horizontal, Spacing.sm)
        .background(theme.surface, in: .rect(cornerRadius: Radius.tight))
        .contentShape(.rect)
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
