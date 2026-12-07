import Foundation

#if os(macOS)
    import AppKit

    /// ChoiceLayout lays out the body of a choice card.
    struct ChoiceLayout {
        let content: ChoiceCardContent
        let width: CGFloat
        let words: ChoiceWords
        /// Where the column of the icons starts, left of the body, under the symbol of the card.
        let markerLeft: CGFloat
        /// The horizontal span the fill under the pointer covers, inset from the edges of the card.
        let hoverLeft: CGFloat
        let hoverRight: CGFloat

        /// The share of the width of a preview its height takes, as a screen or a mockup.
        private static let previewAspect: CGFloat = 0.625

        init(_ content: ChoiceCardContent, width: CGFloat, locale: Locale) {
            self.content = content
            self.width = width
            words = ChoiceWords(locale: locale)
            markerLeft = Spacing.sm - ConversationLayouts.cardBodyLeft
            hoverLeft = Spacing.xs - ConversationLayouts.cardBodyLeft
            hoverRight = width + Spacing.sm - Spacing.xs
        }

        /// Whether something was answered: the options then left out of it go grey.
        private var isAnswered: Bool {
            if case .written = content.other { return true }
            return !content.isWaiting && !content.picked.isEmpty
        }

        func layout() -> RowLayout {
            var result = RowLayout(width: width, height: 0)
            var top: CGFloat = 0
            if content.options.contains(where: { $0.preview != nil }) {
                top = grid(into: &result)
            } else {
                for index in content.options.indices {
                    if index > 0 { top += Spacing.xxxs }
                    top = row(index, top: top, into: &result)
                }
            }
            if let other = otherRow(top: top + Spacing.xxxs) {
                result.append(other.layout)
                top = other.bottom
            }
            result.height = top
            return result
        }

        // MARK: The options one under the other

        /// Lays out the option at index as a row whose top is top, its marker in the column of the
        /// icons, and returns its bottom.
        private func row(_ index: Int, top: CGFloat, into result: inout RowLayout) -> CGFloat {
            let padding = Spacing.xxs
            let texts = self.texts(of: index, width: width)
            let textTop = top + padding
            result.items += marker(of: index, left: markerLeft, firstLine: texts.label, top: textTop)
            result.items += texts.items(left: 0, top: textTop)
            let bottom = textTop + texts.height + padding
            if content.isWaiting {
                let frame = CGRect(x: hoverLeft, y: top, width: hoverRight - hoverLeft, height: bottom - top)
                result.hits.append(hit(index, frame: frame))
            }
            return bottom
        }

        // MARK: The options side by side, under their previews

        /// Lays out the options in the columns of a grid, each under its preview, and returns the
        /// bottom of the last line of the grid.
        private func grid(into result: inout RowLayout) -> CGFloat {
            let grid = ChoiceGrid(count: content.options.count, width: width)
            let inset = Spacing.xs
            var top = inset
            for start in stride(from: 0, to: content.options.count, by: grid.columns) {
                let indices = Array(start..<min(start + grid.columns, content.options.count))
                var bottom = top
                var laid: [(index: Int, left: CGFloat)] = []
                for (column, index) in indices.enumerated() {
                    let left = CGFloat(column) * (grid.columnWidth + grid.gap)
                    bottom = max(bottom, cell(index, left: left, top: top, width: grid.columnWidth, into: &result))
                    laid.append((index, left))
                }
                if content.isWaiting {
                    for (index, left) in laid {
                        let frame = CGRect(
                            x: left - inset, y: top - inset, width: grid.columnWidth + inset * 2,
                            height: bottom - top + inset * 2)
                        result.hits.append(hit(index, frame: frame))
                    }
                }
                top = bottom + inset * 2 + Spacing.xxxs
            }
            return top - inset - Spacing.xxxs
        }

        /// Lays out the option at index in a column: its preview, then its marker, its label and its
        /// detail under it. Returns the bottom of its texts.
        private func cell(_ index: Int, left: CGFloat, top: CGFloat, width: CGFloat, into result: inout RowLayout)
            -> CGFloat
        {
            let box = CGRect(x: left, y: top, width: width, height: (width * Self.previewAspect).rounded())
            result.items += preview(content.options[index].preview ?? .missing, in: box)
            let slot = IconSize.medium.slot
            let textLeft = left + slot + Spacing.xs
            let texts = self.texts(of: index, width: max(width - slot - Spacing.xs, 1))
            let textTop = box.maxY + Spacing.xs
            result.items += marker(of: index, left: left, firstLine: texts.label, top: textTop)
            result.items += texts.items(left: textLeft, top: textTop)
            return textTop + texts.height
        }

        /// The image of a preview in its box, fitted whole; a faint box while it comes, with the
        /// symbol of a photo when it never will.
        private func preview(_ preview: ChoicePreview, in box: CGRect) -> [DrawItem] {
            switch preview {
            case .image(let image):
                return [.image(image, frame: box, radius: Radius.small, fit: .fit)]
            case .loading:
                return [.fill(box, radius: Radius.small, color: .fill)]
            case .missing:
                return [
                    .fill(box, radius: Radius.small, color: .fill),
                    .symbol(.photo, frame: box, size: .medium, color: .textSecondary, rotation: 0),
                ]
            }
        }

        // MARK: The pieces of an option

        /// OptionTexts are the label and the detail of an option, laid out at a width.
        private struct OptionTexts {
            let label: TextBlock
            let detail: TextBlock?

            var height: CGFloat { label.size.height + (detail?.size.height ?? 0) }

            func items(left: CGFloat, top: CGFloat) -> [DrawItem] {
                var items: [DrawItem] = [.text(label, origin: CGPoint(x: left, y: top), clip: nil)]
                if let detail {
                    items.append(.text(detail, origin: CGPoint(x: left, y: top + label.size.height), clip: nil))
                }
                return items
            }
        }

        /// The label of the option at index, "Recommended" in grey after it, and its detail in grey,
        /// at width. An option left out of an answer is grey whole; the texts of a card that waits
        /// are those of buttons, which a click presses rather than selects.
        private func texts(of index: Int, width: CGFloat) -> OptionTexts {
            let option = content.options[index]
            let isLeftOut = isAnswered && !content.picked.contains(index)
            let selectable = !content.isWaiting
            let label = NSMutableAttributedString(
                attributedString: NativeText.label(
                    option.label, style: .text, color: isLeftOut ? .textSecondary : .textPrimary))
            if option.recommended {
                label.append(NativeText.label(" · \(words.recommended)", style: .text, color: .textSecondary))
            }
            let detail = option.trimmedDetail.map {
                TextBlock(
                    NativeText.label($0, style: .text, color: .textSecondary), width: width, selectable: selectable)
            }
            return OptionTexts(label: TextBlock(label, width: width, selectable: selectable), detail: detail)
        }

        /// The marker of the option at index in a column of the width of an icon at left, on the
        /// first line of its label: its box on a card of several that waits, a check once picked,
        /// its number otherwise, which the key of the same number picks.
        private func marker(of index: Int, left: CGFloat, firstLine label: TextBlock, top: CGFloat) -> [DrawItem] {
            let slot = IconSize.medium.slot
            let symbol: Symbol? =
                if content.isWaiting && content.multiple {
                    content.picked.contains(index) ? .taskDone : .taskPending
                } else if !content.isWaiting && content.picked.contains(index) {
                    .checkmark
                } else {
                    nil
                }
            guard let symbol else {
                let number = TextBlock(
                    NativeText.label("\(index + 1)", style: .text, color: .textSecondary), width: slot,
                    maximumLines: 1, selectable: false)
                let origin = CGPoint(
                    x: left + (slot - number.size.width) / 2, y: top + label.firstBaseline - number.firstBaseline)
                return [.text(number, origin: origin, clip: nil)]
            }
            let frame = iconFrame(left: left, firstLine: label, top: top)
            return [.symbol(symbol, frame: frame, size: .medium, color: .textSecondary, rotation: 0)]
        }

        /// The frame of an icon in the column at left, centred on the capitals of the first line of a
        /// label whose top is top.
        private func iconFrame(left: CGFloat, firstLine label: TextBlock, top: CGFloat) -> CGRect {
            let center = top + label.firstBaseline - NativeFont.style(.text).capHeight / 2
            let side = IconSize.medium.points
            return CGRect(x: left, y: center - side / 2, width: IconSize.medium.slot, height: side)
        }

        /// The place a click on the option at index picks it, lit under the pointer; VoiceOver reads
        /// its label, and whether it is checked on a card of several.
        private func hit(_ index: Int, frame: CGRect) -> RowHit {
            let label = AccessibilityText.sentence([content.options[index].label, words.state(of: index, in: content)])
            return RowHit(
                frame, action: .command(ChoiceCardContent.pickCommand(index)), label: label, hoverFill: .fill)
        }

        // MARK: The answer in the words of the user

        /// The line of the answer in the words of the user, from top: "Other answer…" in grey until
        /// it is clicked, then the slot of its field, at the height of the line, and what the user
        /// wrote once answered. Nil for a card that takes none.
        private func otherRow(top: CGFloat) -> (layout: RowLayout, bottom: CGFloat)? {
            let padding = Spacing.xxs
            let textTop = top + padding
            var result = RowLayout(width: width, height: 0)
            switch content.other {
            case .none:
                return nil
            case .written(let text):
                let block = TextBlock(NativeText.label(text, style: .text), width: width)
                result.items.append(pencil(firstLine: block, top: textTop))
                result.items.append(.text(block, origin: CGPoint(x: 0, y: textTop), clip: nil))
                return (result, textTop + block.size.height + padding)
            case .field(let entryID, let isActive):
                let line = TextBlock(
                    NativeText.label(words.otherLine, style: .text, color: .textSecondary), width: width,
                    maximumLines: 1, selectable: false)
                let height = line.size.height + padding * 2
                result.items.append(pencil(firstLine: line, top: textTop))
                // Once active, the field draws its own placeholder: the poster leaves the slot empty.
                let poster =
                    isActive
                    ? RowLayout(width: width, height: height)
                    : RowLayout(
                        width: width, height: height,
                        items: [.text(line, origin: CGPoint(x: 0, y: padding), clip: nil)])
                var slot = CardBody.slot(
                    entryID: entryID, height: height, poster: poster, isActive: isActive,
                    activateLabel: words.otherLine, width: width)
                // The line opens the field by a hit of its own, across the pencil and lit under the
                // pointer as the options are: the one of the slot would be a second for VoiceOver.
                slot.hits.removeAll { $0.action == .command(CardCommand.activate) }
                result.append(slot.offset(down: top))
                if !isActive {
                    // The whole line opens the field, lit under the pointer as the options are.
                    let frame = CGRect(x: hoverLeft, y: top, width: hoverRight - hoverLeft, height: height)
                    result.hits.append(
                        RowHit(frame, action: .command(CardCommand.activate), label: words.otherLine, hoverFill: .fill))
                }
                return (result, top + height)
            }
        }

        /// The pencil of the answer in the words of the user, in the column of the icons, on the
        /// first line of a text whose top is top.
        private func pencil(firstLine text: TextBlock, top: CGFloat) -> DrawItem {
            let frame = iconFrame(left: markerLeft, firstLine: text, top: top)
            return .symbol(.edit, frame: frame, size: .medium, color: .textSecondary, rotation: 0)
        }
    }
#endif
