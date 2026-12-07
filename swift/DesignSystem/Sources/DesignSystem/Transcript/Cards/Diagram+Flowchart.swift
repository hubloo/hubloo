#if os(macOS)
    import AppKit

    extension DiagramDirection {
        /// Whether the ranks run from top to bottom or the other way.
        var isVertical: Bool { self == .topBottom || self == .bottomTop }

        /// The direction a quarter turn away, for a flowchart too wide as it is written: the ranks
        /// of a flowchart running right run down, and those running down run right.
        var turned: DiagramDirection {
            switch self {
            case .topBottom: .leftRight
            case .bottomTop: .rightLeft
            case .leftRight: .topBottom
            case .rightLeft: .bottomTop
            }
        }

        /// The sides where a line leaves the node above it in the ranks, and reaches the one below.
        var sides: (leave: DiagramSide, reach: DiagramSide) {
            switch self {
            case .topBottom: (.bottom, .top)
            case .bottomTop: (.top, .bottom)
            case .leftRight: (.right, .left)
            case .rightLeft: (.left, .right)
            }
        }
    }

    /// DiagramDrawing is a diagram drawn at its own size, which the body centers in its width.
    struct DiagramDrawing {
        var items: [DrawItem]
        var size: CGSize

        func layout(width: CGFloat) -> RowLayout {
            let left = max(((width - size.width) / 2).rounded(), 0)
            return RowLayout(width: width, height: size.height.rounded(.up), items: items).offset(right: left)
        }
    }

    /// FlowchartLayout draws a flowchart in a direction and an ink: its nodes in ranks
    /// (`DiagramRanks`), its edges curves from a node to the next, through a point in each rank
    /// between, leaving and reaching the sides facing the ranks, spread along them. An edge from a
    /// node to itself loops beside it.
    struct FlowchartLayout {
        let nodes: [DiagramCardContent.Node]
        let edges: [DiagramCardContent.Edge]
        let direction: DiagramDirection
        let ink: DiagramInk

        /// The flowchart laid out the first way it fits width: in its direction at the reading
        /// size, turned, then both in the smaller style; the narrowest way when none fits.
        static func best(_ flowchart: DiagramCardContent.Flowchart, width: CGFloat) -> RowLayout {
            var narrowest: DiagramDrawing?
            for isCompact in [false, true] {
                for direction in [flowchart.direction, flowchart.direction.turned] {
                    let drawing = FlowchartLayout(
                        flowchart, direction: direction, ink: DiagramInk(isCompact: isCompact)
                    )
                    .drawing()
                    if drawing.size.width <= width { return drawing.layout(width: width) }
                    if drawing.size.width < narrowest?.size.width ?? .infinity { narrowest = drawing }
                }
            }
            return narrowest?.layout(width: width) ?? .empty(width: width)
        }

        init(_ flowchart: DiagramCardContent.Flowchart, direction: DiagramDirection, ink: DiagramInk) {
            nodes = flowchart.nodes
            edges = flowchart.edges.filter {
                flowchart.nodes.indices.contains($0.source) && flowchart.nodes.indices.contains($0.target)
            }
            self.direction = direction
            self.ink = ink
        }

        /// The gap between two nodes of a rank.
        private var gap: CGFloat {
            switch (direction.isVertical, ink.isCompact) {
            case (true, false): Spacing.l
            case (true, true), (false, false): Spacing.m
            case (false, true): Spacing.s
            }
        }

        /// The least gap from a rank to the next, where the lines and their heads run.
        private var rankGap: CGFloat { direction.isVertical ? Spacing.xl : Spacing.xl + Spacing.s }

        /// How much farther each loop of a node reaches out of it than the one before.
        private var loopStep: CGFloat { Spacing.m }

        /// The widest the label of a node of shape grows before it wraps.
        private func labelWidth(_ shape: DiagramShape) -> CGFloat {
            let base: CGFloat = ink.isCompact ? 110 : 150
            switch shape {
            case .diamond, .circle: return base * 0.65
            default: return base
            }
        }

        /// The widest the label of an edge grows before it wraps: narrower across the ranks
        /// running sideways, as it sits in the gap between them.
        private var edgeLabelWidth: CGFloat {
            direction.isVertical ? (ink.isCompact ? 110 : 140) : (ink.isCompact ? 80 : 100)
        }

        func drawing() -> DiagramDrawing {
            let labels = nodes.map {
                ink.label($0.label, isHighlighted: $0.isHighlighted, maxWidth: labelWidth($0.shape))
            }
            let sizes = zip(nodes, labels).map { $0.shape.size(around: $1.size, padding: ink.padding) }
            let edgeLabels = edges.map { edge in
                edge.label.flatMap { $0.isEmpty ? nil : ink.lineLabel($0, maxWidth: edgeLabelWidth) }
            }
            let loops = Loops(
                edges: edges, labels: edgeLabels, count: nodes.count, step: loopStep, isVertical: direction.isVertical)
            let vertical = direction.isVertical
            let abstract = sizes.indices.map { index in
                let size = sizes[index]
                return vertical
                    ? CGSize(width: size.width + loops.room[index], height: size.height)
                    : CGSize(width: size.height + loops.room[index], height: size.width)
            }
            let ranks = DiagramRanks(
                sizes: abstract, links: links(labels: edgeLabels), gap: gap, rankGap: rankGap, lane: Spacing.s)
            let extent = ranks.size
            let frames = sizes.indices.map { index in
                var center = place(ranks.centers[index], extent: extent)
                if vertical { center.x -= loops.room[index] / 2 } else { center.y -= loops.room[index] / 2 }
                let size = sizes[index]
                return CGRect(
                    x: center.x - size.width / 2, y: center.y - size.height / 2, width: size.width, height: size.height
                )
                .integral
            }
            let routes = self.routes(ranks.paths, frames: frames, extent: extent)
            let (lines, lineLabels) = edgeItems(routes: routes, labels: edgeLabels)
            let shapes = nodeItems(frames: frames, labels: labels)
            let items = lines + loops.items(frames: frames, edges: edges) + lineLabels + shapes
            let size = vertical ? extent : CGSize(width: extent.height, height: extent.width)
            let bounds = items.reduce(CGRect(origin: .zero, size: size)) { $0.union($1.frame) }
            return DiagramDrawing(
                items: items.map { $0.offset(right: -bounds.minX, down: -bounds.minY) }, size: bounds.size)
        }

        /// The links the ranks lay out: an edge each, with the room its label takes between two ranks.
        private func links(labels: [TextBlock?]) -> [DiagramRanks.Link] {
            edges.indices.map { index in
                let edge = edges[index]
                let room = labels[index].map {
                    (direction.isVertical ? $0.size.height : $0.size.width) + DiagramInk.headLength * 2
                        + Spacing.xxs * 2
                }
                return DiagramRanks.Link(source: edge.source, target: edge.target, room: room ?? 0)
            }
        }

        /// The lines of the edges along their routes, and apart, their labels over them.
        private func edgeItems(routes: [Route?], labels: [TextBlock?]) -> (lines: [DrawItem], labels: [DrawItem]) {
            var lines: [DrawItem] = []
            var labelItems: [DrawItem] = []
            for (index, edge) in edges.enumerated() {
                guard let route = routes[index] else { continue }
                lines += line(route.points, edge: edge)
                if let label = labels[index] {
                    let segment = route.labelSegment
                    let middle = CGPoint(
                        x: (route.points[segment].x + route.points[segment + 1].x) / 2,
                        y: (route.points[segment].y + route.points[segment + 1].y) / 2)
                    labelItems += DiagramInk.masked(label, center: middle)
                }
            }
            return (lines, labelItems)
        }

        /// The outlines of the nodes in frames, and their labels in them.
        private func nodeItems(frames: [CGRect], labels: [TextBlock]) -> [DrawItem] {
            nodes.indices.flatMap { index -> [DrawItem] in
                let node = nodes[index]
                let frame = frames[index]
                let center = node.shape.labelCenter(in: frame)
                let label = labels[index]
                let origin = CGPoint(
                    x: (center.x - label.size.width / 2).rounded(), y: (center.y - label.size.height / 2).rounded())
                return [
                    DiagramInk.outline(node.shape.outline(in: frame), isHighlighted: node.isHighlighted),
                    .text(label, origin: origin, clip: nil),
                ]
            }
        }

        /// A point of the layout running down, where it stands in the direction of the flowchart.
        private func place(_ point: CGPoint, extent: CGSize) -> CGPoint {
            switch direction {
            case .topBottom: point
            case .bottomTop: CGPoint(x: point.x, y: extent.height - point.y)
            case .leftRight: CGPoint(x: point.y, y: point.x)
            case .rightLeft: CGPoint(x: extent.height - point.y, y: point.x)
            }
        }

        /// Route is where an edge runs, from its source to its target: the points of its curve, its
        /// ends on the sides of its nodes, and the segment its label stands on.
        struct Route {
            var points: [CGPoint]
            var labelSegment: Int
        }

        /// The route of each edge; nil for a loop. The lines leaving or reaching a side spread along
        /// it in the order of where they come from, so that they do not cross at the node.
        private func routes(_ paths: [DiagramRanks.Path], frames: [CGRect], extent: CGSize) -> [Route?] {
            let sides = direction.sides
            var points = paths.map { $0.points.map { place($0, extent: extent) } }
            // The ends on each side of a node, keyed by the node and whether the lines leave it there.
            var ends: [Int: [End]] = [:]
            for (index, path) in paths.enumerated() where path.points.count >= 2 {
                let line = points[index]
                let edge = edges[index]
                let (upper, lower) = path.isReversed ? (edge.target, edge.source) : (edge.source, edge.target)
                ends[upper * 2, default: []].append(End(edge: index, isFirst: true, across: across(line[1])))
                ends[lower * 2 + 1, default: []]
                    .append(End(edge: index, isFirst: false, across: across(line[line.count - 2])))
            }
            for (slot, list) in ends {
                let node = slot / 2
                let side = slot.isMultiple(of: 2) ? sides.leave : sides.reach
                let frame = frames[node]
                let reach = nodes[node].shape.reach(on: side, in: frame)
                let step = list.count > 1 ? min(Spacing.m, reach * 2 / CGFloat(list.count - 1)) : 0
                for (rank, end) in list.sorted(by: { $0.across < $1.across }).enumerated() {
                    let offset = (CGFloat(rank) - CGFloat(list.count - 1) / 2) * step
                    let port = nodes[node].shape.port(on: side, offset: offset, in: frame)
                    if end.isFirst {
                        points[end.edge][0] = port
                    } else {
                        points[end.edge][points[end.edge].count - 1] = port
                    }
                }
            }
            return paths.indices.map { index in
                guard paths[index].points.count >= 2 else { return nil }
                let isReversed = paths[index].isReversed
                let route = isReversed ? Array(points[index].reversed()) : points[index]
                return Route(points: route, labelSegment: isReversed ? route.count - 2 : 0)
            }
        }

        /// End is an end of a line on a side of a node: its edge, whether it is the first point of its
        /// path, and where the point next to it stands across the ranks.
        private struct End {
            var edge: Int
            var isFirst: Bool
            var across: CGFloat
        }

        /// Where a point stands across the ranks.
        private func across(_ point: CGPoint) -> CGFloat {
            direction.isVertical ? point.x : point.y
        }

        /// The line of an edge through points, a curve leaving and reaching each point along the
        /// ranks, and its heads.
        func line(_ points: [CGPoint], edge: DiagramCardContent.Edge) -> [DrawItem] {
            guard let first = points.first, let last = points.last, points.count >= 2 else { return [] }
            let heads = DiagramInk.heads(edge.arrow)
            let startDirection = along(from: points[0], to: points[1])
            let endDirection = along(from: points[points.count - 2], to: last)
            var curve = points
            curve[0] = first.moved(startDirection, by: heads.start?.room ?? 0)
            curve[curve.count - 1] = last.moved(endDirection, by: -(heads.end?.room ?? 0))
            let path = CGMutablePath()
            path.move(to: curve[0])
            for (current, next) in zip(curve, curve.dropFirst()) {
                let half = direction.isVertical ? (next.y - current.y) / 2 : (next.x - current.x) / 2
                let (control1, control2) =
                    direction.isVertical
                    ? (CGPoint(x: current.x, y: current.y + half), CGPoint(x: next.x, y: next.y - half))
                    : (CGPoint(x: current.x + half, y: current.y), CGPoint(x: next.x - half, y: next.y))
                path.addCurve(to: next, control1: control1, control2: control2)
            }
            var items = [DiagramInk.line(path, edge.line)]
            if let head = heads.end { items.append(DiagramInk.head(head, tip: last, direction: endDirection)) }
            if let head = heads.start {
                items.append(
                    DiagramInk.head(
                        head, tip: first, direction: CGVector(dx: -startDirection.dx, dy: -startDirection.dy)))
            }
            return items
        }

        /// The unit vector along the ranks from a point toward the next.
        private func along(from start: CGPoint, to end: CGPoint) -> CGVector {
            if direction.isVertical { return CGVector(dx: 0, dy: end.y >= start.y ? 1 : -1) }
            return CGVector(dx: end.x >= start.x ? 1 : -1, dy: 0)
        }
    }

    /// Loops are the edges from a node to itself: each a curve beside its node, on the side away
    /// from where the ranks run, one farther out than the other, their labels after the last.
    private struct Loops {
        /// The loops of each node, by the index of their edge.
        let byNode: [[Int]]
        let labels: [TextBlock?]
        let step: CGFloat
        let isVertical: Bool
        /// The room the loops of each node take beside it.
        let room: [CGFloat]

        init(edges: [DiagramCardContent.Edge], labels: [TextBlock?], count: Int, step: CGFloat, isVertical: Bool) {
            var byNode = [[Int]](repeating: [], count: count)
            for (index, edge) in edges.enumerated() where edge.source == edge.target {
                byNode[edge.source].append(index)
            }
            self.byNode = byNode
            self.labels = labels
            self.step = step
            self.isVertical = isVertical
            room = byNode.map { loops in
                guard !loops.isEmpty else { return 0 }
                let blocks = loops.compactMap { labels[$0] }
                let text =
                    isVertical
                    ? blocks.map(\.size.width).max() ?? 0 : blocks.map(\.size.height).reduce(0, +)
                return CGFloat(loops.count) * step + (blocks.isEmpty ? 0 : Spacing.xs + text) + Spacing.xxs
            }
        }

        /// The loops beside their nodes in frames, and their labels.
        func items(frames: [CGRect], edges: [DiagramCardContent.Edge]) -> [DrawItem] {
            var items: [DrawItem] = []
            for (node, loops) in byNode.enumerated() where !loops.isEmpty {
                let frame = frames[node]
                var labelTop = isVertical ? frame.midY : frame.maxY + CGFloat(loops.count) * step + Spacing.xs
                let blocks = loops.compactMap { labels[$0] }
                if isVertical { labelTop -= blocks.map(\.size.height).reduce(0, +) / 2 }
                for (rank, index) in loops.enumerated() {
                    let reach = step * CGFloat(rank + 1) * 4 / 3
                    let half = Spacing.xs + Spacing.xxxs * CGFloat(rank)
                    let edge = edges[index]
                    let points: [CGPoint] =
                        isVertical
                        ? [CGPoint(x: frame.maxX, y: frame.midY - half), CGPoint(x: frame.maxX, y: frame.midY + half)]
                        : [CGPoint(x: frame.midX - half, y: frame.maxY), CGPoint(x: frame.midX + half, y: frame.maxY)]
                    items += loop(points[0], points[1], reach: reach, edge: edge)
                }
                for block in blocks {
                    let origin =
                        isVertical
                        ? CGPoint(x: frame.maxX + CGFloat(loops.count) * step + Spacing.xs, y: labelTop)
                        : CGPoint(x: frame.midX - block.size.width / 2, y: labelTop)
                    items.append(.text(block, origin: origin, clip: nil))
                    labelTop += block.size.height
                }
            }
            return items
        }

        /// A loop from start to end, reaching out of the node by reach, its heads as its edge says.
        private func loop(_ start: CGPoint, _ end: CGPoint, reach: CGFloat, edge: DiagramCardContent.Edge) -> [DrawItem]
        {
            let out = isVertical ? CGVector(dx: 1, dy: 0) : CGVector(dx: 0, dy: 1)
            let heads = DiagramInk.heads(edge.arrow)
            let origin = start.moved(out, by: heads.start?.room ?? 0)
            let finish = end.moved(out, by: heads.end?.room ?? 0)
            let path = CGMutablePath()
            path.move(to: origin)
            path.addCurve(to: finish, control1: start.moved(out, by: reach), control2: end.moved(out, by: reach))
            var items = [DiagramInk.line(path, edge.line)]
            let back = CGVector(dx: -out.dx, dy: -out.dy)
            if let head = heads.end { items.append(DiagramInk.head(head, tip: end, direction: back)) }
            if let head = heads.start { items.append(DiagramInk.head(head, tip: start, direction: back)) }
            return items
        }
    }
#endif
