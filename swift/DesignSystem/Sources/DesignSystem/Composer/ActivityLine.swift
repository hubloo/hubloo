import SwiftUI

/// What the agent is doing, as the activity line names it.
public enum ActivityPhase: CaseIterable, Sendable, Hashable {
    case thinking
    case receiving
    case sending
    case tool
    case compacting
    case waiting

    /// The label of the phase.
    public var title: String {
        String(localized: titleResource)
    }

    /// The label of the phase, looked up in the locale of the environment where a view shows it.
    var titleResource: LocalizedStringResource {
        switch self {
        case .thinking: LocalizedStringResource("Thinking…", bundle: #bundle)
        case .receiving: LocalizedStringResource("Receiving…", bundle: #bundle)
        case .sending: LocalizedStringResource("Sending…", bundle: #bundle)
        case .tool: LocalizedStringResource("Using a tool…", bundle: #bundle)
        case .compacting: LocalizedStringResource("Compacting the conversation…", bundle: #bundle)
        case .waiting: LocalizedStringResource("Waiting…", bundle: #bundle)
        }
    }
}

/// The grey detail after the elapsed time of the activity line.
public enum ActivityDetail: Sendable, Hashable {
    /// Tokens received: "↓ 684 tokens".
    case received(Int)
    /// Tokens sent: "↑ 41k tokens".
    case sent(Int)
    /// Any other text: the command a tool runs.
    case text(String)

    /// The detail as written on the line.
    public var label: String {
        label(in: .current)
    }

    /// The detail as written on the line, in the language of locale.
    public func label(in locale: Locale) -> String {
        switch self {
        case .received(let count): "↓ \(Format.tokens(count, locale: locale))"
        case .sent(let count): "↑ \(Format.tokens(count, locale: locale))"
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
    @Environment(\.locale) private var locale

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
            Text(phase.titleResource)
                .font(TextStyle.heading.font.weight(.medium))
                .foregroundStyle(tint)
                // A narrow chat cuts the detail, never the phase.
                .lineLimit(1)
                .layoutPriority(1)
            // Digits of one width: the time and the tokens change every second without moving
            // the rest of the line.
            Text(Self.timing(elapsed: elapsed, detail: detail, locale: locale))
                .textStyle(.heading, tone: .secondary, weight: .regular)
                .monospacedDigit()
                .lineLimit(1)
        }
        .accessibilityElement(children: .combine)
    }

    /// The grey text after the phase: the time spent, then the detail. "1 min 05 s · ↓ 684 tokens".
    nonisolated static func timing(elapsed: TimeInterval, detail: ActivityDetail?, locale: Locale = .current)
        -> String
    {
        ([Format.duration(elapsed, locale: locale)] + [detail?.label(in: locale)].compactMap { $0 })
            .joined(separator: " · ")
    }
}

private struct ActivityLinePreview: View {
    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.l) {
            ActivityLine(phase: .thinking, elapsed: 12)
            ActivityLine(phase: .receiving, elapsed: 103, detail: .received(684))
            ActivityLine(phase: .sending, elapsed: 3, detail: .sent(41_000))
            ActivityLine(phase: .tool, elapsed: 8, detail: .text("npm test"))
            ActivityLine(phase: .compacting, elapsed: 65, detail: .text("stopping cancels it"))
            ActivityLine(phase: .waiting, elapsed: 45, detail: .text("no answer"), isStalled: true)
        }
    }
}

#Preview("Light") { ActivityLinePreview().previewSurface(.light) }

#Preview("Dark") { ActivityLinePreview().previewSurface(.dark) }
