import DesignSystem
import FeatureCore
import Kit
import SwiftUI

#if os(macOS)
    import AppKit
#else
    import UIKit
#endif

/// IntegrationsSection connects the outside services: GitHub.
struct IntegrationsSection: View {
    @State private var model: GitHubConnectionModel?
    @State private var task: Task<Void, Never>?
    @Environment(SettingsModel.self) private var settings
    @Environment(\.openURL) private var openURL
    @Environment(\.theme) private var theme

    init(connector: (any GitHubConnector)?) {
        _model = State(initialValue: connector.map(GitHubConnectionModel.init))
    }

    var body: some View {
        SettingsGroup {
            SettingsRow("GitHub") {
                HStack(spacing: Spacing.s) {
                    if model?.phase == .failed {
                        Image(.alert)
                            .iconSize(.small)
                            .foregroundStyle(theme.danger)
                            .accessibilityLabel("Échec")
                    }
                    control
                }
            }
            if case .waiting(let code) = model?.phase {
                SettingsRow("Code à saisir sur GitHub") {
                    HStack(spacing: Spacing.xs) {
                        KeyCap(code.userCode)
                        PlainIconButton(.copy, help: "Copier", size: .small) {
                            copy(code.userCode)
                        }
                        StatusIcon(.working)
                    }
                }
                .onAppear { openURL(code.verificationURI) }
            }
        }
        .onDisappear { task?.cancel() }
    }

    @ViewBuilder private var control: some View {
        if let login = settings.settings.integrations.gitHubLogin {
            Text(login).textStyle(.mono)
            if let model {
                SecondaryButton("Déconnecter") {
                    task = Task { await model.disconnect(in: settings) }
                }
            }
        } else if let model {
            switch model.phase {
            case .starting, .waiting:
                SecondaryButton("Annuler") { task?.cancel() }
            case .idle, .failed:
                SecondaryButton("Connecter") {
                    task = Task { await model.connect(in: settings) }
                }
            }
        }
    }

    private func copy(_ text: String) {
        #if os(macOS)
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        #else
            UIPasteboard.general.string = text
        #endif
    }
}

#Preview("Light") {
    VStack(alignment: .leading) { IntegrationsSection(connector: nil) }.padding(Spacing.l).previewEnvironment(.light)
}

#Preview("Dark") {
    VStack(alignment: .leading) { IntegrationsSection(connector: nil) }.padding(Spacing.l).previewEnvironment(.dark)
}
