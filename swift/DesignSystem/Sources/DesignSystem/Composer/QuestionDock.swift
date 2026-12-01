import SwiftUI

/// A question of the agent, as the question dock draws it.
public struct DockQuestion: Identifiable, Hashable, Sendable {
    /// An option the agent proposes.
    public struct Option: Hashable, Sendable {
        /// The label, which the answer gives back.
        public let label: String
        /// What choosing it means, shown under the pointer.
        public let description: String

        public init(label: String, description: String = "") {
            self.label = label
            self.description = description
        }
    }

    /// The position of the question among those of the dock.
    public let id: Int
    /// A very short label of the question: "Bibliothèque".
    public let header: String
    /// The question, in full.
    public let question: String
    public let options: [Option]
    /// Whether several options may be chosen.
    public let isMultiSelect: Bool

    public init(id: Int, header: String, question: String, options: [Option], isMultiSelect: Bool) {
        self.id = id
        self.header = header
        self.question = question
        self.options = options
        self.isMultiSelect = isMultiSelect
    }
}

/// What replaces the composer when the agent asks questions: each question with its options as
/// chips, one or several chosen, and a field for an answer in the user's own words; then the answers
/// of the dock, and the icon of a failure when the last answer did not go through. The owner keeps
/// what is chosen and written.
public struct QuestionDock: View {
    let questions: [DockQuestion]
    @Binding var choices: [Int: Set<Int>]
    @Binding var texts: [Int: String]
    let isFailed: Bool
    let actions: [DockAction]

    /// The dock of the given questions, bound to the positions of the options chosen and the text
    /// written per question id; isFailed shows that the last answer did not go through.
    public init(
        _ questions: [DockQuestion], choices: Binding<[Int: Set<Int>]>, texts: Binding<[Int: String]>,
        isFailed: Bool = false, actions: [DockAction]
    ) {
        self.questions = questions
        _choices = choices
        _texts = texts
        self.isFailed = isFailed
        self.actions = actions
    }

    public var body: some View {
        GlassComposer {
            ForEach(questions) { question in
                VStack(alignment: .leading, spacing: Spacing.xs) {
                    if !question.header.isEmpty {
                        Text(question.header).textStyle(.heading, tone: .secondary, weight: .regular)
                    }
                    Text(question.question).textStyle(.text).textSelection(.enabled)
                    FlowLayout(spacing: Spacing.xs) {
                        ForEach(Array(question.options.enumerated()), id: \.offset) { index, option in
                            OptionChip(option: option, isChosen: choices[question.id, default: []].contains(index)) {
                                choose(index, in: question)
                            }
                        }
                    }
                    TextField(
                        LocalizedStringResource("Other answer", bundle: #bundle), text: text(of: question),
                        axis: .vertical
                    )
                    .textFieldStyle(.plain)
                    .textStyle(.text)
                    .lineLimit(1...4)
                    // Return answers, as the key of the dock says; ⇧ or ⌥ with it starts a line.
                    .onKeyPress(.return, phases: .down) { press in
                        guard press.modifiers.isDisjoint(with: [.shift, .option]),
                            let answer = actions.first(where: { $0.boundKey == .return })
                        else { return .ignored }
                        answer.action()
                        return .handled
                    }
                }
            }
            HStack(spacing: Spacing.xs) {
                ForEach(actions) { action in
                    DockButton(action: action)
                }
                if isFailed {
                    StatusIcon(.failed, size: .medium)
                        .help(LocalizedStringResource("Not sent", bundle: #bundle))
                }
            }
        }
    }

    private func text(of question: DockQuestion) -> Binding<String> {
        Binding(get: { texts[question.id, default: ""] }, set: { texts[question.id] = $0 })
    }

    private func choose(_ option: Int, in question: DockQuestion) {
        choices[question.id] = Self.choosing(
            option, in: choices[question.id, default: []], multiSelect: question.isMultiSelect)
    }

    /// The options chosen once option is clicked: a single choice replaces the other, a multiple one
    /// toggles, and clicking the chosen option of a single choice unchooses it.
    nonisolated static func choosing(_ option: Int, in chosen: Set<Int>, multiSelect: Bool) -> Set<Int> {
        if chosen.contains(option) { return chosen.subtracting([option]) }
        return multiSelect ? chosen.union([option]) : [option]
    }
}

/// An option of a question: a capsule, filled with the accent once chosen.
private struct OptionChip: View {
    let option: DockQuestion.Option
    let isChosen: Bool
    let action: () -> Void
    @Environment(\.theme) private var theme

    var body: some View {
        Button(action: action) {
            Text(option.label)
                .textStyle(.heading, tone: isChosen ? .onAccent : .primary, weight: .regular)
                .padding(.vertical, Spacing.xxs)
                .padding(.horizontal, Spacing.sm)
                .background(isChosen ? theme.accentFill : theme.surfaceSecondary, in: .capsule)
                .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .help(option.description)
        .accessibilityAddTraits(isChosen ? .isSelected : [])
    }
}

// The previews and the gallery show their samples as they are.
// swiftlint:disable design_system_text
/// A question dock with two questions, for the previews and the gallery.
struct QuestionDockSample: View {
    @State private var choices: [Int: Set<Int>] = [0: [0]]
    @State private var texts: [Int: String] = [:]

    var body: some View {
        QuestionDock(
            [
                DockQuestion(
                    id: 0, header: "Database", question: "Which database for the cache?",
                    options: [.init(label: "SQLite", description: "A local file"), .init(label: "Postgres")],
                    isMultiSelect: false),
                DockQuestion(
                    id: 1, header: "Tests", question: "Which tests to add?",
                    options: [.init(label: "Unit"), .init(label: "Integration"), .init(label: "E2E")],
                    isMultiSelect: true),
            ], choices: $choices, texts: $texts,
            actions: [
                DockAction(id: "answer", title: "Answer", isPrimary: true, key: .return) {},
                DockAction(id: "refuse", title: "Deny", key: .escape) {},
            ])
    }
}

#Preview("Light") { QuestionDockSample().previewSurface(.light, width: Size.chat) }

#Preview("Dark") { QuestionDockSample().previewSurface(.dark, width: Size.chat) }
// swiftlint:enable design_system_text
