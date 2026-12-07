import Foundation

#if os(macOS)
    import AppKit
#endif

/// ApprovalCardContent is what an approval card shows: the facts the user needs to decide whether
/// the agent takes an action, the command it runs, and how the action is approved.
public struct ApprovalCardContent: Sendable, Hashable {
    /// Detail is one fact of an approval card: what it is about, and its value.
    public struct Detail: Sendable, Hashable {
        /// What the fact is about ("Branch").
        public var label: String
        /// The fact itself ("main").
        public var value: String
        /// Whether the value is code, a name or a hash, shown in the monospaced style.
        public var mono: Bool

        public init(label: String, value: String, mono: Bool = false) {
            self.label = label
            self.value = value
            self.mono = mono
        }
    }

    /// The facts, in the order they are shown.
    public var details: [Detail]
    /// The command the action runs; nil when it runs none.
    public var command: String?
    /// Whether the action cannot be undone: the button that approves it is then a danger button.
    public var destructive: Bool
    /// The verb the button that approves says.
    public var verb: ApprovalVerb

    public init(details: [Detail], command: String? = nil, destructive: Bool = false, verb: ApprovalVerb = .approve) {
        self.details = details
        self.command = command
        self.destructive = destructive
        self.verb = verb
    }
}

/// ApprovalVerb is what the button that approves an action says. The app writes each verb in the
/// language of the reader, and the agent only picks one: the agent is the party the approval gates,
/// so no text of its own ever goes on that button, where it could read as a refusal.
public enum ApprovalVerb: Sendable, Hashable, CaseIterable {
    case approve
    case delete
    case deploy
    case publish
    case release
    case push
    case forcePush
    case merge
    case run
    case send
    case overwrite
    case reset
    case restart
    case install
    case migrate
    case remove

    // One string of the catalog per verb: the switch grows with the verbs, and stays exhaustive.
    // swiftlint:disable cyclomatic_complexity
    /// The verb, as its button says it in the language of locale.
    public func title(locale: Locale) -> String {
        let resource: LocalizedStringResource =
            switch self {
            case .approve: LocalizedStringResource("Approve", table: "CardApproval", bundle: #bundle)
            case .delete: LocalizedStringResource("Delete", table: "CardApproval", bundle: #bundle)
            case .deploy: LocalizedStringResource("Deploy", table: "CardApproval", bundle: #bundle)
            case .publish: LocalizedStringResource("Publish", table: "CardApproval", bundle: #bundle)
            case .release: LocalizedStringResource("Release", table: "CardApproval", bundle: #bundle)
            case .push: LocalizedStringResource("Push", table: "CardApproval", bundle: #bundle)
            case .forcePush: LocalizedStringResource("Force push", table: "CardApproval", bundle: #bundle)
            case .merge: LocalizedStringResource("Merge", table: "CardApproval", bundle: #bundle)
            case .run: LocalizedStringResource("Run", table: "CardApproval", bundle: #bundle)
            case .send: LocalizedStringResource("Send", table: "CardApproval", bundle: #bundle)
            case .overwrite: LocalizedStringResource("Overwrite", table: "CardApproval", bundle: #bundle)
            case .reset: LocalizedStringResource("Reset", table: "CardApproval", bundle: #bundle)
            case .restart: LocalizedStringResource("Restart", table: "CardApproval", bundle: #bundle)
            case .install: LocalizedStringResource("Install", table: "CardApproval", bundle: #bundle)
            case .migrate: LocalizedStringResource("Migrate", table: "CardApproval", bundle: #bundle)
            case .remove: LocalizedStringResource("Remove", table: "CardApproval", bundle: #bundle)
            }
        return resource.string(in: locale)
    }
    // swiftlint:enable cyclomatic_complexity
}

#if os(macOS)
    extension ConversationLayouts {
        /// The body of an approval card: its facts as the Get Info of the Finder, labels and values,
        /// then its command in the faint well code sits in. Nothing for a card with neither. It
        /// takes the locale of the reader as the body of every element does, though it writes no
        /// word of its own.
        public static func approvalBody(_ content: ApprovalCardContent, width: CGFloat, locale: Locale) -> RowLayout {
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
        /// the button that approves, which says the verb of the card ("Approve", "Delete"), a danger
        /// button when the action cannot be undone.
        public static func approvalFooter(_ content: ApprovalCardContent, locale: Locale) -> CardFooter {
            let refuse = LocalizedStringResource("Refuse…", table: "CardApproval", bundle: #bundle)
            return CardFooter(
                decline: CardFooterButton(
                    title: refuse.string(in: locale), command: CardCommand.decline, style: .secondary),
                buttons: [
                    CardFooterButton(
                        title: content.verb.title(locale: locale), command: CardCommand.answer,
                        style: content.destructive ? .danger : .primary)
                ])
        }

        /// What the line an approved card folds into says of its answer: "Approved". A declined card
        /// says the reason the user gave.
        public static func approvalSummary(locale: Locale) -> String {
            LocalizedStringResource("Approved", table: "CardApproval", bundle: #bundle).string(in: locale)
        }
    }
#endif
