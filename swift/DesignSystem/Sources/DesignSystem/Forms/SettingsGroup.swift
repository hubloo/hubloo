import SwiftUI

/// SettingsGroup is a grey group of settings rows inside the card of a settings page, the rows
/// split by thin lines, under an optional small title.
public struct SettingsGroup<Content: View>: View {
    let title: String?
    let content: Content
    @Environment(\.theme) private var theme

    /// SettingsGroup lays out the rows of content, under title when one is given.
    public init(_ title: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: Spacing.xs) {
            if let title {
                Text(title)
                    .textStyle(.subtitle, tone: .secondary, weight: .semibold)
                    .padding(.horizontal, Spacing.xxxs)
                    .accessibilityAddTraits(.isHeader)
            }
            VStack(alignment: .leading, spacing: 0) {
                Group(subviews: content) { rows in
                    ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                        if index > 0 {
                            Rectangle()
                                .fill(theme.separator)
                                .frame(height: Spacing.hairline)
                        }
                        row
                    }
                }
            }
            .padding(.horizontal, Spacing.m)
            .padding(.vertical, Spacing.xxxs)
            .background(theme.surfaceSecondary, in: .rect(cornerRadius: Radius.well))
        }
    }
}

/// SettingsRow is a row of a settings group: its label on the left, its control on the right.
public struct SettingsRow<Label: View, Control: View>: View {
    let label: Label
    let control: Control

    /// SettingsRow labels control with a view, for a label set in the monospaced style.
    public init(@ViewBuilder label: () -> Label, @ViewBuilder control: () -> Control) {
        self.label = label()
        self.control = control()
    }

    public var body: some View {
        HStack(spacing: Spacing.m) {
            label
                .frame(maxWidth: .infinity, alignment: .leading)
            control
        }
        .frame(minHeight: Size.settingsRow)
    }
}

extension SettingsRow where Label == SettingsRowTitle {
    /// SettingsRow labels control with a title.
    public init(_ title: String, @ViewBuilder control: () -> Control) {
        self.init(label: { SettingsRowTitle(title) }, control: control)
    }
}

/// SettingsRowTitle is the label of a settings row.
public struct SettingsRowTitle: View {
    let title: String
    let mono: Bool

    /// SettingsRowTitle writes title, in the monospaced style for a name of code.
    public init(_ title: String, mono: Bool = false) {
        self.title = title
        self.mono = mono
    }

    public var body: some View {
        Text(title)
            .textStyle(mono ? .mono : .heading, tone: .primary, weight: mono ? nil : .regular)
            .lineLimit(1)
            .truncationMode(.middle)
    }
}

/// SettingsToggle is the switch of a settings row, green when on.
public struct SettingsToggle: View {
    let title: String
    @Binding var isOn: Bool
    @Environment(\.theme) private var theme

    /// SettingsToggle switches isOn; title is its accessibility label, the row shows it.
    public init(_ title: String, isOn: Binding<Bool>) {
        self.title = title
        _isOn = isOn
    }

    public var body: some View {
        Toggle(title, isOn: $isOn)
            .toggleStyle(.switch)
            .labelsHidden()
            .controlSize(Zoom.current.controlSize)
            .tint(theme.success)
    }
}

/// AddRowButton is the grey "+ Ajouter…" line at the end of a group of rows.
public struct AddRowButton: View {
    let title: String
    let action: () -> Void
    @State private var isHovered = false
    @Environment(\.theme) private var theme

    /// AddRowButton runs action under the given title.
    public init(_ title: String, action: @escaping () -> Void) {
        self.title = title
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            HStack(spacing: Spacing.xs) {
                Image(.plus)
                    .iconSize(.small)
                Text(title)
                    .textStyle(.subtitle, tone: isHovered ? .primary : .secondary)
                Spacer(minLength: 0)
            }
            .foregroundStyle(isHovered ? theme.textPrimary : theme.textSecondary)
            .frame(minHeight: Size.addRow)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
    }
}

/// KeyCap writes a keyboard shortcut, "⌘N" or "Échap Échap", on a small card.
public struct KeyCap: View {
    let keys: String
    let spoken: String?
    @Environment(\.theme) private var theme

    /// KeyCap shows keys; spoken says them in words for VoiceOver, which reads the symbols poorly.
    public init(_ keys: String, spoken: String? = nil) {
        self.keys = keys
        self.spoken = spoken
    }

    public var body: some View {
        Text(keys)
            .textStyle(.mono)
            .padding(.vertical, Spacing.inset)
            .padding(.horizontal, Spacing.s)
            .background(theme.surface, in: .rect(cornerRadius: Radius.tight))
            .accessibilityLabel(spoken ?? keys)
    }
}

// The previews show their samples as they are.
// swiftlint:disable design_system_text
private struct SettingsGroupPreview: View {
    @State private var memory = true
    @State private var sound = false

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.l) {
            SettingsGroup("Claude Code settings") {
                SettingsRow("Auto memory") { SettingsToggle("Auto memory", isOn: $memory) }
                SettingsRow("Sound at the end of a session") { SettingsToggle("Sound", isOn: $sound) }
                SettingsRow("Other settings (settings.json)") { SecondaryButton("Edit…") {} }
            }
            SettingsGroup("Environment variables") {
                SettingsRow {
                    SettingsRowTitle("CLAUDE_CODE_NO_FLICKER", mono: true)
                } control: {
                    Text(verbatim: "1").textStyle(.mono)
                }
                AddRowButton("Add a variable") {}
            }
            SettingsGroup("Sessions") {
                SettingsRow("New session") { KeyCap("⌘N") }
            }
        }
    }
}

#Preview("Light") { SettingsGroupPreview().previewSurface(.light, width: Size.chat) }

#Preview("Dark") { SettingsGroupPreview().previewSurface(.dark, width: Size.chat) }
// swiftlint:enable design_system_text
