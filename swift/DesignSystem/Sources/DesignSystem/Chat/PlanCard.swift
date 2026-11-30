import SwiftUI

/// The plan the agent proposes: a "Plan" header, then the plan, Markdown already rendered, in a
/// well.
public struct PlanCard: View {
    let title: String
    let plan: [DrawnBlock]
    @Environment(\.theme) private var theme

    /// The card of the given plan.
    public init(_ plan: RenderedMarkdown, title: String = "Plan") {
        self.title = title
        self.plan = DrawnBlock.blocks(of: plan)
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: Spacing.s) {
                Image(.plan)
                    .iconSize(.medium)
                    .foregroundStyle(theme.textSecondary)
                    .accessibilityHidden(true)
                Text(title).textStyle(.heading)
            }
            .padding(.horizontal, Spacing.sm)
            .padding(.vertical, Spacing.xs)
            DetailWell {
                AgentMessage(blocks: plan)
            }
        }
        .padding(Spacing.inset)
        .surface(.group)
    }
}

private let previewPlan = RenderedMarkdown.render(
    """
    ### Limiter les essais de connexion
    1. Ajouter `express-rate-limit`
    2. Limiter /login à 5 essais par minute et par IP
    3. Renvoyer 429 avec `Retry-After`
    4. Tester le cas limite
    """)

#Preview("Light") { PlanCard(previewPlan).previewSurface(.light, width: Size.chat) }

#Preview("Dark") { PlanCard(previewPlan).previewSurface(.dark, width: Size.chat) }
