#if os(macOS)
    import AppKit

    extension ConversationLayouts {
        /// The height of the header of a card, and of the line a settled card folds into: a line of
        /// a block of tools, so a card reads as the lines of tools around it.
        public static var cardHeaderHeight: CGFloat { toolLineHeight }

        /// Where the body of a card starts: under its title, past the column of its icon, where the
        /// label of a line of tools starts.
        static var cardBodyLeft: CGFloat { toolLabelLeft }

        /// The width a card laid out at width gives its body.
        static func cardBodyWidth(_ width: CGFloat) -> CGFloat {
            max(width - cardBodyLeft - Spacing.sm, 1)
        }

        // Every element calls it with what its card holds, one value each, as the chat hands them.
        // swiftlint:disable function_parameter_count
        /// The card of an element of the agent, on the one chrome every card shares: one grey group,
        /// as the card of a file, holding its header, a line of tools with its title, the body the
        /// element lays out under the title at `cardBodyWidth`, then its push buttons at its end. Its
        /// symbol is grey as the icons of the tools, whatever its state: a card waiting on the user
        /// is told by its buttons alone, never a color, a fill, an outline nor a word. A card whose
        /// question is settled folds into one grey line of tools, out of any group, its state an
        /// icon after its answer, which the reader opens to the whole card with `CardCommand.open`:
        /// isOpen tells it opened, and means nothing to a card that shows or waits, which always
        /// shows whole. VoiceOver reads the row as the title and where the card stands, in the
        /// language of locale, then its tag and its body.
        ///
        /// The chrome owns the footer, which an element hands what it holds once: buttons, the
        /// element's own, drawn only while the card waits, the one it proposes last; actions, the
        /// buttons the agent put on the card, drawn while it shows or waits. A card that waits starts
        /// its footer with the decline its state carries (`CardDisplayState.waiting(decline:)`), and
        /// a card that shows never has one: a button of the element or an action that would decline
        /// is left out. isSending, which the chat sets while a command of the card is on its way,
        /// draws every button of the footer disabled, a small spinner on their left, until it
        /// returns.
        public static func card(
            header: CardHeader, state: CardDisplayState, isOpen: Bool, isSending: Bool, buttons: [CardFooterButton],
            actions: [CardFooterButton], width: CGFloat, locale: Locale, body: (CGFloat) -> RowLayout
        ) -> RowLayout {
            let label = AccessibilityText.card(title: header.title, state: state, locale: locale)
            if state.isSettled, !isOpen {
                // The whole line opens the card, as a line of tools opens its detail: its buttons wait
                // for the card to open.
                var result = CardHeaderLine(header, state: state, showsButtons: false).layout(width: width)
                let frame = CGRect(x: 0, y: 0, width: width, height: result.height)
                result.hits = [
                    RowHit(
                        frame, action: .command(CardCommand.open), label: label, hoverFill: .fill, isExpanded: false)
                ]
                result.accessibilityLabel = label
                return result
            }
            let top = Spacing.xs
            var result = RowLayout(width: width, height: 0)
            var line = CardHeaderLine(header, state: state, showsButtons: true).layout(width: width)
            if state.isSettled {
                // Over the line, its buttons take their own clicks: the last hit wins.
                let frame = CGRect(x: 0, y: 0, width: width, height: line.height)
                line.hits.insert(
                    RowHit(frame, action: .command(CardCommand.open), label: label, isExpanded: true), at: 0)
            }
            result.append(line.offset(down: top))
            var bottom = top + line.height
            let laidBody = body(cardBodyWidth(width))
            if laidBody.height > 0 {
                result.append(laidBody.offset(right: cardBodyLeft, down: bottom))
                bottom += laidBody.height
            }
            let footer = footerButtons(state: state, buttons: buttons, actions: actions)
            if let laidFooter = CardPushButtons.footer(
                footer, isSending: isSending, left: cardBodyLeft, right: width - Spacing.sm)
            {
                bottom += Spacing.s
                result.append(laidFooter.offset(down: bottom))
                bottom += laidFooter.height
            }
            bottom += Spacing.sm
            let group = CGRect(x: 0, y: 0, width: width, height: bottom)
            result.items.insert(.fill(group, radius: Radius.card, color: .surfaceSecondary), at: 0)
            result.height = bottom
            // Its buttons are read as buttons of their own.
            let heading = AccessibilityText.sentence([label, state.isSettled ? nil : header.tag])
            result.accessibilityLabel = [heading, laidBody.spokenText].filter { !$0.isEmpty }.joined(separator: "\n")
            return result
        }
        // swiftlint:enable function_parameter_count

        /// The buttons of the footer of a card where it stands: while it waits, its decline, then the
        /// actions of the agent, then the buttons of its element; while it shows, the actions alone;
        /// none once its question is settled. A button that would run a decline of the chrome is left
        /// out, so the decline is the chrome's alone and the label of the app's.
        static func footerButtons(
            state: CardDisplayState, buttons: [CardFooterButton], actions: [CardFooterButton]
        ) -> [CardFooterButton] {
            let declines: Set = [CardCommand.decline, CardCommand.declineWithReason]
            switch state {
            case .waiting(let decline):
                let others = (actions + buttons).filter { !declines.contains($0.command) }
                return [CardFooterButton(title: decline.label, command: decline.command, style: .secondary)] + others
            case .shown:
                return actions.filter { !declines.contains($0.command) }
            case .answered, .declined, .cancelled, .lost:
                return []
            }
        }

        /// The card of a body the app cannot draw, as a newer service may send: its header, then the
        /// text the card falls back to under its title. It always shows its title, even without a
        /// text.
        public static func fallbackCard(header: CardHeader, text: String, width: CGFloat) -> RowLayout {
            // A card that shows says its title alone to VoiceOver, in no language of its own.
            card(
                header: header, state: .shown, isOpen: false, isSending: false, buttons: [], actions: [], width: width,
                locale: .current
            ) { CardBody.text(text, width: $0) }
        }
    }

    /// CardHeaderLine is the line on top of a card, a line of tools: the symbol in the column of the
    /// icons, the title and its tag in the column of the labels, the icon buttons at its end. A
    /// settled card writes its state in its stead, all grey: the title, the answer, the icon of the
    /// state after them, as the outcome of a tool, and the time at the end.
    private struct CardHeaderLine {
        let symbol: Symbol
        let title: String
        let tag: String?
        let summary: String?
        let outcome: (symbol: Symbol, color: NativeColor)?
        let time: String?
        let buttons: [CardHeaderButton]

        var isSettled: Bool { outcome != nil }

        init(_ header: CardHeader, state: CardDisplayState, showsButtons: Bool) {
            symbol = header.symbol
            title = header.title
            buttons = showsButtons ? Array(header.trailing.prefix(CardHeader.maximumButtons)) : []
            tag = state.isSettled ? nil : header.tag
            switch state {
            case .shown, .waiting:
                summary = nil
                outcome = nil
                time = nil
            case .answered(let answer, let when):
                summary = answer
                outcome = (.done, .success)
                time = when
            case .declined(let comment, let when):
                summary = comment
                outcome = (.failed, .danger)
                time = when
            case .cancelled(let when):
                summary = nil
                outcome = (.cancelled, .textSecondary)
                time = when
            case .lost(let when):
                summary = nil
                outcome = (.remove, .textSecondary)
                time = when
            }
        }

        func layout(width: CGFloat) -> RowLayout {
            let height = ConversationLayouts.cardHeaderHeight
            var result = RowLayout(width: width, height: height)
            let icon = CGRect(x: Spacing.sm, y: 0, width: IconSize.medium.slot, height: height)
            result.items.append(.symbol(symbol, frame: icon, size: .medium, color: .textSecondary, rotation: 0))
            var right = width - Spacing.sm
            if !buttons.isEmpty {
                let laid = buttonsLayout(right: width - Spacing.xs, height: height)
                result.append(laid.layout)
                right = laid.left - Spacing.xs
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
            result.items += texts(left: ConversationLayouts.cardBodyLeft, right: right, height: height) + trailing
            return result
        }

        private func grey(_ string: String) -> NSAttributedString {
            NativeText.label(string, style: .heading, color: .textSecondary, weight: .regular)
        }

        /// The title, then its tag, or the answer and the icon of the state, between left and right.
        private func texts(left: CGFloat, right: CGFloat, height: CGFloat) -> [DrawItem] {
            let iconWidth = outcome == nil ? 0 : IconSize.medium.points + Spacing.xs
            let room = max(right - left - iconWidth, 1)
            let titleText = isSettled ? grey(title) : NativeText.label(title, style: .heading)
            // The tag or the answer takes the room the title leaves, half of the line at least.
            var suffix: TextBlock?
            if let after = isSettled ? summary : tag, !after.isEmpty {
                let natural = TextBlock(titleText, width: room, maximumLines: 1).size.width
                let share = max(room / 2, room - natural - Spacing.xxs)
                suffix = TextBlock(
                    grey("· \(after)"), width: share, maximumLines: 1, lineBreak: .byTruncatingTail,
                    selectable: isSettled)
            }
            let suffixWidth = suffix.map { $0.size.width + Spacing.xxs } ?? 0
            let titleBlock = TextBlock(
                titleText, width: max(room - suffixWidth, 1), maximumLines: 1, lineBreak: .byTruncatingTail)
            var items: [DrawItem] = [
                .text(titleBlock, origin: CGPoint(x: left, y: (height - titleBlock.size.height) / 2), clip: nil)
            ]
            var end = left + titleBlock.size.width
            if let suffix {
                let origin = CGPoint(x: end + Spacing.xxs, y: (height - suffix.size.height) / 2)
                items.append(.text(suffix, origin: origin, clip: nil))
                end = origin.x + suffix.size.width
            }
            if let outcome {
                let frame = CGRect(x: end + Spacing.xs, y: 0, width: IconSize.medium.points, height: height)
                items.append(.symbol(outcome.symbol, frame: frame, size: .medium, color: outcome.color, rotation: 0))
            }
            return items
        }

        /// The grey of the icon of a button that cannot act: the grey of the icons faded to about a
        /// third on the grey of the card, as a disabled control of the Mac fades, opaque.
        private static let disabledIcon: NativeColor = .strongFill

        /// The icon buttons, in their order, the last ending at right; where the first starts. A
        /// button that cannot act is drawn faint in its place and takes no click, and VoiceOver
        /// reads it dimmed.
        private func buttonsLayout(right: CGFloat, height: CGFloat) -> (layout: RowLayout, left: CGFloat) {
            var result = RowLayout(width: right, height: height)
            let side = Size.smallControl
            var left = right - CGFloat(buttons.count) * side - CGFloat(buttons.count - 1) * Spacing.xxxs
            let start = left
            for button in buttons {
                let frame = CGRect(x: left, y: (height - side) / 2, width: side, height: side)
                let color = button.isEnabled ? NativeColor.textSecondary : Self.disabledIcon
                result.items.append(.symbol(button.symbol, frame: frame, size: .small, color: color, rotation: 0))
                if button.isEnabled {
                    result.hits.append(
                        RowHit(
                            frame, action: .command(button.command), label: button.label, hoverFill: .fill,
                            help: button.label))
                } else {
                    result.disabledButtons.append(RowDisabledButton(frame, label: button.label))
                }
                left += side + Spacing.xxxs
            }
            return (result, start)
        }
    }

    /// CardBody holds the pieces many bodies of cards share: a text, the well code or a command
    /// sits in, a grid of labels and values, and the slot of a body SwiftUI draws.
    public enum CardBody {
        /// The share of the width the labels of a grid take at most, before they wrap.
        private static let labelShare: CGFloat = 0.4

        /// A text under the title of a card, as the text a card falls back to: the reader selects
        /// and copies it. Nothing for a text of blanks alone, so a card shows its title and its
        /// state without it.
        public static func text(_ text: String, width: CGFloat) -> RowLayout {
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return .empty(width: width) }
            let block = TextBlock(NativeText.label(text, style: .text), width: width)
            return RowLayout(width: width, height: block.size.height, items: [.text(block, origin: .zero, clip: nil)])
        }

        /// The faint well code or a command sits in, as code in a message: the content laid out at
        /// `ConversationLayouts.wellBodyWidth(width)`, the well no wider than what it holds plus its
        /// padding. Nothing for an empty content.
        public static func well(_ inner: RowLayout, width: CGFloat) -> RowLayout {
            guard inner.height > 0 else { return .empty(width: width) }
            let padding = CGSize(width: Spacing.s, height: Spacing.xxs)
            let used = (inner.items.map(\.frame.maxX) + inner.slots.map(\.frame.maxX)).max() ?? inner.width
            let frame = CGRect(
                x: 0, y: 0, width: min(width, used + padding.width * 2), height: inner.height + padding.height * 2)
            var result = RowLayout(
                width: width, height: frame.height, items: [.fill(frame, radius: Radius.tight, color: .fill)])
            result.append(inner.offset(right: padding.width, down: padding.height))
            return result
        }

        // The rows are written inline by each element, as a literal of three values reads.
        // swiftlint:disable large_tuple
        /// Labels and their values, a row each, as the Get Info of the Finder: the grey labels in a
        /// column as wide as the widest, the values after it on their first baseline, in the
        /// monospaced style where mono says so.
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
                if index > 0 { top += Spacing.xxxs }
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

        // An element calls it with what its body holds, one value each.
        // swiftlint:disable function_parameter_count
        /// A body SwiftUI draws, as a form or a player: its drawn poster until the reader activates
        /// it with `CardCommand.activate`, then the slot keyed `CardCommand.slot(entryID)`, height
        /// high, over the poster, which shows until the view draws, cut to the slot. The row never
        /// waits on SwiftUI to know its height, so a scroll never measures a view. A click on the
        /// poster activates it: the hits of the poster are left out, and VoiceOver names that click
        /// activateLabel, the verb of the element in the language of the reader ("Play", "Fill
        /// in"). The poster stays drawn under the slot: the hosted view paints the surface of the
        /// card (`Theme.surfaceSecondary`) under what it draws, or the poster shows through it.
        public static func slot(
            entryID: String, height: CGFloat, poster: RowLayout, isActive: Bool, activateLabel: String, width: CGFloat
        ) -> RowLayout {
            let frame = CGRect(x: 0, y: 0, width: width, height: isActive ? height : poster.height)
            var result = RowLayout(
                width: width, height: frame.height, items: poster.items.compactMap { clipped($0, to: frame) },
                hoverItems: poster.hoverItems.compactMap { clipped($0, to: frame) },
                accessibilityLabel: poster.accessibilityLabel)
            if isActive {
                result.slots.append(RowSlot(key: CardCommand.slot(entryID), frame: frame))
            } else {
                result.hits.append(
                    RowHit(
                        CGRect(x: 0, y: 0, width: width, height: poster.height),
                        action: .command(CardCommand.activate), label: activateLabel))
            }
            return result
        }
        // swiftlint:enable function_parameter_count

        /// What a poster draws within frame: a text or a fill cut at its edge, what cannot be cut,
        /// as a symbol or an image, left out unless it stands whole inside.
        private static func clipped(_ item: DrawItem, to frame: CGRect) -> DrawItem? {
            let bounds = item.frame
            if frame.contains(bounds) { return item }
            guard frame.intersects(bounds) else { return nil }
            switch item {
            case .text(let block, let origin, _):
                return .text(block, origin: origin, clip: bounds.intersection(frame))
            case .fill(let rect, let radius, let color):
                return .fill(rect.intersection(frame), radius: radius, color: color)
            case .fade(let rect, let color):
                return .fade(rect.intersection(frame), color: color)
            case .bubble, .symbol, .spinner, .clock, .image, .stroke:
                return nil
            }
        }
    }
#endif
