import SwiftUI

/// What the agent is doing, as the activity line names it.
public enum ActivityPhase: CaseIterable, Sendable, Hashable {
    case thinking
    case receiving
    case sending
    case tool
    case waiting

    /// The label of the phase.
    public var title: String {
        switch self {
        case .thinking: "Réflexion…"
        case .receiving: "Réception…"
        case .sending: "Envoi…"
        case .tool: "Outil…"
        case .waiting: "En attente…"
        }
    }
}

/// The grey detail after the elapsed time of the activity line.
public enum ActivityDetail: Sendable, Hashable {
    /// Tokens received: "↓ 684 tokens".
    case received(Int)
    /// Tokens sent: "↑ 41 k tokens".
    case sent(Int)
    /// Any other text: the command a tool runs.
    case text(String)

    /// The detail as written on the line.
    public var label: String {
        switch self {
        case .received(let count): "↓ \(Format.tokens(count))"
        case .sent(let count): "↑ \(Format.tokens(count))"
        case .text(let text): text
        }
    }
}

/// The line pinned above the composer while the agent works: a rotating spinner, the phase, the time
/// spent, in seconds then in minutes, and a detail. Orange while things move, red once they stall.
/// Its owner redraws it every second, so the time counts on as the agent works.
public struct ActivityLine: View {
    let phase: ActivityPhase
    let elapsed: TimeInterval
    let detail: ActivityDetail?
    let isStalled: Bool
    @Environment(\.theme) private var theme

    /// The line of the given phase, elapsed time and detail.
    public init(phase: ActivityPhase, elapsed: TimeInterval, detail: ActivityDetail? = nil, isStalled: Bool = false) {
        self.phase = phase
        self.elapsed = elapsed
        self.detail = detail
        self.isStalled = isStalled
    }

    public var body: some View {
        let tint = isStalled ? theme.danger : theme.attention
        HStack(spacing: Spacing.xs) {
            Spinner(size: .small, tint: tint)
            // The phase takes the very color of the spinner beside it, not the darker text tone of
            // attention, so the two read as one mark.
            Text(phase.title)
                .font(TextStyle.heading.font.weight(.medium))
                .foregroundStyle(tint)
            // Digits of one width: the time and the tokens change every second without moving
            // the rest of the line.
            Text(Self.timing(elapsed: elapsed, detail: detail))
                .textStyle(.heading, tone: .secondary, weight: .regular)
                .monospacedDigit()
                .lineLimit(1)
        }
        .accessibilityElement(children: .combine)
    }

    /// The grey text after the phase: the time spent, then the detail. "1 min 05 s · ↓ 684 tokens".
    nonisolated static func timing(elapsed: TimeInterval, detail: ActivityDetail?) -> String {
        ([Format.duration(elapsed)] + [detail?.label].compactMap { $0 }).joined(separator: " · ")
    }
}

private struct ActivityLinePreview: View {
    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.l) {
            ActivityLine(phase: .thinking, elapsed: 12)
            ActivityLine(phase: .receiving, elapsed: 103, detail: .received(684))
            ActivityLine(phase: .sending, elapsed: 3, detail: .sent(41_000))
            ActivityLine(phase: .tool, elapsed: 8, detail: .text("npm test"))
            ActivityLine(phase: .waiting, elapsed: 45, detail: .text("aucune réponse"), isStalled: true)
        }
    }
}

#Preview("Light") { ActivityLinePreview().previewSurface(.light) }

#Preview("Dark") { ActivityLinePreview().previewSurface(.dark) }
