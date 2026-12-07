import Foundation

#if os(macOS)
    import AppKit
#endif

// The details are written inline by the chat, as a literal of three values reads.
// swiftlint:disable large_tuple
/// ApprovalCardContent is what an approval card shows: the facts the user needs to decide whether
/// the agent takes an action, the command it runs, and how the action is approved.
public struct ApprovalCardContent: Sendable {
    /// The facts, in the order they are shown, a value in the monospaced style where mono says so.
    public var details: [(label: String, value: String, mono: Bool)]
    /// The command the action runs; nil when it runs none.
    public var command: String?
    /// Whether the action cannot be undone: the button that approves it is then a danger button.
    public var destructive: Bool
    /// The text of the button that approves, which names the action ("Delete database"); nil for
    /// "Approve". The agent writes it, so the footer shows it only once `CardActionLabel` lets it.
    public var confirmLabel: String?

    public init(
        details: [(label: String, value: String, mono: Bool)], command: String? = nil, destructive: Bool = false,
        confirmLabel: String? = nil
    ) {
        self.details = details
        self.command = command
        self.destructive = destructive
        self.confirmLabel = confirmLabel
    }
}
// swiftlint:enable large_tuple

#if os(macOS)
    extension ConversationLayouts {
        /// The body of an approval card: its facts as the Get Info of the Finder, labels and values,
        /// then its command in the faint well code sits in. Nothing for a card with neither.
        public static func approvalBody(_ content: ApprovalCardContent, width: CGFloat) -> RowLayout {
            var result = RowLayout(width: width, height: 0)
            if !content.details.isEmpty {
                let grid = CardBody.keyValues(content.details.map { ($0.label, $0.value, mono: $0.mono) }, width: width)
                result.append(grid)
                result.height = grid.height
            }
            if let command = content.command?.trimmingCharacters(in: .whitespacesAndNewlines), !command.isEmpty {
                let inner = wellBodyWidth(width)
                let block = TextBlock(NativeText.label(command, style: .mono), width: inner)
                let well = CardBody.well(
                    RowLayout(width: inner, height: block.size.height, items: [.text(block, origin: .zero, clip: nil)]),
                    width: width)
                if result.height > 0 { result.height += Spacing.s }
                result.append(well.offset(down: result.height))
                result.height += well.height
            }
            return result
        }

        /// The footer of an approval card: "Refuse…", which declines and lets the user say why, then
        /// the button that approves, a danger button when the action cannot be undone. That button
        /// takes the text the card gives it only when `CardActionLabel` lets it name the action, and
        /// says "Approve" otherwise: the agent asking never labels it as a refusal.
        public static func approvalFooter(_ content: ApprovalCardContent, locale: Locale) -> CardFooter {
            let refuse = LocalizedStringResource("Refuse…", table: "CardApproval", bundle: #bundle)
            let approve = LocalizedStringResource("Approve", table: "CardApproval", bundle: #bundle)
            return CardFooter(
                decline: CardFooterButton(
                    title: refuse.string(in: locale), command: CardCommand.decline, style: .secondary),
                buttons: [
                    CardFooterButton(
                        title: CardActionLabel.checked(content.confirmLabel, fallback: approve.string(in: locale)),
                        command: CardCommand.answer, style: content.destructive ? .danger : .primary)
                ])
        }

        /// What the line an approved card folds into says of its answer: "Approved". A declined card
        /// says the reason the user gave.
        public static func approvalSummary(locale: Locale) -> String {
            LocalizedStringResource("Approved", table: "CardApproval", bundle: #bundle).string(in: locale)
        }
    }
#endif
