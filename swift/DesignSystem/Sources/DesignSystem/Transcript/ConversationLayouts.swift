#if os(macOS)
    import AppKit
    import SwiftUI

    /// ConversationLayouts lays out the rows of the conversation that are not Markdown as their
    /// SwiftUI components draw them: the bubble of a message of the user, the lines of tools, the
    /// card of a file, the block of sub-agents, the plan and a line of the service.
    public enum ConversationLayouts {
        // MARK: - Message of the user

        /// The command of an action under a message.
        public static func actionCommand(_ action: UserMessageAction) -> String {
            switch action {
            case .rewind: "user/rewind"
            case .edit: "user/edit"
            case .fork: "user/fork"
            case .copy: "user/copy"
            }
        }

        /// The command that opens a pasted text.
        public static let expandPastedCommand = "user/expand"

        /// A message of the user: a grey bubble on the right, its actions under it while the pointer
        /// is over it, in a room kept for them. A pasted text shows as a pill under what was typed.
        public static func userMessage(
            text: String, pastedLineCount: Int?, actions: [UserMessageAction], showsActions: Bool, width: CGFloat
        ) -> RowLayout {
            var result = RowLayout(width: width, height: 0)
            var top: CGFloat = 0
            let padding = CGSize(width: Spacing.m, height: Spacing.s)
            let maximum = max(width - Size.bubbleIndent - padding.width * 2, 1)
            if !text.isEmpty {
                let block = TextBlock(NativeText.label(text, style: .text), width: maximum)
                let bubble = CGRect(
                    x: width - block.size.width - padding.width * 2, y: top,
                    width: block.size.width + padding.width * 2,
                    height: block.size.height + padding.height * 2)
                result.items.append(.bubble(bubble, color: .userBubble))
                let origin = CGPoint(x: bubble.minX + padding.width, y: bubble.minY + padding.height)
                result.items.append(.text(block, origin: origin, clip: nil))
                top = bubble.maxY
            }
            if let pastedLineCount {
                if top > 0 { top += Spacing.xs }
                let pill = pastedPill(lineCount: pastedLineCount, right: width, top: top, maximum: maximum)
                result.append(pill)
                top += pill.height
            }
            if showsActions, !actions.isEmpty {
                top += Spacing.xxs
                result.append(actionIcons(actions, right: width, top: top))
                top += Size.smallControl
            }
            result.height = top
            return result
        }

        /// The pasted text pill, its title that of PastedTextPill, ending at right, which opens the pasted text.
        private static func pastedPill(lineCount: Int, right: CGFloat, top: CGFloat, maximum: CGFloat) -> RowLayout {
            var result = RowLayout(width: right, height: 0)
            let label = TextBlock(
                NativeText.label(PastedTextPill.title(lineCount: lineCount), style: .heading, weight: .regular),
                width: maximum, selectable: false)
            let height = max(label.size.height, IconSize.medium.points) + Spacing.xs * 2
            let width = Spacing.sm * 2 + IconSize.medium.points + Spacing.xs + label.size.width
            let pill = CGRect(x: right - width, y: top, width: width, height: height)
            result.items.append(.fill(pill, radius: Radius.well, color: .surfaceSecondary))
            let icon = CGRect(
                x: pill.minX + Spacing.sm, y: pill.minY, width: IconSize.medium.points, height: pill.height)
            result.items.append(.symbol(.document, frame: icon, size: .medium, color: .textSecondary, rotation: 0))
            let origin = CGPoint(x: icon.maxX + Spacing.xs, y: pill.midY - label.size.height / 2)
            result.items.append(.text(label, origin: origin, clip: nil))
            result.hits.append(
                RowHit(
                    pill, action: .command(expandPastedCommand),
                    label: String(localized: "Show the pasted text", bundle: #bundle)))
            result.height = height
            return result
        }

        /// The icons of the actions of a message, ending at right, shown while the pointer is over it.
        private static func actionIcons(_ actions: [UserMessageAction], right: CGFloat, top: CGFloat) -> RowLayout {
            var result = RowLayout(width: right, height: Size.smallControl)
            let side = Size.smallControl
            var left = right - CGFloat(actions.count) * side - CGFloat(actions.count - 1) * Spacing.xxxs
            for action in actions {
                let frame = CGRect(x: left, y: top, width: side, height: side)
                result.hoverItems.append(
                    .symbol(action.symbol, frame: frame, size: .small, color: .textSecondary, rotation: 0))
                result.hits.append(
                    RowHit(
                        frame, action: .command(actionCommand(action)), label: action.title, hoverFill: .fill,
                        onlyWhileHovered: true, help: action.title))
                left += side + Spacing.xxxs
            }
            return result
        }
    }
#endif
