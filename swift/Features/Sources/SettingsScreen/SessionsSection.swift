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
    /// The model and the effort the machines run a session that names none with, once one told.
    @State private var defaults: ModelDefaults?
    /// Whether defaults are those the machines told last.
    @State private var defaultsAreCurrent = true

    var body: some View {
        SettingsGroup(String(localized: "New sessions", bundle: #bundle)) {
            SettingsRow(String(localized: "Model", bundle: #bundle)) {
                OptionMenuButton(
                    SettingChoices.modelOptions(
                        keeping: settings.settings.sessions.model, served: served, defaults: defaults),
                    selection: settings.binding(\.sessions.model),
                    label: ShownSettings.modelLabel(
                        named: settings.settings.sessions.model, defaults: defaults, current: defaultsAreCurrent,
                        in: served),
                    placeholder: String(localized: "Model", bundle: #bundle),
                    onOpen: { Task { await loadModels() } }
                )
                // The session that answers changes with the sessions: the menu asks it again then.
                .task(id: store.latestSessionID(on: nil)) {
                    await loadModels()
                }
            }
            SettingsRow(String(localized: "Effort", bundle: #bundle)) {
                OptionMenuButton(
                    SettingChoices.effortOptions(
                        current: settings.settings.sessions.effort?.rawValue ?? "",
                        model: settings.settings.sessions.model, served: served,
                        machine: ShownSettings.machineEffort(
                            model: settings.settings.sessions.model,
                            effort: settings.settings.sessions.effort?.rawValue ?? "", defaults: defaults, running: nil)
                    ),
                    selection: Self.effortID(settings.binding(\.sessions.effort)),
                    label: ShownSettings.effortLabel(
                        named: settings.settings.sessions.effort?.rawValue ?? "",
                        model: settings.settings.sessions.model, defaults: defaults, current: defaultsAreCurrent),
                    placeholder: String(localized: "Effort", bundle: #bundle))
            }
            SettingsRow(String(localized: "Mode", bundle: #bundle)) {
                OptionMenuButton(
                    SettingChoices.modeOptions,
                    selection: Self.modeID(settings.binding(\.sessions.permissionMode)))
            }
        }
        SettingsGroup(String(localized: "Behavior", bundle: #bundle)) {
            SettingsRow(String(localized: "Archive when the PR is merged", bundle: #bundle)) {
                SettingsToggle(
                    String(localized: "Archive when the PR is merged", bundle: #bundle),
                    isOn: settings.binding(\.sessions.archiveOnMerge))
            }
            SettingsRow(String(localized: "Notify when Claude is waiting for your reply", bundle: #bundle)) {
                SettingsToggle(
                    String(localized: "Notification", bundle: #bundle),
                    isOn: settings.binding(\.sessions.notifyWhenWaiting))
            }
            SettingsRow(String(localized: "Sound at the end of a session", bundle: #bundle)) {
                SettingsToggle(
                    String(localized: "Sound", bundle: #bundle), isOn: settings.binding(\.sessions.soundAtEnd))
            }
        }
    }

    /// loadModels asks the machines for their models; the list of the app stays while none answers.
    /// A setting that names no model or no effort stays so, the settings of the machines deciding:
    /// the menus show what they resolve to.
    private func loadModels() async {
        defaults = MachineModels.defaults(on: nil, from: store) ?? defaults
        let models = await MachineModels.load(on: nil, from: store)
        if !models.isEmpty { served = models }
        defaults = MachineModels.defaults(on: nil, from: store) ?? defaults
        defaultsAreCurrent = MachineModels.defaultsAreCurrent(on: nil, from: store)
    }

    /// effortID reads an effort as the id of its option.
    static func effortID(_ effort: Binding<Kit.Effort?>) -> Binding<String> {
        Binding(
            get: { effort.wrappedValue?.rawValue ?? "" },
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
