import DesignSystem
import FeatureCore
import Kit
import SwiftUI

/// SettingsSectionID is a section of the settings, in the order of their list.
public enum SettingsSectionID: String, CaseIterable, Sendable, Identifiable {
    case profile, claude, sessions, integrations, machines, appearance, shortcuts

    public var id: String { rawValue }

    /// title is the name of the section.
    public var title: String {
        switch self {
        case .profile: String(localized: "Profile", bundle: #bundle)
        case .claude: "Claude"
        case .sessions: String(localized: "Sessions", bundle: #bundle)
        case .integrations: String(localized: "Integrations", bundle: #bundle)
        case .machines: String(localized: "Machines", bundle: #bundle)
        case .appearance: String(localized: "Appearance", bundle: #bundle)
        case .shortcuts: String(localized: "Shortcuts", bundle: #bundle)
        }
    }

    /// symbol is the symbol of the section in the list.
    public var symbol: Symbol {
        switch self {
        case .profile: .person
        case .claude: .terminal
        case .sessions: .sessions
        case .integrations: .plug
        case .machines: .laptop
        case .appearance: .appearance
        case .shortcuts: .keyboard
        }
    }

    /// subtitle says what the section applies to.
    public var subtitle: String {
        switch self {
        case .profile, .appearance, .integrations: String(localized: "Synced", bundle: #bundle)
        case .claude: String(localized: "Synced · applies to every session, on every machine", bundle: #bundle)
        case .sessions: String(localized: "What every new session starts with", bundle: #bundle)
        case .machines: String(localized: "The machines your sessions can run on", bundle: #bundle)
        case .shortcuts: String(localized: "The shortcuts of the terminal, and those of the app", bundle: #bundle)
        }
    }

    /// isSynced tells whether the section is synced through iCloud, which its subtitle marks with a
    /// cloud.
    public var isSynced: Bool { self != .shortcuts }
}

/// SettingsView is the window of the settings: the list of the sections on the left, the card of the
/// section shown on the right. Both sit below the line of the traffic lights, which the window keeps
/// as its safe area, so the card has the same margin on its four sides. Every change goes through
/// the settings model, which saves and syncs it.
public struct SettingsView: View {
    let secrets: any SecretStore
    let gitHubLogin: GitHubLogin?
    let machineAccess: MachineAccess?
    @State private var section = SettingsSectionID.profile
    @Environment(\.theme) private var theme

    /// SettingsView keeps the API key in secrets, connects GitHub through gitHubLogin when the app
    /// can, and adds machines and changes the key on them through machineAccess when given.
    public init(secrets: any SecretStore, gitHubLogin: GitHubLogin?, machineAccess: MachineAccess? = nil) {
        self.secrets = secrets
        self.gitHubLogin = gitHubLogin
        self.machineAccess = machineAccess
    }

    public var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: Spacing.xxxs) {
                ForEach(SettingsSectionID.allCases) { item in
                    SettingsNavItem(item.title, symbol: item.symbol, isSelected: item == section) {
                        section = item
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.top, Spacing.l)
            .padding(.horizontal, Spacing.sm)
            .frame(width: Size.settingsList)
            SettingsPage(
                section.title, subtitle: section.subtitle, symbol: section.isSynced ? .cloud : nil
            ) {
                content
            }
            .padding([.top, .bottom, .trailing], Spacing.s)
        }
        .frame(minWidth: Size.settingsWidth, minHeight: Size.settingsHeight)
        .background(theme.background, ignoresSafeAreaEdges: .all)
        .toolbar(removing: .title)
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
    }

    @ViewBuilder private var content: some View {
        switch section {
        case .profile: ProfileSection()
        case .claude: ClaudeSection(secrets: secrets)
        case .sessions: SessionsSection()
        case .integrations: IntegrationsSection(connector: gitHubLogin.map(GitHubLoginConnector.init))
        case .machines: MachinesSection(access: machineAccess)
        case .appearance: AppearanceSection()
        case .shortcuts: ShortcutsSection()
        }
    }
}

#Preview("Light", traits: .fixedLayout(width: Size.settingsWidth, height: Size.settingsHeight)) {
    SettingsView(secrets: InMemorySecretStore(), gitHubLogin: nil).previewEnvironment(.light)
}

#Preview("Dark", traits: .fixedLayout(width: Size.settingsWidth, height: Size.settingsHeight)) {
    SettingsView(secrets: InMemorySecretStore(), gitHubLogin: nil).previewEnvironment(.dark)
}
