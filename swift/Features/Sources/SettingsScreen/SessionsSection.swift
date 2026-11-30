import DesignSystem
import FeatureCore
import Kit
import SwiftUI

/// SessionsSection edits the values every new session starts with.
struct SessionsSection: View {
    @Environment(SettingsModel.self) private var settings
    @Environment(Store.self) private var store
    /// The models the machines serve, once one answered; the list of the app until then.
    @State private var served: [ModelChoice] = []

    var body: some View {
        SettingsGroup("Par défaut") {
            SettingsRow("Modèle") {
                OptionMenuButton(
                    SettingChoices.modelOptions(keeping: settings.settings.sessions.model, served: served),
                    selection: settings.binding(\.sessions.model)
                )
                .task { served = await MachineModels.load(on: nil, from: store) }
            }
            SettingsRow("Effort") {
                OptionMenuButton(
                    SettingChoices.effortOptions,
                    selection: Self.effortID(settings.binding(\.sessions.effort)))
            }
            SettingsRow("Mode") {
                OptionMenuButton(
                    SettingChoices.modeOptions,
                    selection: Self.modeID(settings.binding(\.sessions.permissionMode)))
            }
        }
        SettingsGroup("Comportement") {
            SettingsRow("Archiver quand la PR est mergée") {
                SettingsToggle("Archiver quand la PR est mergée", isOn: settings.binding(\.sessions.archiveOnMerge))
            }
            SettingsRow("Notification quand Claude attend ta réponse") {
                SettingsToggle("Notification", isOn: settings.binding(\.sessions.notifyWhenWaiting))
            }
            SettingsRow("Son à la fin d'une session") {
                SettingsToggle("Son", isOn: settings.binding(\.sessions.soundAtEnd))
            }
        }
    }

    /// effortID reads an effort as the id of its option, the default of the machine being "".
    static func effortID(_ effort: Binding<Kit.Effort?>) -> Binding<String> {
        Binding(
            get: { effort.wrappedValue?.rawValue ?? SettingChoices.machineDefault },
            set: { effort.wrappedValue = Kit.Effort(rawValue: $0) })
    }

    /// modeID reads a permission mode as the id of its option.
    static func modeID(_ mode: Binding<Kit.PermissionMode>) -> Binding<String> {
        Binding(
            get: { mode.wrappedValue.rawValue },
            set: { id in Kit.PermissionMode(rawValue: id).map { mode.wrappedValue = $0 } })
    }
}

#Preview("Light") { VStack(alignment: .leading) { SessionsSection() }.padding(Spacing.l).previewEnvironment(.light) }

#Preview("Dark") { VStack(alignment: .leading) { SessionsSection() }.padding(Spacing.l).previewEnvironment(.dark) }
