import SwiftUI

/// The plan the agent proposes: a "Plan" header, then its numbered steps in a well. The steps come
/// already parsed by `InlineMarkdown`, for the names of packages or headers set as code.
public struct PlanCard: View {
    let title: String
    let steps: [AttributedString]
    @Environment(\.theme) private var theme

    /// The card of the given steps, in order.
    public init(_ steps: [AttributedString], title: String = "Plan") {
        self.title = title
        self.steps = steps
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: Spacing.s) {
                Image(.plan)
                    .iconSize(.medium)
                    .foregroundStyle(theme.textSecondary)
                Text(title).textStyle(.heading)
            }
            .padding(.horizontal, Spacing.sm)
            .padding(.vertical, Spacing.xs)
            DetailWell {
                ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                    HStack(alignment: .firstTextBaseline, spacing: Spacing.xs) {
                        Text("\(index + 1).")
                            .textStyle(.heading, tone: .secondary, weight: .regular)
                            .frame(minWidth: Spacing.l, alignment: .trailing)
                        Text(step).textStyle(.heading, tone: .primary, weight: .regular)
                    }
                }
            }
        }
        .padding(Spacing.inset)
        .surface(.group)
    }
}

private let previewSteps = [
    "Ajouter `express-rate-limit`", "Limiter /login à 5 essais par minute et par IP",
    "Renvoyer 429 avec `Retry-After`", "Tester le cas limite",
].map(InlineMarkdown.parse)

#Preview("Light") { PlanCard(previewSteps).previewSurface(.light, width: Size.chat) }

#Preview("Dark") { PlanCard(previewSteps).previewSurface(.dark, width: Size.chat) }
