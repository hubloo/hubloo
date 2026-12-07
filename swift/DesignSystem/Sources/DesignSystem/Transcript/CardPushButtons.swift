#if os(macOS)
    import AppKit

    /// CardPushButtons draws the push buttons of a card as a sheet of the Mac draws its own: small
    /// rounded rectangles, each label on one line, filled as the style of its button says; a
    /// disabled one grey with a grey label, whatever its style, and no click, which VoiceOver
    /// reads dimmed. The footer of the
    /// chrome and a row of buttons in a body share them, so a card has one look of button.
    enum CardPushButtons {
        /// The room between two buttons, side by side or one row under the other.
        static var gap: CGFloat { Spacing.s }
        /// The room between a label and the sides of its button.
        static var padding: CGFloat { Spacing.m }

        /// The footer of a card: its buttons ending at right, the first of them no further left than
        /// left, their labels cut to share the room when they do not fit. While a command of the
        /// card is on its way (isSending), every button is disabled and a small spinner turns on
        /// their left. Nil without a button.
        static func footer(
            _ buttons: [CardFooterButton], isSending: Bool, left: CGFloat, right: CGFloat
        ) -> RowLayout? {
            guard !buttons.isEmpty else { return nil }
            let room = right - left - gap * CGFloat(buttons.count - 1)
            let share = max(room / CGFloat(buttons.count) - padding * 2, 1)
            let enabled = buttons.map { $0.isEnabled && !isSending }
            let labels = zip(buttons, enabled).map { label($0, isEnabled: $1, width: share) }
            let height = height(labels)
            var result = RowLayout(width: right, height: height)
            var start = right - labels.reduce(0) { $0 + width($1) } - gap * CGFloat(labels.count - 1)
            if isSending {
                let side = IconSize.small.points
                let spinner = CGRect(x: start - gap - side, y: (height - side) / 2, width: side, height: side)
                result.items.append(.spinner(spinner, color: .textSecondary))
            }
            for index in buttons.indices {
                let frame = CGRect(x: start, y: 0, width: width(labels[index]), height: height)
                start = frame.maxX + gap
                draw(buttons[index], label: labels[index], in: frame, isEnabled: enabled[index], into: &result)
            }
            return result
        }

        /// A row of buttons in a body: from the left, in their order, onto the next row when one
        /// does not fit what is left of width, a label cut only past the whole width. Nothing for no
        /// button.
        static func row(_ buttons: [CardFooterButton], width: CGFloat) -> RowLayout {
            guard !buttons.isEmpty else { return .empty(width: width) }
            let labels = buttons.map { label($0, isEnabled: $0.isEnabled, width: width - padding * 2) }
            let height = height(labels)
            var result = RowLayout(width: width, height: 0)
            var left: CGFloat = 0
            var top: CGFloat = 0
            for index in buttons.indices {
                let buttonWidth = self.width(labels[index])
                if left > 0, left + buttonWidth > width {
                    left = 0
                    top += height + gap
                }
                let frame = CGRect(x: left, y: top, width: buttonWidth, height: height)
                left = frame.maxX + gap
                let button = buttons[index]
                draw(button, label: labels[index], in: frame, isEnabled: button.isEnabled, into: &result)
            }
            result.height = top + height
            return result
        }

        /// The label of a button, on one line cut to width: white on a filled button, the color of
        /// the text on a grey one, grey on a disabled one.
        private static func label(_ button: CardFooterButton, isEnabled: Bool, width: CGFloat) -> TextBlock {
            let color: NativeColor =
                switch (isEnabled, button.style) {
                case (false, _): .textSecondary
                case (true, .secondary): .textPrimary
                case (true, .primary), (true, .danger): .onAccent
                }
            return TextBlock(
                NativeText.label(button.title, style: .heading, color: color, weight: .regular), width: max(width, 1),
                maximumLines: 1, lineBreak: .byTruncatingTail, selectable: false)
        }

        /// The height of a line of buttons with these labels.
        private static func height(_ labels: [TextBlock]) -> CGFloat {
            (labels.map(\.size.height).max() ?? 0) + Spacing.xxs * 2
        }

        /// The width of the button of a label.
        private static func width(_ label: TextBlock) -> CGFloat {
            label.size.width + padding * 2
        }

        /// Draws a button with its label in frame, and gives it its click while it is enabled; a
        /// disabled one VoiceOver reads dimmed.
        private static func draw(
            _ button: CardFooterButton, label: TextBlock, in frame: CGRect, isEnabled: Bool,
            into layout: inout RowLayout
        ) {
            layout.items.append(.fill(frame, radius: Radius.tight, color: isEnabled ? fill(button.style) : .fill))
            let origin = CGPoint(x: frame.minX + padding, y: frame.midY - label.size.height / 2)
            layout.items.append(.text(label, origin: origin, clip: nil))
            guard isEnabled else {
                layout.disabledButtons.append(RowDisabledButton(frame, label: button.title))
                return
            }
            layout.hits.append(RowHit(frame, action: .command(button.command), label: button.title))
        }

        private static func fill(_ style: CardButtonStyle) -> NativeColor {
            switch style {
            case .primary: .accentFill
            case .secondary: .fill
            case .danger: .dangerFill
            }
        }
    }
#endif
