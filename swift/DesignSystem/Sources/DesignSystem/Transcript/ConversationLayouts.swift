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

        /// A message of the user: the thumbnails of its images on the right, a grey bubble under
        /// them, both no wider than `Size.bubble(in:span:)`, its actions under it while the pointer
        /// is over it, in a room kept for them. A pasted text shows as a pill under what was typed.
        public static func userMessage(
            text: String, images: [RowImage] = [], pastedLineCount: Int?, actions: [UserMessageAction],
            showsActions: Bool, width: CGFloat, span: BubbleSpan = .share
        ) -> RowLayout {
            var result = RowLayout(width: width, height: 0)
            var top: CGFloat = 0
            let padding = CGSize(width: Spacing.m, height: Spacing.s)
            let widest = Size.bubble(in: width, span: span)
            let maximum = max(widest - padding.width * 2, 1)
            if !images.isEmpty {
                let thumbnails = messageImages(images, right: width, maximum: widest)
                result.append(thumbnails)
                top = thumbnails.height
            }
            if !text.isEmpty {
                if top > 0 { top += Spacing.xs }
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

        /// The size of the thumbnail of an image of a message: the image fit in the box of
        /// messageImageWidth by messageImageHeight, no side shorter than messageImageMinimum.
        public static func messageImageSize(aspect: CGFloat) -> CGSize {
            let box = CGSize(width: Size.messageImageWidth, height: Size.messageImageHeight)
            let aspect = aspect.isFinite && aspect > 0 ? aspect : 1
            let fit =
                aspect >= box.width / box.height
                ? CGSize(width: box.width, height: box.width / aspect)
                : CGSize(width: box.height * aspect, height: box.height)
            return CGSize(
                width: max(fit.width, Size.messageImageMinimum).rounded(),
                height: max(fit.height, Size.messageImageMinimum).rounded())
        }

        /// The thumbnails of the images of a message, in their order, in lines no wider than maximum,
        /// each line ending at right.
        private static func messageImages(_ images: [RowImage], right: CGFloat, maximum: CGFloat) -> RowLayout {
            var lines: [[CGSize]] = [[]]
            var lineWidth: CGFloat = 0
            for image in images {
                let size = messageImageSize(aspect: image.aspect)
                let added = lines[lines.count - 1].isEmpty ? size.width : lineWidth + Spacing.xs + size.width
                if added > maximum, !lines[lines.count - 1].isEmpty {
                    lines.append([size])
                    lineWidth = size.width
                } else {
                    lines[lines.count - 1].append(size)
                    lineWidth = added
                }
            }
            var result = RowLayout(width: right, height: 0)
            var top: CGFloat = 0
            var index = 0
            for line in lines {
                let height = line.map(\.height).max() ?? 0
                let total = line.map(\.width).reduce(0, +) + Spacing.xs * CGFloat(max(line.count - 1, 0))
                var left = right - total
                if top > 0 { top += Spacing.xs }
                for size in line {
                    let frame = CGRect(x: left, y: top + height - size.height, width: size.width, height: size.height)
                    result.items.append(.image(images[index], frame: frame, radius: Radius.card, fit: .fill))
                    left += size.width + Spacing.xs
                    index += 1
                }
                top += height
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
