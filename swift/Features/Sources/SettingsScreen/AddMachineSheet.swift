import DesignSystem
import FeatureCore
import Kit
import SwiftUI

/// AddMachineSheet adds a machine from the code `hubloo pair` shows on it: the person pastes it, and
/// the sheet closes once the machine is paired and added, or says why it was not.
struct AddMachineSheet: View {
    let access: MachineAccess
    @State private var model: AddMachineModel
    @Environment(SettingsModel.self) private var settings
    @Environment(\.dismiss) private var dismiss
    @Environment(\.theme) private var theme

    /// AddMachineSheet pairs through access, from what model holds.
    init(access: MachineAccess, model: AddMachineModel = AddMachineModel()) {
        self.access = access
        _model = State(initialValue: model)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.l) {
            VStack(alignment: .leading, spacing: Spacing.xs) {
                Text("Add a Machine", bundle: #bundle)
                    .textStyle(.heading)
                    .accessibilityAddTraits(.isHeader)
                Text("Paste the code that `hubloo pair` shows on the machine.", bundle: #bundle)
                    .textStyle(.text, tone: .secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            // The shape of a code, the same in every language.
            // swiftlint:disable:next design_system_text
            InputField("hubloo1:…", text: $model.code, style: .onCard, mono: true)
                .onSubmit(add)
                .disabled(model.isPairing)
            if let failure = model.failure {
                FailureLine(markdown: failure.message, lineLimit: nil)
            }
            HStack(spacing: Spacing.s) {
                Spacer(minLength: 0)
                // A pairing under way ends in the settings: the sheet waits for it.
                ActionButton(
                    String(localized: "Cancel", bundle: #bundle), style: .secondary, isDisabled: model.isPairing
                ) { dismiss() }
                .keyboardShortcut(.cancelAction)
                ActionButton(
                    String(localized: "Add", bundle: #bundle), style: .prominent, isRunning: model.isPairing,
                    isDisabled: !model.canAdd, action: add
                )
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(Spacing.l)
        .frame(width: Size.editorWidth, alignment: .leading)
        .background(theme.surface)
        .interactiveDismissDisabled(model.isPairing)
    }

    private func add() {
        Task {
            if await model.add(with: access, to: settings) { dismiss() }
        }
    }
}

#Preview("Light") {
    AddMachineSheet(
        access: MachineAccess(
            pair: { _, _ in throw CancellationError() }, changeKey: { _ in .done }, isChangingKey: { false })
    )
    .previewEnvironment(.light)
}

#Preview("Dark") {
    AddMachineSheet(
        access: MachineAccess(
            pair: { _, _ in throw CancellationError() }, changeKey: { _ in .done }, isChangingKey: { false })
    )
    .previewEnvironment(.dark)
}
