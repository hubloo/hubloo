#if os(macOS)
    import AppKit

    /// DeckSlideDrawing lays out the content of one slide at a width, within the height of a slide,
    /// which bounds its image.
    struct DeckSlideDrawing {
        let slide: DeckCardContent.Slide
        /// The place of the slide in its deck, which names its blocks of code.
        let index: Int
        let width: CGFloat
        /// The height of the slide its content is meant to fit: an image is no taller.
        let height: CGFloat
        /// The size its texts are read at.
        let readingSize: ReadingSize

        /// The share of the height of a slide an image keeps at least, under a long text.
        private static let pictureShare: CGFloat = 0.4

        func layout() -> RowLayout {
            switch slide.layout {
            case .title: title()
            case .content: markdown(slide.markdown, width: width)
            case .twoColumns: columns()
            case .figures: stacked(figures())
            case .image: stacked(nil)
            }
        }

        /// The text of the slide, as a message lays it out.
        private func markdown(_ text: String, width: CGFloat) -> RowLayout {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return .empty(width: width) }
            return messageLayout.layout(RenderedMarkdown.render(trimmed), width: width)
        }

        /// How a message lays out a text of the slide. The commands of its blocks of code go to the
        /// card, which takes none of them.
        private var messageLayout: MarkdownLayout {
            MarkdownLayout(readingSize: readingSize, key: "card/deck/\(index)")
        }

        /// A title slide: its headings and its paragraphs centred, the paragraphs grey; another block
        /// as a message lays it out.
        private func title() -> RowLayout {
            let blocks = RenderedMarkdown.render(slide.markdown.trimmingCharacters(in: .whitespacesAndNewlines))
                .blocks
            var context = MarkdownContext(layout: messageLayout)
            var result = RowLayout(width: width, height: 0)
            var top: CGFloat = 0
            for (order, block) in blocks.enumerated() {
                if order > 0 { top += Spacing.s }
                let laid: RowLayout
                switch block {
                case .heading(let level, let text):
                    laid = MarkdownContext.text(
                        text, style: centred(.heading(level), color: .textPrimary), width: width)
                case .paragraph(let text):
                    laid = MarkdownContext.text(text, style: centred(.text, color: .textSecondary), width: width)
                default:
                    laid = context.block(block, width: width, depth: 0)
                }
                result.append(laid.offset(down: top))
                top += laid.height
            }
            result.height = top
            return result
        }

        private func centred(_ role: ReadingRole, color: NativeColor) -> NativeText.Style {
            NativeText.Style(role: role, readingSize: readingSize, color: color, alignment: .center)
        }

        /// The text on the left, the aside or the image on the right, two columns of one width, their
        /// first lines at one height: a heading of a message keeps a little room above it.
        private func columns() -> RowLayout {
            let gap = Spacing.xl
            let column = max((width - gap) / 2, 1)
            let left = markdown(slide.markdown, width: column)
            let right =
                if let picture = slide.picture {
                    self.picture(
                        picture, width: column, maximumHeight: max(height, column / ConversationLayouts.deckAspect))
                } else {
                    markdown(slide.aside ?? "", width: column)
                }
            let leftTop = Self.firstTop(left)
            let rightTop = Self.firstTop(right)
            let top = max(leftTop, rightTop)
            var result = RowLayout(
                width: width, height: max(left.height + top - leftTop, right.height + top - rightTop))
            result.append(left.offset(down: top - leftTop))
            result.append(right.offset(right: column + gap, down: top - rightTop))
            return result
        }

        /// Where the first thing a layout draws starts.
        private static func firstTop(_ layout: RowLayout) -> CGFloat {
            layout.items.map(\.frame.minY).min() ?? 0
        }

        /// The text on top, then what the layout adds under it: the figures given, or the image of
        /// the slide.
        private func stacked(_ below: RowLayout?) -> RowLayout {
            let text = markdown(slide.markdown, width: width)
            var top = text.height
            let gap = text.height > 0 ? Spacing.m : 0
            let added: RowLayout
            if let below {
                added = below
            } else if let picture = slide.picture {
                let room = max(height - top - gap, height * Self.pictureShare)
                added = self.picture(picture, width: width, maximumHeight: room)
            } else {
                added = .empty(width: width)
            }
            var result = text
            if added.height > 0 {
                top += gap
                result.append(added.offset(down: top))
                top += added.height
            }
            result.height = top
            return result
        }

        /// The figures side by side, each in a column of one width: the figure as large as the first
        /// heading of a message, what it counts in grey under it.
        private func figures() -> RowLayout {
            let figures = slide.figures
            guard !figures.isEmpty else { return .empty(width: width) }
            let gap = Spacing.l
            let count = CGFloat(figures.count)
            let column = max((width - gap * (count - 1)) / count, 1)
            let valueStyle = NativeText.Style(role: .heading(1), readingSize: readingSize)
            let labelStyle = NativeText.Style(role: .text, readingSize: readingSize, color: .textSecondary)
            var result = RowLayout(width: width, height: 0)
            for (order, figure) in figures.enumerated() {
                let left = CGFloat(order) * (column + gap)
                let value = TextBlock(NativeText.plain(figure.value, style: valueStyle), width: column)
                let label = TextBlock(NativeText.plain(figure.label, style: labelStyle), width: column)
                result.items.append(.text(value, origin: CGPoint(x: left, y: 0), clip: nil))
                let labelTop = value.size.height + Spacing.xxxs
                result.items.append(.text(label, origin: CGPoint(x: left, y: labelTop), clip: nil))
                result.height = max(result.height, labelTop + label.size.height)
            }
            return result
        }

        /// The image of the slide fit within width and maximumHeight, from the left: its pixels, the
        /// faint room it keeps while they come, or that room with the symbol of a photo once they
        /// could not be fetched.
        private func picture(_ picture: DeckCardContent.Picture, width: CGFloat, maximumHeight: CGFloat)
            -> RowLayout
        {
            let aspect = picture.image?.aspect ?? picture.aspect ?? ConversationLayouts.deckAspect
            let safe = aspect.isFinite && aspect > 0 ? aspect : ConversationLayouts.deckAspect
            var size = CGSize(width: width, height: width / safe)
            if size.height > maximumHeight, maximumHeight > 0 {
                size = CGSize(width: maximumHeight * safe, height: maximumHeight)
            }
            let frame = CGRect(origin: .zero, size: CGSize(width: size.width.rounded(), height: size.height.rounded()))
            var result = RowLayout(width: width, height: frame.height)
            if let image = picture.image {
                result.items.append(.image(image, frame: frame, radius: Radius.small, fit: .fit))
                return result
            }
            result.items.append(.fill(frame, radius: Radius.small, color: .fill))
            if picture.isMissing {
                let side = IconSize.large.slot
                let icon = CGRect(x: frame.midX - side / 2, y: frame.midY - side / 2, width: side, height: side)
                result.items.append(.symbol(.photo, frame: icon, size: .large, color: .textSecondary, rotation: 0))
            }
            return result
        }
    }
#endif
