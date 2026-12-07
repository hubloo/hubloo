#if os(macOS)
    import CoreGraphics

    /// DiagramRanks lays a directed graph out in ranks from top to bottom, as a flowchart running
    /// down: its nodes in ranks, each edge from a rank to a lower one, those spanning several ranks
    /// passing through a point in each rank between. A flowchart running another way lays itself out
    /// down, its sizes turned, then turns the result.
    ///
    /// The ranks come from the longest path to each node, once the edges closing a cycle are turned
    /// back, a node with no edge reaching it pulled down next to the nodes it reaches. The order in
    /// each rank is the one of a depth-first walk, then improved by sweeps placing each node at the
    /// mean of its neighbors in the rank above or below, keeping the order that crosses the fewest
    /// edges. Each node then stands as near the mean of its neighbors as the order and the gaps
    /// allow.
    struct DiagramRanks {
        /// Link is an edge of the graph: from the node at index source to the one at index target,
        /// and the room a label of it needs between two ranks, zero for none.
        struct Link {
            var source: Int
            var target: Int
            var room: CGFloat
        }

        /// Path is where an edge runs: the points it passes through, from the center of the node it
        /// leaves to the center of the node it reaches, in the direction of the ranks.
        struct Path {
            var points: [CGPoint]
            /// Whether the edge runs up the ranks, against its direction: its points run from its
            /// target to its source.
            var isReversed: Bool
        }

        /// The center of each node.
        private(set) var centers: [CGPoint] = []
        /// Where each edge runs, in the order of the links; an empty path for an edge from a node to
        /// itself, which the ranks leave out.
        private(set) var paths: [Path] = []
        /// The size of the whole graph.
        private(set) var size: CGSize = .zero

        /// The sweeps improving the order of the ranks.
        private static let sweeps = 8
        /// The passes moving the nodes toward their neighbors.
        private static let passes = 6

        /// Lays out the nodes of sizes and the links between them, gap apart in a rank, rankGap
        /// apart from a rank to the next, more where a label needs room. A point an edge passes
        /// through takes the width lane in its rank.
        init(sizes: [CGSize], links: [Link], gap: CGFloat, rankGap: CGFloat, lane: CGFloat) {
            var graph = Graph(count: sizes.count, links: links)
            let rank = graph.ranks()
            graph.split(ranks: rank)
            let layers = graph.orderedLayers(sweeps: Self.sweeps)
            let widths = graph.vertexRanks.indices.map { $0 < sizes.count ? sizes[$0].width : lane }
            let across = graph.positions(layers: layers, widths: widths, gap: gap, passes: Self.passes)
            // The ranks stand as thick as their thickest node, as far apart as their labels need.
            let rankCount = layers.count
            var thickness = [CGFloat](repeating: 0, count: rankCount)
            for (index, size) in sizes.enumerated() {
                thickness[rank[index]] = max(thickness[rank[index]], size.height)
            }
            var gaps = [CGFloat](repeating: rankGap, count: max(rankCount - 1, 0))
            for (index, link) in links.enumerated() where !graph.chains[index].isEmpty {
                let first = graph.vertexRanks[graph.chains[index][0]]
                if first < gaps.count { gaps[first] = max(gaps[first], link.room) }
            }
            var tops = [CGFloat](repeating: 0, count: rankCount)
            for index in tops.indices.dropFirst() {
                tops[index] = tops[index - 1] + thickness[index - 1] + gaps[index - 1]
            }
            let points = graph.vertexRanks.indices.map { vertex in
                let layer = graph.vertexRanks[vertex]
                return CGPoint(x: across[vertex], y: tops[layer] + thickness[layer] / 2)
            }
            let left = graph.vertexRanks.indices.map { across[$0] - widths[$0] / 2 }.min() ?? 0
            let right = graph.vertexRanks.indices.map { across[$0] + widths[$0] / 2 }.max() ?? 0
            let moved = points.map { CGPoint(x: $0.x - left, y: $0.y) }
            centers = Array(moved.prefix(sizes.count))
            paths = graph.chains.enumerated().map { index, chain in
                Path(points: chain.map { moved[$0] }, isReversed: graph.reversed[index])
            }
            size = CGSize(width: right - left, height: (tops.last ?? 0) + (thickness.last ?? 0))
        }
    }

    /// Graph is the graph of DiagramRanks as it is laid out: its nodes, then the points its long
    /// edges pass through, its vertices all; its edges between adjacent ranks.
    private struct Graph {
        let count: Int
        let links: [DiagramRanks.Link]
        /// Whether each link runs against the ranks, closing a cycle.
        private(set) var reversed: [Bool]
        /// The rank of each vertex.
        private(set) var vertexRanks: [Int] = []
        /// The vertices each link passes through, in the direction of the ranks; empty for a loop.
        private(set) var chains: [[Int]] = []
        /// The vertices below each vertex, and above it.
        private var below: [[Int]] = []
        private var above: [[Int]] = []

        init(count: Int, links: [DiagramRanks.Link]) {
            self.count = count
            self.links = links
            reversed = Array(repeating: false, count: links.count)
        }

        /// The ends of a link in the direction of the ranks.
        private func ends(_ index: Int) -> (upper: Int, lower: Int) {
            let link = links[index]
            return reversed[index] ? (link.target, link.source) : (link.source, link.target)
        }

        /// Turns back the links closing a cycle, found by a depth-first walk from the nodes in their
        /// order: those reaching a node of the walk.
        private mutating func turnCycles() {
            // 0 for a node not walked yet, 1 for one on the walk, 2 for one walked.
            var state = [Int](repeating: 0, count: count)
            var turned = reversed
            var outgoing = [[Int]](repeating: [], count: count)
            for (index, link) in links.enumerated() where link.source != link.target {
                outgoing[link.source].append(index)
            }
            let links = links
            func walk(_ node: Int) {
                state[node] = 1
                for index in outgoing[node] {
                    let next = links[index].target
                    if state[next] == 1 {
                        turned[index] = true
                    } else if state[next] == 0 {
                        walk(next)
                    }
                }
                state[node] = 2
            }
            for node in 0..<count where state[node] == 0 { walk(node) }
            reversed = turned
        }

        /// The rank of each node, once the links closing a cycle are turned back.
        mutating func ranks() -> [Int] {
            turnCycles()
            var incoming = [Int](repeating: 0, count: count)
            var successors = [[Int]](repeating: [], count: count)
            for index in links.indices where links[index].source != links[index].target {
                let (upper, lower) = ends(index)
                successors[upper].append(lower)
                incoming[lower] += 1
            }
            var rank = [Int](repeating: 0, count: count)
            var ready = (0..<count).filter { incoming[$0] == 0 }
            var order: [Int] = []
            var remaining = incoming
            while let node = ready.first {
                ready.removeFirst()
                order.append(node)
                for next in successors[node] {
                    rank[next] = max(rank[next], rank[node] + 1)
                    remaining[next] -= 1
                    if remaining[next] == 0 { ready.append(next) }
                }
            }
            // A node nothing reaches stands just above the nearest node it reaches.
            for node in order.reversed() where incoming[node] == 0 && !successors[node].isEmpty {
                rank[node] = (successors[node].map { rank[$0] }.min() ?? 1) - 1
            }
            let lowest = rank.min() ?? 0
            return rank.map { $0 - lowest }
        }

        /// Splits each link spanning several ranks with a vertex in each rank between.
        mutating func split(ranks rank: [Int]) {
            vertexRanks = rank
            below = Array(repeating: [], count: count)
            above = Array(repeating: [], count: count)
            chains = []
            for index in links.indices {
                guard links[index].source != links[index].target else {
                    chains.append([])
                    continue
                }
                let (upper, lower) = ends(index)
                var chain = [upper]
                for layer in stride(from: rank[upper] + 1, to: rank[lower], by: 1) {
                    vertexRanks.append(layer)
                    below.append([])
                    above.append([])
                    chain.append(vertexRanks.count - 1)
                }
                chain.append(lower)
                for (top, bottom) in zip(chain, chain.dropFirst()) {
                    below[top].append(bottom)
                    above[bottom].append(top)
                }
                chains.append(chain)
            }
        }

        /// The vertices of each rank in the order that crosses the fewest edges the sweeps found.
        func orderedLayers(sweeps: Int) -> [[Int]] {
            let layerCount = (vertexRanks.max() ?? 0) + 1
            var seen = [Int](repeating: -1, count: vertexRanks.count)
            var next = 0
            func visit(_ vertex: Int) {
                guard seen[vertex] < 0 else { return }
                seen[vertex] = next
                next += 1
                below[vertex].forEach(visit)
            }
            (0..<count).filter { above[$0].isEmpty }.forEach(visit)
            vertexRanks.indices.forEach(visit)
            var layers = [[Int]](repeating: [], count: layerCount)
            for vertex in vertexRanks.indices.sorted(by: { seen[$0] < seen[$1] }) {
                layers[vertexRanks[vertex]].append(vertex)
            }
            var best = layers
            var fewest = crossings(layers)
            for sweep in 0..<sweeps where fewest > 0 {
                let down = sweep.isMultiple(of: 2)
                let order = down ? Array(layers.indices.dropFirst()) : Array(layers.indices.dropLast().reversed())
                for layer in order {
                    let positions = position(in: layers[down ? layer - 1 : layer + 1])
                    let current = position(in: layers[layer])
                    layers[layer].sort { left, right in
                        let lhs = mean(down ? above[left] : below[left], positions) ?? Double(current[left] ?? 0)
                        let rhs = mean(down ? above[right] : below[right], positions) ?? Double(current[right] ?? 0)
                        return lhs == rhs ? (current[left] ?? 0) < (current[right] ?? 0) : lhs < rhs
                    }
                }
                let count = crossings(layers)
                if count < fewest {
                    best = layers
                    fewest = count
                }
            }
            return best
        }

        /// The place of each vertex across, in the order of layers: each vertex as near the mean of
        /// its neighbors as the vertices beside it allow, first those above, then those below, then
        /// both.
        func positions(layers: [[Int]], widths: [CGFloat], gap: CGFloat, passes: Int) -> [CGFloat] {
            var across = [CGFloat](repeating: 0, count: vertexRanks.count)
            for layer in layers {
                var left: CGFloat = 0
                for vertex in layer {
                    across[vertex] = left + widths[vertex] / 2
                    left += widths[vertex] + gap
                }
                let shift = (left - gap) / 2
                for vertex in layer { across[vertex] -= shift }
            }
            for pass in 0..<passes * 2 {
                let down = pass.isMultiple(of: 2)
                let order = down ? Array(layers.indices) : Array(layers.indices.reversed())
                for layer in order {
                    let vertices = layers[layer]
                    let wanted = vertices.map { vertex in
                        let neighbors =
                            pass >= passes ? above[vertex] + below[vertex] : (down ? above[vertex] : below[vertex])
                        return neighbors.isEmpty
                            ? across[vertex] : neighbors.map { across[$0] }.reduce(0, +) / CGFloat(neighbors.count)
                    }
                    let apart = zip(vertices, vertices.dropFirst()).map { (widths[$0] + widths[$1]) / 2 + gap }
                    for (vertex, place) in zip(vertices, Self.nearest(wanted, apart: apart)) { across[vertex] = place }
                }
            }
            return across
        }

        /// The places nearest wanted, in their order, each at least apart from the one before:
        /// the least squares, by pooling the places that would overlap.
        static func nearest(_ wanted: [CGFloat], apart: [CGFloat]) -> [CGFloat] {
            var offsets: [CGFloat] = [0]
            for distance in apart { offsets.append((offsets.last ?? 0) + distance) }
            var pools: [(total: CGFloat, count: Int)] = []
            for (place, offset) in zip(wanted, offsets) {
                pools.append((place - offset, 1))
                while pools.count > 1, let last = pools.last,
                    pools[pools.count - 2].total / CGFloat(pools[pools.count - 2].count) > last.total
                        / CGFloat(last.count)
                {
                    pools.removeLast()
                    pools[pools.count - 1].total += last.total
                    pools[pools.count - 1].count += last.count
                }
            }
            return zip(pools.flatMap { Array(repeating: $0.total / CGFloat($0.count), count: $0.count) }, offsets)
                .map { $0 + $1 }
        }

        /// The edges crossing between the ranks of layers.
        private func crossings(_ layers: [[Int]]) -> Int {
            var total = 0
            for (upper, lower) in zip(layers, layers.dropFirst()) {
                let top = position(in: upper)
                let bottom = position(in: lower)
                let segments = upper.flatMap { vertex in
                    below[vertex].compactMap { next in bottom[next].flatMap { end in top[vertex].map { ($0, end) } } }
                }
                for (index, one) in segments.enumerated() {
                    for other in segments[(index + 1)...] where (one.0 - other.0) * (one.1 - other.1) < 0 {
                        total += 1
                    }
                }
            }
            return total
        }

        private func position(in layer: [Int]) -> [Int: Int] {
            Dictionary(uniqueKeysWithValues: layer.enumerated().map { ($1, $0) })
        }

        private func mean(_ vertices: [Int], _ positions: [Int: Int]) -> Double? {
            let known = vertices.compactMap { positions[$0] }
            return known.isEmpty ? nil : Double(known.reduce(0, +)) / Double(known.count)
        }
    }
#endif
