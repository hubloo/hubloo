import DesignSystem
import FeatureCore
import Kit
import SwiftUI

/// Blocker is one thing that blocks a task: what somebody said of it, or an agent that cannot go on,
/// in the task itself or in one under it.
struct Blocker: Identifiable, Equatable {
    /// Answer is what the user does for an agent, in its chat.
    enum Answer: Equatable {
        /// reply answers a question or a request.
        case reply(String)
        /// open looks at an agent that stopped.
        case open(String)

        var sessionID: String {
            switch self {
            case .reply(let sessionID), .open(let sessionID): sessionID
            }
        }
    }

    /// id is the task it blocks, with the session of its agent.
    let id: String
    let taskID: String
    /// text says what blocks it, empty when nobody said.
    let text: String
    /// answer is what the user does for its agent, nil when none waits.
    let answer: Answer?

    /// blockers are what blocks the task taskID of tree: its own, then those of the blocked tasks under
    /// it, whatever their depth. A blocked task with neither has one that says nothing.
    static func blockers(of taskID: String, in tree: TaskTree) -> [Blocker] {
        guard let task = tree.task(taskID), task.status == .blocked else { return [] }
        let under = tree.subtasks(of: taskID).flatMap { blockers(of: $0.id, in: tree) }
        let own = task.blockedAgents.map { Blocker(agent: $0, of: task) }
        guard own.isEmpty else { return own + under }
        guard !task.blockedReason.isEmpty || under.isEmpty else { return under }
        return [Blocker(id: taskID, taskID: taskID, text: task.blockedReason, answer: nil)] + under
    }

    private init(id: String, taskID: String, text: String, answer: Answer?) {
        (self.id, self.taskID, self.text, self.answer) = (id, taskID, text, answer)
    }

    private init(agent: Hubloo_V1_TaskBlockedAgent, of task: Hubloo_V1_Task) {
        let asks = String(localized: "The agent waits for an answer in its chat", bundle: #bundle)
        let (text, answer): (String, Answer) =
            switch agent.cause {
            case .question: (task.blockedReason.isEmpty ? asks : task.blockedReason, .reply(agent.sessionID))
            case .permission: (asks, .reply(agent.sessionID))
            case .failure:
                (String(localized: "The agent stopped on an error", bundle: #bundle), .open(agent.sessionID))
            case .silence:
                (
                    String(localized: "The agent stopped without saying where it stands", bundle: #bundle),
                    .open(agent.sessionID)
                )
            case .proof:
                (String(localized: "A criterion has no proof", bundle: #bundle), .open(agent.sessionID))
            case .unspecified, .UNRECOGNIZED: (task.blockedReason, .open(agent.sessionID))
            }
        self.init(id: "\(task.id) \(agent.sessionID)", taskID: task.id, text: text, answer: answer)
    }
}

/// BlockersSection says what blocks a task, while it is blocked: what is written of the task itself, by
/// the user or an agent, is edited where it stands, and each blocked task under it opens with a click.
struct BlockersSection: View {
    let task: Hubloo_V1_Task
    let tree: TaskTree
    @Environment(Store.self) private var store
    @Environment(Navigation.self) private var navigation

    var body: some View {
        let blockers = Blocker.blockers(of: task.id, in: tree)
        if !blockers.isEmpty {
            PageSection(String(localized: "What blocks it", bundle: #bundle)) {
                VStack(alignment: .leading, spacing: Spacing.m) {
                    ForEach(blockers, content: row)
                }
            }
        }
    }

    private func row(_ blocker: Blocker) -> some View {
        HStack(spacing: Spacing.m) {
            text(of: blocker)
            if let answer = blocker.answer {
                Spacer(minLength: 0)
                ActionButton(Self.title(of: answer)) { navigation.openFromTasks(answer.sessionID) }
                    .fixedSize()
            }
        }
    }

    @ViewBuilder private func text(of blocker: Blocker) -> some View {
        if let subtask = tree.task(blocker.taskID), subtask.id != task.id {
            LinkText(subtask.title, detail: blocker.text) { navigation.tasks.open(subtask.id) }
        } else if blocker.answer != nil {
            Text(blocker.text)
                .textStyle(.text)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            EditableText(blocker.text, placeholder: String(localized: "Say what blocks it…", bundle: #bundle)) { text in
                try await store.tasks.updateTask(task.id) { $0.blockedReason = text }
            }
        }
    }

    private static func title(of answer: Blocker.Answer) -> String {
        switch answer {
        case .reply: String(localized: "Answer", bundle: #bundle)
        case .open: String(localized: "Open the chat", bundle: #bundle)
        }
    }
}
