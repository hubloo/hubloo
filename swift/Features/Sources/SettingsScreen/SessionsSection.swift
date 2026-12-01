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
                let selection = selection
                ModelPicker(
                    selection.content, title: String(localized: "Model", bundle: #bundle), style: .field,
                    onOpen: { Task { await loadModels() } },
                    onChoose: { choice in
                        let next = selection.applying(choice)
                        try? settings.update { Self.apply(next, to: &$0.sessions) }
                    }
                )
                // The session that answers changes with the sessions: the picker asks it again then.
                .task(id: store.latestSessionID(on: nil)) {
                    await loadModels()
                }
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
    /// the picker shows what they resolve to.
    private func loadModels() async {
        defaults = MachineModels.defaults(on: nil, from: store) ?? defaults
        let models = await MachineModels.load(on: nil, from: store)
        if !models.isEmpty { served = models }
        defaults = MachineModels.defaults(on: nil, from: store) ?? defaults
        defaultsAreCurrent = MachineModels.defaultsAreCurrent(on: nil, from: store)
    }

    /// apply writes what the model picker names into the defaults of new sessions: an empty model
    /// or effort leaves it to the machines.
    static func apply(_ setting: ModelSetting, to sessions: inout SessionDefaults) {
        sessions.model = setting.model
        sessions.effort = Kit.Effort(rawValue: setting.effort)
    }

    /// selection is what the model picker shows: the model and the effort new sessions name, else
    /// those the machines run a session that names none with.
    private var selection: ModelSelection {
        ModelSelection(
            setting: ModelSetting(
                model: settings.settings.sessions.model, effort: settings.settings.sessions.effort?.rawValue ?? ""),
            models: SettingChoices.models(served: served), defaults: defaults, defaultsAreCurrent: defaultsAreCurrent)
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
