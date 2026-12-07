#if os(macOS)
    import AppKit

    extension ConversationLayouts {
        /// The height of the header of a card, and of the line a settled card folds into: a line of
        /// its title or its icon, whichever is taller, padded as the header of a file card.
        public static var cardHeaderHeight: CGFloat {
            let font = NativeFont.style(.heading)
            let line = ceil(font.ascender - font.descender + font.leading)
            return max(line, IconSize.medium.points) + Spacing.xs * 2
        }

        // Every element calls it with what its card holds, one value each, as the chat hands them.
        // swiftlint:disable function_parameter_count
        /// The card of an element of the agent, on the one chrome every card shares: a grey group,
        /// its header, the body the element lays out at the width inside the group, then the footer
        /// of its buttons. A card waiting on the user takes the faint accent fill and its symbol the
        /// accent, never an outline nor a word. A card whose question is settled folds into one grey
        /// line, its state an icon, which the reader opens to the whole card with `CardCommand.open`:
        /// isOpen tells it opened, and means nothing to a card that shows or waits, which always
        /// shows whole. Its footer goes with its question.
        public static func card(
            header: CardHeader, state: CardDisplayState, isOpen: Bool, footer: CardFooter?, width: CGFloat,
            locale: Locale, body: (CGFloat) -> RowLayout
        ) -> RowLayout {
            let label = AccessibilityText.card(title: header.title, state: state, locale: locale)
            let inset = Spacing.inset
            let inner = max(width - inset * 2, 1)
            if state.isSettled, !isOpen {
                // The whole line opens the card: its buttons wait for the card to open.
                let line = CardHeaderLine(header, state: state, showsButtons: false)
                var result = line.layout(width: inner).offset(right: inset)
                let frame = CGRect(x: 0, y: 0, width: width, height: result.height)
                result.items.insert(.fill(frame, radius: Radius.well, color: .surfaceSecondary), at: 0)
                result.hits = [RowHit(frame, action: .command(CardCommand.open), label: label, isExpanded: false)]
                result.width = width
                return result
            }
            var result = RowLayout(width: width, height: 0)
            var laidLine = CardHeaderLine(header, state: state, showsButtons: true).layout(width: inner)
            if state.isSettled {
                // Over the line, its buttons take their own clicks: the last hit wins.
                let frame = CGRect(x: 0, y: 0, width: inner, height: laidLine.height)
                laidLine.hits.insert(
                    RowHit(frame, action: .command(CardCommand.open), label: label, isExpanded: true), at: 0)
            }
            result.append(laidLine.offset(right: inset, down: inset))
            var bottom = inset + laidLine.height
            let laidBody = body(inner)
            if laidBody.height > 0 {
                result.append(laidBody.offset(right: inset, down: bottom))
                bottom += laidBody.height
            }
            if !state.isSettled, let footer, let laidFooter = cardFooter(footer, width: inner) {
                result.append(laidFooter.offset(right: inset, down: bottom))
                bottom += laidFooter.height
            }
            let group = CGRect(x: 0, y: 0, width: width, height: bottom + inset)
            let fill: NativeColor = state == .waiting ? .groupShownFill : .surfaceSecondary
            result.items.insert(.fill(group, radius: Radius.card, color: fill), at: 0)
            result.height = group.height
            return result
        }
        // swiftlint:enable function_parameter_count

        /// The card of a body the app cannot draw, as a newer service may send: its header, then the
        /// text the card falls back to in a well. It always shows its title, even without a text.
        public static func fallbackCard(header: CardHeader, text: String, width: CGFloat) -> RowLayout {
            card(header: header, state: .shown, isOpen: false, footer: nil, width: width, locale: .current) { inner in
                guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    return .empty(width: inner)
                }
                let block = TextBlock(NativeText.label(text, style: .text), width: wellBodyWidth(inner))
                let laid = RowLayout(
                    width: wellBodyWidth(inner), height: block.size.height,
                    items: [.text(block, origin: .zero, clip: nil)])
                return CardBody.well(laid, width: inner)
            }
        }

        /// The footer of a card: its buttons at its end, the decline first, each a capsule ending a
        /// gap off the edge of the card, as concentric as the well; nil without a button.
        private static func cardFooter(_ footer: CardFooter, width: CGFloat) -> RowLayout? {
            let buttons = (footer.decline.map { [$0] } ?? []) + footer.buttons
            guard !buttons.isEmpty else { return nil }
            let gap = Spacing.s
            let padding = Spacing.sm
            let share = max((width - gap * CGFloat(buttons.count - 1)) / CGFloat(buttons.count) - padding * 2, 1)
            let labels = buttons.map { button in
                TextBlock(
                    NativeText.label(
                        button.title, style: .heading, color: button.style == .secondary ? .textPrimary : .onAccent,
                        weight: button.style == .secondary ? .regular : .semibold),
                    width: share, maximumLines: 1, lineBreak: .byTruncatingTail, selectable: false)
            }
            let height = (labels.map(\.size.height).max() ?? 0) + Spacing.xxs * 2
            let top = Spacing.xs
            var result = RowLayout(width: width, height: top + height)
            var left = width - labels.reduce(0) { $0 + $1.size.width + padding * 2 } - gap * CGFloat(labels.count - 1)
            for (button, label) in zip(buttons, labels) {
                let frame = CGRect(x: left, y: top, width: label.size.width + padding * 2, height: height)
                left = frame.maxX + gap
                result.items.append(.fill(frame, radius: height / 2, color: buttonFill(button.style)))
                result.items.append(
                    .text(
                        label,
                        origin: CGPoint(x: frame.minX + padding, y: frame.midY - label.size.height / 2),
                        clip: nil))
                result.hits.append(
                    RowHit(frame, action: .command(button.command), label: button.title, radius: height / 2))
            }
            return result
        }

        private static func buttonFill(_ style: CardButtonStyle) -> NativeColor {
            switch style {
            case .primary: .accentFill
            case .secondary: .fill
            case .danger: .dangerFill
            }
        }
    }

    /// CardHeaderLine is the line on top of a card, laid out at the width inside its group: the
    /// symbol, the title and its tag, the icon buttons at its end. A settled card writes its state
    /// in its stead: the icon of the state, the grey title, the answer, and the time at the end.
    private struct CardHeaderLine {
        let symbol: Symbol
        let symbolColor: NativeColor
        let title: String
        let tag: String?
        let summary: String?
        let time: String?
        let buttons: [CardHeaderButton]
        let isSettled: Bool

        init(_ header: CardHeader, state: CardDisplayState, showsButtons: Bool) {
            title = header.title
            buttons = showsButtons ? Array(header.trailing.prefix(CardHeader.maximumButtons)) : []
            isSettled = state.isSettled
            tag = state.isSettled ? nil : header.tag
            switch state {
            case .shown, .waiting:
                symbol = header.symbol
                symbolColor = state == .waiting ? .accent : .textSecondary
                summary = nil
                time = nil
            case .answered(let answer, let when):
                symbol = .done
                symbolColor = .success
                summary = answer
                time = when
            case .declined(let comment, let when):
                symbol = .failed
                symbolColor = .danger
                summary = comment
                time = when
            case .cancelled(let when), .lost(let when):
                symbol = .remove
                symbolColor = .textSecondary
                summary = nil
                time = when
            }
        }

        func layout(width: CGFloat) -> RowLayout {
            let height = ConversationLayouts.cardHeaderHeight
            var result = RowLayout(width: width, height: height)
            let icon = CGRect(x: Spacing.sm, y: 0, width: IconSize.medium.points, height: height)
            result.items.append(.symbol(symbol, frame: icon, size: .medium, color: symbolColor, rotation: 0))
            var right = width - Spacing.sm
            if !buttons.isEmpty {
                let laid = buttonsLayout(right: width - Spacing.xxs, height: height)
                result.append(laid.layout)
                right = laid.left - Spacing.s
            }
            var trailing: [DrawItem] = []
            if let time {
                let block = TextBlock(
                    NativeText.label(time, style: .subtitle, color: .textSecondary), width: width, maximumLines: 1,
                    selectable: false)
                let origin = CGPoint(x: right - block.size.width, y: (height - block.size.height) / 2)
                trailing.append(.text(block, origin: origin, clip: nil))
                right = origin.x - Spacing.s
            }
            let left = icon.maxX + Spacing.s
            result.items += texts(left: left, right: right, height: height) + trailing
            return result
        }

        /// The title, then its tag or the answer, between left and right.
        private func texts(left: CGFloat, right: CGFloat, height: CGFloat) -> [DrawItem] {
            let room = max(right - left, 1)
            let tagBlock = tag.map {
                TextBlock(
                    NativeText.label($0, style: .subtitle, color: .textSecondary), width: room / 2, maximumLines: 1,
                    lineBreak: .byTruncatingTail, selectable: false)
            }
            let tagWidth = tagBlock.map { $0.size.width + Spacing.xs * 2 + Spacing.s } ?? 0
            let titleText = NativeText.label(
                title, style: .heading, color: isSettled ? .textSecondary : .textPrimary,
                weight: isSettled ? .regular : nil)
            var summaryBlock: TextBlock?
            if let summary, !summary.isEmpty {
                // The answer takes the room the title leaves, half of the line at least.
                let natural = TextBlock(titleText, width: room, maximumLines: 1).size.width
                let share = max(room / 2, room - natural - Spacing.xxs)
                let text = NSMutableAttributedString(
                    attributedString: NativeText.label("· ", style: .heading, color: .textSecondary, weight: .regular))
                text.append(NativeText.label(summary, style: .heading, weight: .regular))
                summaryBlock = TextBlock(text, width: share, maximumLines: 1, lineBreak: .byTruncatingTail)
            }
            let summaryWidth = summaryBlock.map { $0.size.width + Spacing.xxs } ?? 0
            let titleBlock = TextBlock(
                titleText, width: max(room - tagWidth - summaryWidth, 1), maximumLines: 1,
                lineBreak: .byTruncatingTail)
            var items: [DrawItem] = [
                .text(titleBlock, origin: CGPoint(x: left, y: (height - titleBlock.size.height) / 2), clip: nil)
            ]
            let after = left + titleBlock.size.width
            if let tagBlock {
                let pill = CGRect(
                    x: after + Spacing.s, y: (height - tagBlock.size.height) / 2,
                    width: tagBlock.size.width + Spacing.xs * 2, height: tagBlock.size.height)
                items.append(.fill(pill, radius: Radius.tight, color: .fill))
                items.append(.text(tagBlock, origin: CGPoint(x: pill.minX + Spacing.xs, y: pill.minY), clip: nil))
            }
            if let summaryBlock {
                let origin = CGPoint(x: after + Spacing.xxs, y: (height - summaryBlock.size.height) / 2)
                items.append(.text(summaryBlock, origin: origin, clip: nil))
            }
            return items
        }

        /// The icon buttons, in their order, the last ending at right; where the first starts.
        private func buttonsLayout(right: CGFloat, height: CGFloat) -> (layout: RowLayout, left: CGFloat) {
            var result = RowLayout(width: right, height: height)
            let side = Size.smallControl
            var left = right - CGFloat(buttons.count) * side - CGFloat(buttons.count - 1) * Spacing.xxxs
            let start = left
            for button in buttons {
                let frame = CGRect(x: left, y: (height - side) / 2, width: side, height: side)
                result.items.append(
                    .symbol(button.symbol, frame: frame, size: .small, color: .textSecondary, rotation: 0))
                result.hits.append(
                    RowHit(frame, action: .command(button.command), label: button.label, help: button.label))
                left += side + Spacing.xxxs
            }
            return (result, start)
        }
    }

    /// CardBody holds the pieces many bodies of cards share: the well a content sits in, a grid of
    /// labels and values, and the slot of a body SwiftUI draws.
    public enum CardBody {
        /// The share of the width the labels of a grid take at most, before they wrap.
        private static let labelShare: CGFloat = 0.4

        /// The well a content sits in, inside the grey group: the content laid out at
        /// `ConversationLayouts.wellBodyWidth(width)`, padded as the well of a plan. Nothing for an
        /// empty content.
        public static func well(_ inner: RowLayout, width: CGFloat) -> RowLayout {
            guard inner.height > 0 else { return .empty(width: width) }
            let frame = CGRect(x: 0, y: 0, width: width, height: inner.height + Spacing.s * 2)
            var result = RowLayout(
                width: width, height: frame.height, items: [.fill(frame, radius: Radius.well, color: .surfaceWell)])
            result.append(inner.offset(right: Spacing.m, down: Spacing.s))
            return result
        }

        // The rows are written inline by each element, as a literal of three values reads.
        // swiftlint:disable large_tuple
        /// Labels and their values, a row each: the grey labels in a column as wide as the widest,
        /// the values after it on their first baseline, in the monospaced style where mono says so.
        public static func keyValues(_ rows: [(String, String, mono: Bool)], width: CGFloat) -> RowLayout {
            var result = RowLayout(width: width, height: 0)
            let gap = Spacing.m
            let keys = rows.map {
                TextBlock(
                    NativeText.label($0.0, style: .text, color: .textSecondary), width: max(width * labelShare, 1))
            }
            let column = keys.map(\.usedWidth).max() ?? 0
            var top: CGFloat = 0
            for (index, row) in rows.enumerated() {
                if index > 0 { top += Spacing.xs }
                let key = keys[index]
                let value = TextBlock(
                    NativeText.label(row.1, style: row.mono ? .mono : .text), width: max(width - column - gap, 1))
                let baseline = max(key.firstBaseline, value.firstBaseline)
                let keyTop = top + baseline - key.firstBaseline
                let valueTop = top + baseline - value.firstBaseline
                result.items.append(.text(key, origin: CGPoint(x: 0, y: keyTop), clip: nil))
                result.items.append(.text(value, origin: CGPoint(x: column + gap, y: valueTop), clip: nil))
                top = max(keyTop + key.size.height, valueTop + value.size.height)
            }
            result.height = top
            return result
        }
        // swiftlint:enable large_tuple

        /// A body SwiftUI draws, as a form or a player: its drawn poster until the reader activates
        /// it with `CardCommand.activate`, then the slot keyed `CardCommand.slot(entryID)`, height
        /// high, over the poster, which shows until the view draws. The row never waits on SwiftUI
        /// to know its height, so a scroll never measures a view. A click on the poster activates
        /// it: the hits of the poster are left out.
        public static func slot(
            entryID: String, height: CGFloat, poster: RowLayout, isActive: Bool, width: CGFloat,
            locale: Locale = .current
        ) -> RowLayout {
            var result = RowLayout(
                width: width, height: isActive ? height : poster.height, items: poster.items,
                hoverItems: poster.hoverItems)
            if isActive {
                result.slots.append(
                    RowSlot(key: CardCommand.slot(entryID), frame: CGRect(x: 0, y: 0, width: width, height: height)))
            } else {
                result.hits.append(
                    RowHit(
                        CGRect(x: 0, y: 0, width: width, height: poster.height),
                        action: .command(CardCommand.activate),
                        label: LocalizedStringResource("Activate", bundle: #bundle).string(in: locale)))
            }
            return result
        }
    }
#endif
