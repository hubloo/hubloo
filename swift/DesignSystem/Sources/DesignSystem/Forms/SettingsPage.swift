import SwiftUI

/// SettingsNavItem is an entry of the list of the settings sections: a grey symbol and a name, on
/// a light fill when it is the section shown, a fainter one under the pointer.
public struct SettingsNavItem: View {
    let title: String
    let symbol: Symbol
    let isSelected: Bool
    let action: () -> Void
    @State private var isHovered = false
    @Environment(\.theme) private var theme

    /// SettingsNavItem opens its section with action.
    public init(_ title: String, symbol: Symbol, isSelected: Bool, action: @escaping () -> Void) {
        self.title = title
        self.symbol = symbol
        self.isSelected = isSelected
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            HStack(spacing: Spacing.s) {
                Image(symbol)
                    .iconSize(.medium)
                    .foregroundStyle(theme.textSecondary)
                    .frame(width: IconSize.large.points)
                Text(title)
                    .textStyle(.heading, tone: .primary, weight: isSelected ? .medium : .regular)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.vertical, Spacing.xs)
            .padding(.horizontal, Spacing.sm)
            .background(fill, in: .rect(cornerRadius: Radius.small))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .tracksHover($isHovered)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var fill: Color {
        if isSelected { return theme.fill }
        return isHovered ? theme.hoverFill : .clear
    }
}

/// SettingsPage is the card of a settings section: its title, a grey line saying what it applies
/// to, then its groups.
public struct SettingsPage<Content: View>: View {
    let title: String
    let subtitle: String?
    let symbol: Symbol?
    let content: Content
    @Environment(\.theme) private var theme

    /// SettingsPage shows content under title, and under subtitle after its symbol when one is given.
    public init(_ title: String, subtitle: String? = nil, symbol: Symbol? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.subtitle = subtitle
        self.symbol = symbol
        self.content = content()
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text(title)
                    .textStyle(.title)
                    .padding(.bottom, Spacing.xxs)
                if let subtitle {
                    HStack(spacing: Spacing.xs) {
                        if let symbol {
                            Image(symbol)
                                .iconSize(.small)
                                .foregroundStyle(theme.textSecondary)
                        }
                        Text(subtitle).textStyle(.subtitle)
                    }
                }
                VStack(alignment: .leading, spacing: Spacing.l) {
                    content
                }
                .padding(.top, Spacing.l)
            }
            .padding(.vertical, Spacing.xl)
            .padding(.horizontal, Spacing.xl)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollIndicators(.never)
        .surface(.card)
    }
}

// The previews show their samples as they are.
// swiftlint:disable design_system_text
private struct SettingsPagePreview: View {
    @State private var section = 1
    @State private var memory = true

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: Spacing.xxxs) {
                SettingsNavItem("Profile", symbol: .person, isSelected: section == 0) { section = 0 }
                SettingsNavItem("Claude", symbol: .terminal, isSelected: section == 1) { section = 1 }
                Spacer()
            }
            .padding(Spacing.sm)
            .frame(width: Size.settingsList)
            SettingsPage("Claude", subtitle: "Synced", symbol: .cloud) {
                SettingsGroup("Claude Code settings") {
                    SettingsRow("Auto memory") { SettingsToggle("Auto memory", isOn: $memory) }
                }
            }
            .padding(Spacing.s)
        }
        .frame(width: Size.settingsWidth, height: Size.settingsHeight)
    }
}

#Preview("Light", traits: .fixedLayout(width: Size.settingsWidth, height: Size.settingsHeight)) {
    SettingsPagePreview().preferredColorScheme(.light)
}

#Preview("Dark", traits: .fixedLayout(width: Size.settingsWidth, height: Size.settingsHeight)) {
    SettingsPagePreview().preferredColorScheme(.dark)
}
// swiftlint:enable design_system_text
