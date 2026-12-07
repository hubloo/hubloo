#if os(macOS)
    import AppKit

    /// ChartLayout lays out the body of a chart card: the axis, the plot, the labels under it and the
    /// legend.
    struct ChartLayout {
        let content: ChartCardContent
        let width: CGFloat
        let words: ChartWords
        let pinned: Int?
        let scale: ChartScale
        /// The point the legend gives the values of: the one pinned, else the last of a line chart.
        let shown: Int?

        /// The share of the width the ticks, a name at the end of a line or a label take at most,
        /// before they are cut.
        private static let tickShare: CGFloat = 0.3
        private static let nameShare: CGFloat = 0.25
        fileprivate static let labelShare: CGFloat = 0.25
        /// The share of its slot a group of bars takes.
        private static let groupShare: CGFloat = 0.75
        /// The height of the plot, in lines of its ticks: room for five ticks and the space between.
        private static let plotLines: CGFloat = 10

        init(_ content: ChartCardContent, width: CGFloat, locale: Locale, pinned: Int?) {
            self.content = content
            self.width = width
            self.pinned = pinned
            words = ChartWords(unit: content.unit, locale: locale)
            scale = ChartScale(content.series.flatMap(\.values), fromZero: content.kind == .bar)
            shown = pinned ?? (content.kind == .line ? content.labels.count - 1 : nil)
        }

        fileprivate var count: Int { content.labels.count }

        fileprivate func label(_ text: String, color: NativeColor = .textSecondary, share: CGFloat) -> TextBlock {
            TextBlock(
                NativeText.label(text, style: .subtitle, color: color), width: max(width * share, 1),
                maximumLines: 1, lineBreak: .byTruncatingTail, selectable: false)
        }

        func layout() -> RowLayout {
            var result = RowLayout(width: width, height: 0)
            let ticks = scale.ticks.map { tick in
                (value: tick, block: label(words.tick(tick, scale: scale), share: Self.tickShare))
            }
            let lineHeight = ticks.map(\.block.size.height).max() ?? 0
            let axis = ticks.map(\.block.size.width).max() ?? 0
            let names: [TextBlock?] = content.series.map { series in
                content.kind == .line && !series.name.isEmpty
                    ? label(series.name, color: .textPrimary, share: Self.nameShare) : nil
            }
            let namesWidth = names.compactMap { $0?.size.width }.max().map { $0 + Spacing.xs } ?? 0
            let left = axis + Spacing.s
            // The top tick stands half out of the plot, a little apart from the title.
            let plot = CGRect(
                x: left, y: Spacing.xxs + lineHeight / 2, width: max(width - namesWidth - left, 1),
                height: lineHeight * Self.plotLines)
            let geometry = ChartGeometry(kind: content.kind, count: count, plot: plot)

            for tick in ticks {
                let level = scale.y(tick.value, in: plot)
                let isBase = content.kind == .bar && tick.value == 0
                let line = CGRect(
                    x: plot.minX, y: level - Spacing.hairline / 2, width: plot.width, height: Spacing.hairline)
                result.items.append(.fill(line, radius: 0, color: isBase ? .strongFill : .fill))
                let origin = CGPoint(x: axis - tick.block.size.width, y: level - tick.block.size.height / 2)
                result.items.append(.text(tick.block, origin: origin, clip: nil))
            }
            switch content.kind {
            case .line: result.items += lines(geometry, names: names)
            case .bar: result.items += bars(geometry)
            }
            // The labels start under the bottom tick, which stands half out of the plot.
            var bottom = plot.maxY + lineHeight / 2 + Spacing.xxxs
            let labels = xLabels(geometry, top: bottom)
            result.items += labels.items
            bottom = labels.bottom
            result.hits = hits(geometry, top: plot.minY, bottom: bottom)
            let legend = legend(top: bottom + Spacing.xs)
            if !legend.items.isEmpty {
                result.items += legend.items
                bottom = legend.bottom
            }
            result.height = bottom
            return result
        }

        /// The lines, the dashed line of the point pinned, the dots of the point shown and the names
        /// at the ends of the lines.
        private func lines(_ geometry: ChartGeometry, names: [TextBlock?]) -> [DrawItem] {
            var items: [DrawItem] = []
            let plot = geometry.plot
            if let pinned {
                let path = CGMutablePath()
                path.move(to: CGPoint(x: geometry.x(pinned), y: plot.minY))
                path.addLine(to: CGPoint(x: geometry.x(pinned), y: plot.maxY))
                items.append(
                    .stroke(
                        RowPath(path), color: .textSecondary, width: Spacing.hairline,
                        dash: [Spacing.xxxs, Spacing.xxxs]))
            }
            for (index, series) in content.series.enumerated() where count > 1 {
                let path = CGMutablePath()
                for (point, value) in series.values.enumerated() {
                    let vertex = CGPoint(x: geometry.x(point), y: scale.y(value, in: plot))
                    if point == 0 { path.move(to: vertex) } else { path.addLine(to: vertex) }
                }
                let color = ChartCardContent.seriesColors[index]
                items.append(.stroke(RowPath(path), color: color, width: Spacing.xxxs, dash: []))
            }
            if let shown {
                for (index, series) in content.series.enumerated() {
                    let center = CGPoint(x: geometry.x(shown), y: scale.y(series.values[shown], in: plot))
                    // A ring of the grey of the card parts the dot from the lines it crosses.
                    let ring = Size.dot + Spacing.xxxs * 2
                    items.append(.fill(circle(center, ring), radius: ring / 2, color: .surfaceSecondary))
                    let color = ChartCardContent.seriesColors[index]
                    items.append(.fill(circle(center, Size.dot), radius: Size.dot / 2, color: color))
                }
            }
            items += endNames(names, plot: plot)
            return items
        }

        private func circle(_ center: CGPoint, _ side: CGFloat) -> CGRect {
            CGRect(x: center.x - side / 2, y: center.y - side / 2, width: side, height: side)
        }

        /// The name of each line after its end, moved apart where two ends meet, within the plot.
        private func endNames(_ names: [TextBlock?], plot: CGRect) -> [DrawItem] {
            var placed: [(block: TextBlock, top: CGFloat)] = []
            for (index, name) in names.enumerated() {
                guard let name, let last = content.series[index].values.last else { continue }
                placed.append((name, scale.y(last, in: plot) - name.size.height / 2))
            }
            placed.sort { $0.top < $1.top }
            for index in placed.indices.dropFirst() {
                let floor = placed[index - 1].top + placed[index - 1].block.size.height
                placed[index].top = max(placed[index].top, floor)
            }
            // Pushed past the bottom of the plot, they climb back from there.
            var ceiling = plot.maxY + (placed.last?.block.size.height ?? 0) / 2
            for index in placed.indices.reversed() {
                placed[index].top = min(placed[index].top, ceiling - placed[index].block.size.height)
                ceiling = placed[index].top
            }
            let left = plot.maxX + Spacing.xs
            return placed.map { .text($0.block, origin: CGPoint(x: left, y: $0.top), clip: nil) }
        }

        /// The bars of each label from zero, side by side in the order of the series, and the faint
        /// column behind those of the point pinned.
        private func bars(_ geometry: ChartGeometry) -> [DrawItem] {
            var items: [DrawItem] = []
            let plot = geometry.plot
            if let pinned {
                let column = CGRect(
                    x: geometry.x(pinned) - geometry.slot / 2, y: plot.minY, width: geometry.slot,
                    height: plot.height)
                items.append(.fill(column, radius: Radius.tight, color: .hoverFill))
            }
            let series = content.series.count
            let gap = series > 1 ? Spacing.xxxs : 0
            let room = geometry.slot * Self.groupShare - gap * CGFloat(series - 1)
            let bar = max(min(room / CGFloat(series), Spacing.xl), Spacing.hairline)
            let group = bar * CGFloat(series) + gap * CGFloat(series - 1)
            let zero = scale.y(0, in: plot)
            for point in 0..<count {
                var left = geometry.x(point) - group / 2
                for (index, values) in content.series.map(\.values).enumerated() {
                    let top = scale.y(values[point], in: plot)
                    let height = abs(top - zero)
                    if height >= Spacing.hairline / 2 {
                        let frame = CGRect(x: left, y: min(top, zero), width: bar, height: height)
                        let radius = min(Spacing.xxxs, bar / 2, height / 2)
                        items.append(.fill(frame, radius: radius, color: ChartCardContent.seriesColors[index]))
                    }
                    left += bar + gap
                }
            }
            return items
        }
    }

    extension ChartLayout {
        /// The labels under the plot, each centered on its point, as many as fit apart from each
        /// other, evenly from the first. A line chart keeps the last, the newest: it takes the step
        /// that reaches it when one up to twice as long does, else the place of the label before.
        fileprivate func xLabels(_ geometry: ChartGeometry, top: CGFloat) -> (items: [DrawItem], bottom: CGFloat) {
            let blocks = content.labels.map { label($0, share: Self.labelShare) }
            let room = (blocks.map(\.size.width).max() ?? 0) + Spacing.s
            var every = geometry.spacing > 0 ? max(1, Int((room / geometry.spacing).rounded(.up))) : 1
            if content.kind == .line, count > 1,
                let even = (every...(every * 2)).first(where: { (count - 1) % $0 == 0 })
            {
                every = even
            }
            var shown = Array(stride(from: 0, to: count, by: every))
            if content.kind == .line, let last = shown.last, last != count - 1 {
                if geometry.x(count - 1) - geometry.x(last) < room { shown.removeLast() }
                shown.append(count - 1)
            }
            let items: [DrawItem] = shown.map { index in
                let block = blocks[index]
                let left = min(max(geometry.x(index) - block.size.width / 2, 0), width - block.size.width)
                return .text(block, origin: CGPoint(x: left, y: top), clip: nil)
            }
            return (items, top + (blocks.map(\.size.height).max() ?? 0))
        }

        /// A hit per point, across the plot and its labels: its tooltip and its spoken text say the
        /// values of the point, and its click pins it.
        fileprivate func hits(_ geometry: ChartGeometry, top: CGFloat, bottom: CGFloat) -> [RowHit] {
            (0..<count).map { index in
                let left = index == 0 ? geometry.plot.minX : (geometry.x(index - 1) + geometry.x(index)) / 2
                let right =
                    index == count - 1 ? geometry.plot.maxX : (geometry.x(index) + geometry.x(index + 1)) / 2
                let frame = CGRect(x: left, y: top, width: max(right - left, 1), height: bottom - top)
                let label = content.labels[index]
                let values = words.values(at: index, of: content)
                return RowHit(
                    frame, action: .command(ConversationLayouts.chartPointCommand(index)),
                    label: AccessibilityText.sentence([label] + values), hoverFill: .hoverFill,
                    help: ([label] + values).joined(separator: "\n"))
            }
        }

        /// The legend: the label of the point shown, then a swatch per series, its name and its value
        /// at that point; nothing for one series without a point shown, which the title names.
        fileprivate func legend(top: CGFloat) -> (items: [DrawItem], bottom: CGFloat) {
            guard content.series.count > 1 || shown != nil else { return ([], top) }
            var entries: [LegendEntry] = []
            if let shown {
                let label = NativeText.label(content.labels[shown], style: .subtitle, color: .textSecondary)
                entries.append(LegendEntry(swatch: nil, text: label))
            }
            let single = content.series.count == 1
            for (index, series) in content.series.enumerated() {
                let text = NSMutableAttributedString()
                if !series.name.isEmpty {
                    text.append(NativeText.label(series.name, style: .subtitle, color: .textSecondary))
                }
                if let shown {
                    if text.length > 0 { text.append(NativeText.label(" ", style: .subtitle)) }
                    text.append(NativeText.label(words.value(series.values[shown]), style: .subtitle))
                }
                entries.append(LegendEntry(swatch: single ? nil : ChartCardContent.seriesColors[index], text: text))
            }
            return flow(entries, top: top)
        }

        /// The entries of the legend one after the other, wrapping to a new line where one does not
        /// fit, each swatch on the middle of the capitals of its text: a short line for a line
        /// chart, a square for a bar chart.
        private func flow(_ entries: [LegendEntry], top: CGFloat) -> (items: [DrawItem], bottom: CGFloat) {
            var items: [DrawItem] = []
            let swatch =
                content.kind == .line
                ? CGSize(width: Spacing.m, height: Spacing.xxxs) : CGSize(width: Size.dot, height: Size.dot)
            var cursor: CGFloat = 0
            var lineTop = top
            var lineBottom = top
            for entry in entries {
                let lead = entry.swatch == nil ? 0 : swatch.width + Spacing.xxs
                let block = TextBlock(
                    entry.text, width: max(width - lead, 1), maximumLines: 1, lineBreak: .byTruncatingTail)
                if cursor > 0, cursor + lead + block.size.width > width {
                    cursor = 0
                    lineTop = lineBottom + Spacing.xxxs
                }
                if let color = entry.swatch {
                    let middle = lineTop + block.firstBaseline - NativeFont.style(.subtitle).capHeight / 2
                    let frame = CGRect(
                        x: cursor, y: middle - swatch.height / 2, width: swatch.width, height: swatch.height)
                    items.append(.fill(frame, radius: min(swatch.height, swatch.width) / 2, color: color))
                }
                items.append(.text(block, origin: CGPoint(x: cursor + lead, y: lineTop), clip: nil))
                cursor += lead + block.size.width + Spacing.m
                lineBottom = max(lineBottom, lineTop + block.size.height)
            }
            return (items, lineBottom)
        }
    }

    /// LegendEntry is one entry of the legend of a chart: a text, after the swatch of its series
    /// when it names one.
    private struct LegendEntry {
        let swatch: NativeColor?
        let text: NSAttributedString
    }

    /// ChartGeometry is where the points of a chart stand across its plot: a line chart from one
    /// edge to the other, a dot's width in, a bar chart in the middle of equal slots.
    struct ChartGeometry {
        let kind: ChartKind
        let count: Int
        let plot: CGRect

        /// The width of the slot of a point of a bar chart.
        var slot: CGFloat { plot.width / CGFloat(max(count, 1)) }

        /// The distance between two points.
        var spacing: CGFloat {
            switch kind {
            case .line: count > 1 ? (plot.width - Size.dot * 2) / CGFloat(count - 1) : plot.width
            case .bar: slot
            }
        }

        /// The center of the point at index.
        func x(_ index: Int) -> CGFloat {
            switch kind {
            case .line: count > 1 ? plot.minX + Size.dot + spacing * CGFloat(index) : plot.midX
            case .bar: plot.minX + slot * (CGFloat(index) + 0.5)
            }
        }
    }
#endif
