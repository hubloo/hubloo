import DesignSystem
import FeatureCore
import Kit
import SwiftUI

/// ClaudeSection edits what every session receives of Claude: the connection, the environment and
/// the settings of Claude Code.
struct ClaudeSection: View {
    @State private var model: ClaudeSecretsModel
    @State private var isEditingJSON = false
    @Environment(SettingsModel.self) private var settings
    @Environment(\.theme) private var theme

    init(secrets: any SecretStore) {
        _model = State(initialValue: ClaudeSecretsModel(secrets: secrets))
    }

    var body: some View {
        SettingsGroup(String(localized: "Connection", bundle: #bundle)) {
            SettingsRow(String(localized: "API key", bundle: #bundle)) {
                HStack(spacing: Spacing.s) {
                    if model.failed {
                        Image(.alert)
                            .iconSize(.small)
                            .foregroundStyle(theme.danger)
                            .accessibilityLabel(LocalizedStringResource("Failed", bundle: #bundle))
                    }
                    // The shape of a key, the same in every language.
                    // swiftlint:disable:next design_system_text
                    InputField("sk-ant-…", text: $model.apiKey, mono: true, isSecret: true)
                        .onSubmit { Task { await model.saveAPIKey() } }
                        .frame(width: Size.field)
                }
            }
            SettingsRow(String(localized: "Base URL", bundle: #bundle)) {
                InputField(
                    String(localized: "default", bundle: #bundle), text: settings.binding(\.claude.baseURL), mono: true
                )
                .frame(width: Size.field)
            }
        }
        .task { await model.load(names: settings.settings.claude.environmentNames) }
        .onDisappear {
            Task {
                await model.saveAPIKey()
                await model.saveEnvironment(in: settings)
            }
        }
        SettingsGroup(String(localized: "Environment variables", bundle: #bundle)) {
            ForEach($model.variables) { $variable in
                SettingsRow {
                    InputField(String(localized: "NAME", bundle: #bundle), text: $variable.name, mono: true)
                        .onSubmit(saveEnvironment)
                } control: {
                    HStack(spacing: Spacing.xs) {
                        InputField(
                            String(localized: "value", bundle: #bundle), text: $variable.value, mono: true,
                            isSecret: true
                        )
                        .onSubmit(saveEnvironment)
                        .frame(width: Size.shortField)
                        PlainIconButton(.remove, help: String(localized: "Remove", bundle: #bundle), size: .small) {
                            model.removeVariable(variable.id)
                            saveEnvironment()
                        }
                    }
                }
            }
            AddRowButton(String(localized: "Add a Variable", bundle: #bundle)) { model.addVariable() }
        }
        SettingsGroup(String(localized: "Claude Code settings", bundle: #bundle)) {
            SettingsRow {
                VStack(alignment: .leading, spacing: Spacing.xxxs) {
                    SettingsRowTitle(String(localized: "Auto memory", bundle: #bundle))
                    // Hubloo turns the memory of Claude Code off in the sessions it plugs Remember into.
                    Text(
                        "On the machines where Remember is plugged in, Remember keeps the memory instead.",
                        bundle: #bundle
                    )
                    .textStyle(.subtitle)
                    .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.vertical, Spacing.xs)
            } control: {
                SettingsToggle(
                    String(localized: "Auto memory", bundle: #bundle), isOn: settings.binding(\.claude.code.autoMemory))
            }
            SettingsRow(String(localized: "Other settings (settings.json)", bundle: #bundle)) {
                SecondaryButton(String(localized: "Edit…", bundle: #bundle)) { isEditingJSON = true }
            }
        }
        .sheet(isPresented: $isEditingJSON) {
            SettingsJSONEditor(text: model.settingsJSON) { text in
                await model.saveSettingsJSON(text)
            }
        }
    }

    private func saveEnvironment() {
        Task { await model.saveEnvironment(in: settings) }
    }
}

/// SettingsJSONEditor edits the settings.json of Claude Code in a sheet, and saves it only when it is
/// a JSON object or empty.
struct SettingsJSONEditor: View {
    @State private var draft: String
    @State private var failed = false
    let onSave: (String) async -> Bool
    @Environment(\.dismiss) private var dismiss
    @Environment(\.theme) private var theme

    init(text: String, onSave: @escaping (String) async -> Bool) {
        _draft = State(initialValue: text)
        self.onSave = onSave
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.m) {
            Text(verbatim: "settings.json").textStyle(.heading)
            TextEditor(text: $draft)
                .textStyle(.mono)
                .scrollContentBackground(.hidden)
                .padding(Spacing.s)
                .background(theme.surfaceSecondary, in: .rect(cornerRadius: Radius.small))
            HStack(spacing: Spacing.s) {
                if !isValid || failed {
                    Image(.alert)
                        .iconSize(.medium)
                        .foregroundStyle(theme.danger)
                        .accessibilityLabel(
                            isValid
                                ? LocalizedStringResource("Failed", bundle: #bundle)
                                : LocalizedStringResource("Invalid JSON", bundle: #bundle))
                }
                Spacer()
                SecondaryButton(String(localized: "Cancel", bundle: #bundle)) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                PrimaryButton(String(localized: "Save", bundle: #bundle), isEnabled: isValid) {
                    Task {
                        failed = !(await onSave(draft))
                        if !failed { dismiss() }
                    }
                }
            }
        }
        .padding(Spacing.l)
        .frame(width: Size.editorWidth, height: Size.editorHeight)
        .background(theme.surface)
    }

    private var isValid: Bool { SettingsJSON.isValid(draft) }
}

#Preview("Light") {
    VStack(alignment: .leading) { ClaudeSection(secrets: InMemorySecretStore()) }.padding(Spacing.l).previewEnvironment(
        .light)
}

#Preview("Dark") {
    VStack(alignment: .leading) { ClaudeSection(secrets: InMemorySecretStore()) }.padding(Spacing.l).previewEnvironment(
        .dark)
}

#Preview("Editor Light") {
    SettingsJSONEditor(text: "{\n  \"verbose\": true\n}") { _ in true }.previewEnvironment(.light)
}

#Preview("Editor Dark") {
    SettingsJSONEditor(text: "{\n  \"verbose\": true\n}") { _ in true }.previewEnvironment(.dark)
}
