import SwiftUI

/// What the conversation shows of a sub-agent.
public struct SubagentSummary: Identifiable, Hashable, Sendable {
    /// The identity of the sub-agent.
    public let id: String
    /// Its name: "Security", "Explore".
    public var name: String
    /// What it was asked to do, or what it answered.
    public var task: String
    /// Its state.
    public var status: ActivityStatus
    /// The whole prompt the agent sent it, empty when unknown.
    public var prompt: String
    /// How long it has worked, which the conversation writes after its task while it works.
    public var clock: RunningClock?

    /// The summary of a sub-agent.
    public init(
        id: String, name: String, task: String, status: ActivityStatus, prompt: String = "",
        clock: RunningClock? = nil
    ) {
        self.id = id
        self.name = name
        self.task = task
        self.status = status
        self.prompt = prompt
        self.clock = clock
    }
}

/// The sub-agents the agent started, grouped in one block of the conversation: a grey title, then
/// a line per agent with its state, its name and its task. A click opens the chat of that agent.
public struct AgentGroupBlock: View {
    let title: String
    let agents: [SubagentSummary]
    let onSelect: (SubagentSummary.ID) -> Void
    @Environment(\.theme) private var theme

    /// The block of the given agents under the given title ("3 sub-agents in parallel").
    public init(_ title: String, agents: [SubagentSummary], onSelect: @escaping (SubagentSummary.ID) -> Void) {
        self.title = title
        self.agents = agents
        self.onSelect = onSelect
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: Spacing.xs) {
            HStack(spacing: Spacing.s) {
                Image(.agents)
                    .iconSize(.medium)
                    .foregroundStyle(theme.textSecondary)
                    .accessibilityHidden(true)
                Text(title).textStyle(.heading, tone: .secondary, weight: .regular)
            }
            ForEach(agents) { agent in
                Button {
                    onSelect(agent.id)
                } label: {
                    AgentLine(agent: agent)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(AccessibilityText.agent(agent))
                .accessibilityHint(LocalizedStringResource("Opens the agent’s chat", bundle: #bundle))
            }
        }
        .padding(.vertical, Spacing.s)
        .padding(.horizontal, Spacing.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .surface(.group)
    }
}

private struct AgentLine: View {
    let agent: SubagentSummary

    var body: some View {
        HStack(spacing: Spacing.s) {
            // An empty column as wide as the icon of the title, so the lines start under its text.
            Color.clear.frame(width: IconSize.medium.points, height: 0)
            StatusIcon(agent.status, size: .medium)
                .frame(width: IconSize.medium.points)
            Text(agent.name).textStyle(.heading).fixedSize()
            Text(agent.task)
                .textStyle(.heading, tone: .secondary, weight: .regular)
                .lineLimit(1)
            Spacer(minLength: 0)
        }
        .contentShape(.rect)
    }
}

private let previewAgents = [
    SubagentSummary(id: "1", name: "Security", task: "audits the protected routes", status: .working),
    SubagentSummary(id: "2", name: "Perf", task: "profile /orders", status: .working),
    SubagentSummary(id: "3", name: "Doc", task: "README updated", status: .done),
]

// The previews show their samples as they are.
// swiftlint:disable design_system_text
#Preview("Light") {
    AgentGroupBlock("3 sub-agents in parallel", agents: previewAgents) { _ in }
        .previewSurface(.light, width: Size.chat)
}

#Preview("Dark") {
    AgentGroupBlock("3 sub-agents in parallel", agents: previewAgents) { _ in }
        .previewSurface(.dark, width: Size.chat)
}
// swiftlint:enable design_system_text
