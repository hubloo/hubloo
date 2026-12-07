#if os(macOS)
    import AppKit
    import Foundation

    /// SummaryLayout lays out the body of a summary card: its text, its facts, its images and what
    /// is left to do, one under the other.
    struct SummaryLayout {
        let content: SummaryCardContent
        /// Whether a long summary shows whole rather than its first lines.
        let showsAll: Bool
        let width: CGFloat
        let locale: Locale
        var words: SummaryWords { SummaryWords(locale: locale) }

        /// The share of the width the labels of the facts take at most, before they wrap.
        private static let labelShare: CGFloat = 0.4
        /// The most lines the caption of an image takes under it.
        private static let captionLines = 2
        /// The lines a long summary shows over its fold, as a table shows its rows.
        static let summaryLines = 8

        func layout() -> RowLayout {
            var result = RowLayout(width: width, height: 0)
            var spoken: [String] = []
            func add(_ part: RowLayout, saying: [String]) {
                guard part.height > 0 else { return }
                if result.height > 0 { result.height += Spacing.s }
                result.append(part.offset(down: result.height))
                result.height += part.height
                spoken += saying
            }
            let summary = content.summary.trimmingCharacters(in: .whitespacesAndNewlines)
            add(summaryText(summary), saying: [summary])
            let facts = facts()
            add(grid(facts), saying: facts.map { AccessibilityText.sentence([$0.label, $0.spoken]) })
            add(images(), saying: imagesSpoken())
            let followUps = content.followUps.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            add(self.followUps(followUps), saying: followUps.isEmpty ? [] : [words.followUpsLabel] + followUps)
            result.accessibilityLabel = spoken.filter { !$0.isEmpty }.joined(separator: "\n")
            return result
        }

        /// The summary of the agent, the reader selecting and copying it: whole, or its first
        /// summaryLines over the fold that shows the rest, as the transcript folds a long block.
        private func summaryText(_ summary: String) -> RowLayout {
            let whole = CardBody.text(summary, width: width)
            let line = TextBlock(NativeText.label("X", style: .text), width: width).size.height
            let total = line > 0 ? Int((whole.height / line).rounded()) : 0
            guard total > Self.summaryLines else { return whole }
            var result = whole
            if !showsAll {
                let block = TextBlock(
                    NativeText.label(summary, style: .text), width: width, maximumLines: Self.summaryLines,
                    lineBreak: .byTruncatingTail)
                result = RowLayout(
                    width: width, height: block.size.height, items: [.text(block, origin: .zero, clip: nil)])
            }
            let fold = CardBody.fold(
                shown: Self.summaryLines, total: total, unit: .lines, isOpen: showsAll,
                command: SummaryCardContent.foldCommand, width: width, locale: locale)
            result.append(fold.offset(down: result.height))
            result.height += fold.height
            return result
        }

        /// A fact of the card: its grey label, its value as drawn, and what VoiceOver says of it.
        private struct Fact {
            let label: String
            let value: NSAttributedString
            let spoken: String
        }

        /// The facts the card holds, in their order: the changes, the tests, the pull request.
        private func facts() -> [Fact] {
            var facts: [Fact] = []
            if let changes = content.changes, changes.files > 0 { facts.append(changesFact(changes)) }
            let tests = content.tests.map(words.tests) ?? []
            if !tests.isEmpty { facts.append(testsFact(tests)) }
            if let link = content.pullRequest {
                let value = CardBody.link(link.label, url: link.url, style: .text)
                facts.append(Fact(label: words.pullRequestLabel, value: value, spoken: link.label))
            }
            return facts
        }

        /// The changes: the files, then the lines added and removed, signed, in the colors of a
        /// diff.
        private func changesFact(_ changes: SummaryCardContent.Changes) -> Fact {
            let files = words.files(changes)
            let value = NSMutableAttributedString(attributedString: NativeText.label(files, style: .text))
            let counts = [
                changes.added > 0 ? (Format.added(changes.added, locale: locale), NativeColor.addition) : nil,
                changes.removed > 0 ? (Format.removed(changes.removed, locale: locale), NativeColor.removal) : nil,
            ].compactMap { $0 }
            for (text, color) in counts {
                value.append(NativeText.label("  ", style: .text))
                value.append(NativeText.label(text, style: .text, color: color))
            }
            let lines = AccessibilityText.diff(added: changes.added, removed: changes.removed, locale: locale)
            return Fact(label: words.changesLabel, value: value, spoken: AccessibilityText.sentence([files, lines]))
        }

        /// The tests: what passed, what failed in red, what was skipped, in a list of the reader.
        private func testsFact(_ counts: [(text: String, failed: Bool)]) -> Fact {
            let list = words.list(counts.map(\.text))
            let value = NSMutableAttributedString(attributedString: NativeText.label(list, style: .text))
            for count in counts where count.failed {
                let range = (list as NSString).range(of: count.text)
                if range.location != NSNotFound {
                    value.addAttribute(.foregroundColor, value: NativeColor.danger.nsColor, range: range)
                }
            }
            return Fact(label: words.testsLabel, value: value, spoken: list)
        }

        /// The facts as the Get Info of the Finder: the grey labels in a column as wide as the
        /// widest, the values after it on their first baseline.
        private func grid(_ facts: [Fact]) -> RowLayout {
            var result = RowLayout(width: width, height: 0)
            guard !facts.isEmpty else { return result }
            let gap = Spacing.m
            let keys = facts.map {
                TextBlock(
                    NativeText.label($0.label, style: .text, color: .textSecondary),
                    width: max(width * Self.labelShare, 1))
            }
            let column = keys.map(\.usedWidth).max() ?? 0
            var top: CGFloat = 0
            for (index, fact) in facts.enumerated() {
                if index > 0 { top += Spacing.xxxs }
                let key = keys[index]
                let value = TextBlock(fact.value, width: max(width - column - gap, 1))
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

        /// The thumbnails of the images in lines no wider than the body, each over its caption: the
        /// image filling a box of its shape, a faint box while it comes, with the symbol of a photo
        /// when it will not. The thumbnails of a line stand on one bottom, as those of a message do,
        /// so their captions start on one line.
        private func images() -> RowLayout {
            var result = RowLayout(width: width, height: 0)
            let gap = Spacing.s
            var lines: [[(index: Int, size: CGSize)]] = []
            var lineWidth: CGFloat = 0
            for (index, shown) in content.images.enumerated() {
                // The size of the thumbnail of a message, no wider than the body.
                let aspect = shown.image?.aspect ?? shown.aspect ?? Size.messageImageWidth / Size.messageImageHeight
                let fitted = ConversationLayouts.messageImageSize(aspect: aspect)
                let size = CGSize(width: min(fitted.width, width), height: fitted.height)
                if let last = lines.indices.last, lineWidth + gap + size.width <= width {
                    lines[last].append((index, size))
                    lineWidth += gap + size.width
                } else {
                    lines.append([(index, size)])
                    lineWidth = size.width
                }
            }
            for line in lines {
                if result.height > 0 { result.height += gap }
                let bottom = line.map(\.size.height).max() ?? 0
                var left: CGFloat = 0
                var lineHeight: CGFloat = 0
                for (index, size) in line {
                    let tile = self.tile(at: index, size: size)
                    result.append(tile.offset(right: left, down: result.height + bottom - size.height))
                    left += size.width + gap
                    lineHeight = max(lineHeight, bottom - size.height + tile.height)
                }
                result.height += lineHeight
            }
            return result
        }

        /// The thumbnail of the image at index, of size, and its caption under it, as wide as the
        /// thumbnail. A click on an image that comes, or came, shows it in Quick Look.
        private func tile(at index: Int, size: CGSize) -> RowLayout {
            let shown = content.images[index]
            let frame = CGRect(origin: .zero, size: size)
            var result = RowLayout(width: size.width, height: size.height)
            if let image = shown.image {
                result.items.append(.image(image, frame: frame, radius: Radius.small, fit: .fill))
            } else {
                result.items.append(.fill(frame, radius: Radius.small, color: .fill))
                if shown.isMissing {
                    let side = IconSize.large.slot
                    let icon = CGRect(x: frame.midX - side / 2, y: frame.midY - side / 2, width: side, height: side)
                    result.items.append(
                        .symbol(.photo, frame: icon, size: .large, color: .textSecondary, rotation: 0))
                }
            }
            if !shown.isMissing {
                let command = SummaryCardContent.imageCommand(index)
                result.hits.append(
                    RowHit(frame, action: .command(command), label: words.openImage(index + 1), radius: Radius.small))
            }
            if let caption = caption(of: shown) {
                let block = TextBlock(
                    NativeText.label(caption, style: .subtitle, color: .textSecondary), width: size.width,
                    maximumLines: Self.captionLines, lineBreak: .byTruncatingTail)
                result.items.append(.text(block, origin: CGPoint(x: 0, y: size.height + Spacing.xxs), clip: nil))
                result.height += Spacing.xxs + block.size.height
            }
            return result
        }

        /// The caption of an image without the blanks around it, nil when nothing is left.
        private func caption(of shown: SummaryCardContent.Image) -> String? {
            guard let caption = shown.caption?.trimmingCharacters(in: .whitespacesAndNewlines), !caption.isEmpty
            else { return nil }
            return caption
        }

        /// What VoiceOver says of the images: how many, then their captions.
        private func imagesSpoken() -> [String] {
            guard !content.images.isEmpty else { return [] }
            let count = AccessibilityText.images(content.images.count, locale: locale)
            return [count] + content.images.compactMap(caption)
        }

        /// What is left to do: a grey heading, then each item after the box of a task, as the tasks
        /// of a message.
        private func followUps(_ items: [String]) -> RowLayout {
            var result = RowLayout(width: width, height: 0)
            guard !items.isEmpty else { return result }
            let heading = TextBlock(
                NativeText.label(words.followUpsLabel, style: .text, color: .textSecondary), width: width,
                selectable: false)
            result.items.append(.text(heading, origin: .zero, clip: nil))
            var top = heading.size.height + Spacing.xxxs
            let font = NativeFont.style(.text)
            let side = font.pointSize + Spacing.xxs
            let textLeft = side + Spacing.xs
            for (index, item) in items.enumerated() {
                if index > 0 { top += Spacing.xxxs }
                let block = TextBlock(NativeText.label(item, style: .text), width: max(width - textLeft, 1))
                let baseline = top + block.firstBaseline
                let box = CGRect(
                    x: 0, y: baseline - font.ascender, width: side, height: font.ascender - font.descender)
                result.items.append(
                    .symbol(.taskPending, frame: box, size: .medium, color: .textSecondary, rotation: 0))
                result.items.append(.text(block, origin: CGPoint(x: textLeft, y: top), clip: nil))
                top += block.size.height
            }
            result.height = top
            return result
        }
    }
#endif
