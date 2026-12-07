import DesignSystem
import FeatureCore
import Kit
import SwiftUI

/// ToolJoin is the tool of a machine the user joins: what the Join sheet opens on.
struct ToolJoin: Identifiable, Equatable {
    /// machineID is the machine the tool runs on.
    let machineID: String
    /// machineName is the name of the machine, as the settings show it.
    let machineName: String
    /// tool is the row of the tool.
    let tool: ToolRow

    var id: String { "\(machineID)/\(tool.id)" }

    /// prompt says where the user gets the pairing code of the tool, in Markdown: a command between
    /// backquotes.
    var prompt: String {
        switch tool.id {
        case "remember":
            String(localized: "Paste the code that `remember pair` prints on your server.", bundle: #bundle)
        default:
            String(localized: "Paste the pairing code its server printed.", bundle: #bundle)
        }
    }

    /// codePrefix is how the pairing codes of the tool start, followed by base64url; nil for a tool
    /// whose codes the app does not know.
    var codePrefix: String? {
        tool.id == "remember" ? "remember1:" : nil
    }

    /// placeholder is the start of a pairing code of the tool, the same in every language; empty for
    /// a tool whose codes the app does not know.
    var placeholder: String {
        codePrefix.map { "\($0)…" } ?? ""
    }

    /// doctor is the command that tells what is wrong with the tool on a machine; nil for a tool the
    /// app knows none of.
    var doctor: String? {
        tool.id == "remember" ? "remember doctor" : nil
    }
}

/// JoinToolSheet joins the user to the server of a tool of a machine, such as Remember, with the
/// pairing code its server printed: the user pastes it, and the sheet closes once the service of the
/// machine joined, the row of the tool then showing the account, or says why it did not.
struct JoinToolSheet: View {
    let join: ToolJoin
    let commands: any ToolCommands
    let pins: any PinnedKeys
    @State private var model: JoinToolModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.theme) private var theme

    /// JoinToolSheet joins join through commands, the code sealed for the key pins says its machine
    /// holds.
    init(join: ToolJoin, commands: any ToolCommands, pins: any PinnedKeys) {
        self.join = join
        self.commands = commands
        self.pins = pins
        _model = State(
            initialValue: JoinToolModel(tool: join.tool.id, machineID: join.machineID, codePrefix: join.codePrefix))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.l) {
            VStack(alignment: .leading, spacing: Spacing.xs) {
                Text("Join \(join.tool.title) on \(join.machineName)", bundle: #bundle)
                    .textStyle(.heading)
                    .accessibilityAddTraits(.isHeader)
                // The command it names is set in the font of code.
                Text(InlineMarkdown.parse(join.prompt))
                    .textStyle(.text, tone: .secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            InputField(join.placeholder, text: $model.text, style: .onCard, mono: true)
                .onSubmit(submit)
                .disabled(model.isJoining)
            if let failure = model.failure {
                FailureLine(markdown: failure.message(doctor: join.doctor), lineLimit: nil)
            }
            HStack(spacing: Spacing.s) {
                Spacer(minLength: 0)
                // A join under way ends on the machine: the sheet waits for it.
                ActionButton(
                    String(localized: "Cancel", bundle: #bundle), style: .secondary, isDisabled: model.isJoining
                ) { dismiss() }
                .keyboardShortcut(.cancelAction)
                ActionButton(
                    String(localized: "Join", bundle: #bundle), style: .prominent, isRunning: model.isJoining,
                    isDisabled: !model.canJoin, action: submit
                )
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(Spacing.l)
        .frame(width: Size.editorWidth, alignment: .leading)
        .background(theme.surface)
        .interactiveDismissDisabled(model.isJoining)
    }

    private func submit() {
        Task {
            if await model.join(through: commands, pins: pins) { dismiss() }
        }
    }
}

/// PreviewToolCommands joins nothing, for the previews.
private final class PreviewToolCommands: ToolCommands {
    func joinTool(_ name: String, on machineID: String, code: String, pinnedKeyID: String?) async throws
        -> Hubloo_V1_Tool
    {
        throw CancellationError()
    }

    func loadTools(of machineID: String) async throws {}

    func tools(of machineID: String) -> [Hubloo_V1_Tool]? { nil }
}

// The previews show their samples as they are.
// swiftlint:disable design_system_text
private let previewJoin = ToolJoin(
    machineID: "mch_turing", machineName: "Turing",
    tool: ToolRow(
        id: "remember", title: "Remember", version: "v0.4.0", advice: ToolRow.advice(for: ToolRow.notJoined),
        canJoin: true))

#Preview("Light") {
    JoinToolSheet(join: previewJoin, commands: PreviewToolCommands(), pins: NoPinnedKeys()).previewEnvironment(.light)
}

#Preview("Dark") {
    JoinToolSheet(join: previewJoin, commands: PreviewToolCommands(), pins: NoPinnedKeys()).previewEnvironment(.dark)
}
// swiftlint:enable design_system_text
