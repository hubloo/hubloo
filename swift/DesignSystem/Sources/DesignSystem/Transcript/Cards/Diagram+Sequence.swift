#if os(macOS)
    import AppKit

    /// SequenceLayout lays out the body of a sequence diagram card: its participants in columns, a
    /// box or a figure on top of a dashed lifeline each, then its steps from top to bottom, a
    /// message an arrow from a lifeline to another under its text, a message to itself a loop, a
    /// note an outlined text beside or over its lifelines. The columns stand as far apart as their
    /// texts need; for a diagram too wide even in the smaller style, they share the width evenly and
    /// the texts wrap between them.
    struct SequenceLayout {
        let sequence: DiagramCardContent.SequenceDiagram
        let width: CGFloat

        init(_ sequence: DiagramCardContent.SequenceDiagram, width: CGFloat) {
            self.sequence = sequence
            self.width = width
        }

        func layout() -> RowLayout {
            for isCompact in [false, true] {
                let drawing = SequenceDrawing(sequence, ink: DiagramInk(isCompact: isCompact), fit: nil).drawing()
                if drawing.size.width <= width { return drawing.layout(width: width) }
            }
            return SequenceDrawing(sequence, ink: DiagramInk(isCompact: true), fit: width).drawing().layout(
                width: width)
        }
    }

    /// SequenceDrawing draws a sequence diagram in an ink: its columns as far apart as its texts
    /// need, or, given a width to fit, evenly across it.
    private struct SequenceDrawing {
        let participants: [DiagramCardContent.Participant]
        let steps: [DiagramCardContent.Step]
        let ink: DiagramInk
        let fit: CGFloat?

        /// The width of the loop of a message to itself.
        private var loopWidth: CGFloat { Spacing.l }

        init(_ sequence: DiagramCardContent.SequenceDiagram, ink: DiagramInk, fit: CGFloat?) {
            participants = sequence.participants
            let count = sequence.participants.count
            steps = sequence.steps.filter { step in
                switch step {
                case .message(let message):
                    (0..<count).contains(message.sender) && (0..<count).contains(message.receiver)
                case .note(let note): (0..<count).contains(note.first) && (0..<count).contains(note.last)
                }
            }
            self.ink = ink
            self.fit = fit
        }

        func drawing() -> DiagramDrawing {
            guard !participants.isEmpty else { return DiagramDrawing(items: [], size: .zero) }
            // Fitted, the last column keeps room on its right for what a message to itself or a note
            // writes there.
            let reserve = fit.map { hasRightRoom ? $0 * 0.2 : 0 } ?? 0
            let even = fit.map { fit in
                max((fit - reserve - Spacing.s) / CGFloat(participants.count), 1)
            }
            let headerWidth = even.map { $0 - ink.padding.width * 2 - Spacing.xxs } ?? (ink.isCompact ? 100 : 130)
            let headers = participants.map { Header($0, ink: ink, maxWidth: headerWidth) }
            let boxHeight = headers.filter { !$0.isActor }.map(\.size.height).max() ?? 0
            let headerHeight = max(boxHeight, headers.map(\.size.height).max() ?? 0)
            let centers: [CGFloat]
            let texts: [TextBlock?]
            if let even {
                centers = participants.indices.map { even / 2 + CGFloat($0) * even }
                texts = steps.map {
                    text(of: $0, maxWidth: room(for: $0, centers: centers, even: even, reserve: reserve))
                }
            } else {
                texts = steps.map { text(of: $0, maxWidth: ink.isCompact ? 160 : 200) }
                centers = columns(headers: headers, texts: texts)
            }
            var items: [DrawItem] = []
            var rows: [DrawItem] = []
            var top = headerHeight + Spacing.m
            for (step, text) in zip(steps, texts) {
                let laid = row(step, text: text, top: top, centers: centers)
                rows += laid.items
                top = laid.bottom + Spacing.m
            }
            let bottom = top - Spacing.m + Spacing.xs
            for center in centers {
                let path = CGMutablePath()
                path.addLines(between: [CGPoint(x: center, y: headerHeight), CGPoint(x: center, y: bottom)])
                items.append(
                    .stroke(
                        RowPath(path), color: DiagramInk.quiet, width: Spacing.hairline,
                        dash: [Spacing.xxxs, Spacing.xxxs]))
            }
            items += rows
            for (header, center) in zip(headers, centers) {
                items += header.items(center: center, bottom: headerHeight, boxHeight: boxHeight)
            }
            let bounds = items.reduce(CGRect.null) { $0.union($1.frame) }
            return DiagramDrawing(
                items: items.map { $0.offset(right: -bounds.minX, down: -bounds.minY) }, size: bounds.size)
        }

        /// The text of a step, wrapped at maxWidth; nil for a message without one.
        private func text(of step: DiagramCardContent.Step, maxWidth: CGFloat) -> TextBlock? {
            switch step {
            case .message(let message):
                guard let text = message.text, !text.isEmpty else { return nil }
                return ink.lineLabel(text, maxWidth: maxWidth, color: .textPrimary)
            case .note(let note):
                return ink.lineLabel(note.text, maxWidth: maxWidth - Spacing.s * 2)
            }
        }

        /// Whether the last participant writes on its right: a message to itself or a note.
        private var hasRightRoom: Bool {
            let last = participants.count - 1
            return steps.contains { step in
                switch step {
                case .message(let message): message.sender == last && message.receiver == last
                case .note(let note): note.place == .right && note.first == last
                }
            }
        }

        /// The room the text of a step has between columns even apart, the last keeping reserve on
        /// its right.
        private func room(
            for step: DiagramCardContent.Step, centers: [CGFloat], even: CGFloat, reserve: CGFloat
        ) -> CGFloat {
            let isLast: (Int) -> Bool = { $0 == centers.count - 1 }
            switch step {
            case .message(let message) where message.sender == message.receiver:
                return (isLast(message.sender) ? even / 2 + reserve : even) - loopWidth - Spacing.xs - Spacing.xxs
            case .message(let message):
                return abs(centers[message.receiver] - centers[message.sender]) - Spacing.s * 2
            case .note(let note) where note.place == .over:
                return centers[note.last] - centers[note.first] + even - Spacing.s * 3
            case .note(let note) where note.place == .right && isLast(note.first):
                return even / 2 + reserve - Spacing.s * 2
            case .note:
                return even - Spacing.s * 2
            }
        }

        /// The center of each column, as far apart as the headers, the texts of the messages
        /// between them and the notes beside them need.
        private func columns(headers: [Header], texts: [TextBlock?]) -> [CGFloat] {
            let count = participants.count
            let halves = headers.map { $0.size.width / 2 }
            var gaps = (0..<max(count - 1, 0)).map { halves[$0] + halves[$0 + 1] + Spacing.l }
            var left = halves[0]
            var spans: [(range: Range<Int>, need: CGFloat)] = []
            for (step, text) in zip(steps, texts) {
                switch need(of: step, textWidth: text?.size.width ?? 0) {
                case .between(let first, let last, let need) where last < count: spans.append((first..<last, need))
                case .between: break
                case .left(let need): left = max(left, need)
                }
            }
            // The messages between neighbors first, so that a longer one takes only what it lacks.
            for span in spans.sorted(by: { $0.range.count < $1.range.count }) {
                let have = gaps[span.range].reduce(0, +)
                guard have < span.need, !span.range.isEmpty else { continue }
                let extra = (span.need - have) / CGFloat(span.range.count)
                for index in span.range { gaps[index] += extra }
            }
            var centers = [left]
            for gap in gaps { centers.append((centers.last ?? 0) + gap) }
            return centers
        }

        /// Need is the room the text of a step needs: between the columns first and last, or on
        /// the left of the first column.
        private enum Need {
            case between(first: Int, last: Int, need: CGFloat)
            case left(CGFloat)
        }

        /// The room the text of a step textWidth wide needs.
        private func need(of step: DiagramCardContent.Step, textWidth: CGFloat) -> Need {
            switch step {
            case .message(let message) where message.sender == message.receiver:
                return .between(
                    first: message.sender, last: message.sender + 1,
                    need: loopWidth + Spacing.xs + textWidth + Spacing.s)
            case .message(let message):
                let need = max(textWidth + Spacing.s * 2, DiagramInk.headLength * 3)
                return .between(
                    first: min(message.sender, message.receiver), last: max(message.sender, message.receiver),
                    need: need)
            case .note(let note):
                let need = textWidth + Spacing.s * 3
                switch note.place {
                case .right: return .between(first: note.first, last: note.first + 1, need: need + Spacing.s)
                case .left where note.first == 0: return .left(need)
                case .left: return .between(first: note.first - 1, last: note.first, need: need + Spacing.s)
                case .over: return .left(note.first == 0 ? need / 2 : 0)
                }
            }
        }

        /// The items of a step whose top is top, and its bottom.
        private func row(
            _ step: DiagramCardContent.Step, text: TextBlock?, top: CGFloat, centers: [CGFloat]
        ) -> (items: [DrawItem], bottom: CGFloat) {
            switch step {
            case .message(let message) where message.sender == message.receiver:
                return loop(message, text: text, top: top, center: centers[message.sender])
            case .message(let message):
                let start = centers[message.sender]
                let end = centers[message.receiver]
                var items: [DrawItem] = []
                var lineY = top + Spacing.xxs
                if let text {
                    let origin = CGPoint(x: ((start + end) / 2 - text.size.width / 2).rounded(), y: top)
                    items.append(.text(text, origin: origin, clip: nil))
                    lineY = top + text.size.height + Spacing.xxs
                }
                items += arrow(from: CGPoint(x: start, y: lineY), to: CGPoint(x: end, y: lineY), message: message)
                return (items, lineY)
            case .note(let note):
                guard let text else { return ([], top) }
                let padding = CGSize(width: Spacing.s, height: Spacing.xxs)
                let size = CGSize(
                    width: text.size.width + padding.width * 2, height: text.size.height + padding.height * 2)
                let first = centers[note.first]
                let last = centers[note.last]
                let frame: CGRect =
                    switch note.place {
                    case .over:
                        CGRect(
                            x: (first + last) / 2 - max(size.width, last - first + Spacing.l * 2) / 2, y: top,
                            width: max(size.width, last - first + Spacing.l * 2), height: size.height)
                    case .right: CGRect(x: first + Spacing.s, y: top, width: size.width, height: size.height)
                    case .left:
                        CGRect(x: first - Spacing.s - size.width, y: top, width: size.width, height: size.height)
                    }
                let box = frame.integral
                let origin = CGPoint(x: (box.midX - text.size.width / 2).rounded(), y: box.minY + padding.height)
                return (
                    [
                        .fill(box, radius: Spacing.xxs, color: DiagramInk.mask),
                        .stroke(
                            RowPath(DiagramShape.rectangle.outline(in: box)), color: DiagramInk.quiet,
                            width: Spacing.hairline, dash: []),
                        .text(text, origin: origin, clip: nil),
                    ], box.maxY
                )
            }
        }

        /// A message from a lifeline to another at the height of from and to, and its heads.
        private func arrow(from start: CGPoint, to end: CGPoint, message: DiagramCardContent.Message) -> [DrawItem] {
            let heads = DiagramInk.heads(message.arrow)
            let direction = CGVector(dx: end.x >= start.x ? 1 : -1, dy: 0)
            let back = CGVector(dx: -direction.dx, dy: 0)
            let path = CGMutablePath()
            path.addLines(between: [
                start.moved(direction, by: heads.start?.room ?? 0), end.moved(back, by: heads.end?.room ?? 0),
            ])
            var items = [DiagramInk.line(path, message.line)]
            if let head = heads.end { items.append(DiagramInk.head(head, tip: end, direction: direction)) }
            if let head = heads.start { items.append(DiagramInk.head(head, tip: start, direction: back)) }
            return items
        }

        /// A message of a participant to itself: a loop out of its lifeline and back, its text on
        /// the right of the loop.
        private func loop(
            _ message: DiagramCardContent.Message, text: TextBlock?, top: CGFloat, center: CGFloat
        ) -> (items: [DrawItem], bottom: CGFloat) {
            let height = Spacing.m
            let textHeight = text?.size.height ?? 0
            let loopTop = top + max((textHeight - height) / 2, 0) + Spacing.xxs
            let loopBottom = loopTop + height
            let heads = DiagramInk.heads(message.arrow)
            let start = CGPoint(x: center, y: loopTop)
            let end = CGPoint(x: center, y: loopBottom)
            let path = CGMutablePath()
            path.addLines(between: [
                start.moved(CGVector(dx: 1, dy: 0), by: heads.start?.room ?? 0),
                CGPoint(x: center + loopWidth, y: loopTop), CGPoint(x: center + loopWidth, y: loopBottom),
                end.moved(CGVector(dx: 1, dy: 0), by: heads.end?.room ?? 0),
            ])
            var items = [DiagramInk.line(path, message.line)]
            let back = CGVector(dx: -1, dy: 0)
            if let head = heads.end { items.append(DiagramInk.head(head, tip: end, direction: back)) }
            if let head = heads.start { items.append(DiagramInk.head(head, tip: start, direction: back)) }
            var bottom = loopBottom
            if let text {
                let origin = CGPoint(
                    x: center + loopWidth + Spacing.xs, y: ((loopTop + loopBottom) / 2 - textHeight / 2).rounded())
                items.append(.text(text, origin: origin, clip: nil))
                bottom = max(bottom, origin.y + textHeight)
            }
            return (items, bottom)
        }
    }

    /// Header is the head of the column of a participant: its name in a box, or under a figure for
    /// a person.
    private struct Header {
        let label: TextBlock
        let isActor: Bool
        let isHighlighted: Bool
        let padding: CGSize
        let size: CGSize

        /// The height of the figure of a person, and its width.
        private static var figure: CGSize { CGSize(width: Spacing.m, height: Spacing.xl - Spacing.xxxs) }

        init(_ participant: DiagramCardContent.Participant, ink: DiagramInk, maxWidth: CGFloat) {
            label = ink.label(participant.label, isHighlighted: participant.isHighlighted, maxWidth: maxWidth)
            isActor = participant.isActor
            isHighlighted = participant.isHighlighted
            padding = ink.padding
            size =
                participant.isActor
                ? CGSize(
                    width: max(label.size.width, Self.figure.width),
                    height: Self.figure.height + Spacing.xxs + label.size.height + padding.height)
                : CGSize(width: label.size.width + padding.width * 2, height: label.size.height + padding.height * 2)
        }

        /// The header standing on bottom, centered on center; a box as high as boxHeight.
        func items(center: CGFloat, bottom: CGFloat, boxHeight: CGFloat) -> [DrawItem] {
            if isActor {
                // The name of a person on the line of the names in the boxes.
                let labelTop = bottom - padding.height - label.size.height
                let figure = Self.figure
                let top = labelTop - Spacing.xxs - figure.height
                let head = figure.width * 2 / 3
                let path = CGMutablePath()
                path.addEllipse(in: CGRect(x: center - head / 2, y: top, width: head, height: head))
                let neck = top + head
                let hip = neck + figure.height / 3
                path.addLines(between: [CGPoint(x: center, y: neck), CGPoint(x: center, y: hip)])
                path.addLines(between: [
                    CGPoint(x: center - figure.width / 2, y: neck + Spacing.xxs),
                    CGPoint(x: center + figure.width / 2, y: neck + Spacing.xxs),
                ])
                path.addLines(between: [
                    CGPoint(x: center - figure.width / 2.5, y: top + figure.height), CGPoint(x: center, y: hip),
                    CGPoint(x: center + figure.width / 2.5, y: top + figure.height),
                ])
                let origin = CGPoint(x: (center - label.size.width / 2).rounded(), y: labelTop)
                return [
                    DiagramInk.outline(path, isHighlighted: isHighlighted),
                    .text(label, origin: origin, clip: nil),
                ]
            }
            let box = CGRect(x: center - size.width / 2, y: bottom - boxHeight, width: size.width, height: boxHeight)
                .integral
            let origin = CGPoint(
                x: (center - label.size.width / 2).rounded(), y: (box.midY - label.size.height / 2).rounded())
            return [
                DiagramInk.outline(DiagramShape.rectangle.outline(in: box), isHighlighted: isHighlighted),
                .text(label, origin: origin, clip: nil),
            ]
        }
    }
#endif
