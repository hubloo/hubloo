import SwiftUI

/// LinkGraph draws what waits for what, from left to right: each piece of work in the column its
/// links give it, a line from each to those that wait for it. One from elsewhere is fainter.
public struct LinkGraph: View {
    /// Node is a piece of work of the graph, placed in a column and a row from 0.
    public struct Node: Identifiable, Hashable, Sendable {
        public let id: String
        /// Its title.
        public var title: String
        /// Where it stands.
        public var stage: Stage
        /// Its column, from 0.
        public var column: Int
        /// Its row in its column, from 0.
        public var row: Int
        /// Whether it belongs elsewhere and shows only for what waits for it.
        public var isOutside: Bool

        public init(id: String, title: String, stage: Stage, column: Int, row: Int, isOutside: Bool = false) {
            self.id = id
            self.title = title
            self.stage = stage
            self.column = column
            self.row = row
            self.isOutside = isOutside
        }
    }

    /// Link goes from a node to one that waits for it.
    public struct Link: Hashable, Sendable {
        /// The node waited for.
        public let source: String
        /// The node that waits for it.
        public let target: String

        public init(from source: String, to target: String) {
            self.source = source
            self.target = target
        }
    }

    let nodes: [Node]
    let links: [Link]
    let open: (String) -> Void
    @Environment(\.theme) private var theme

    /// The graph of nodes and links; open runs on a click on a node.
    public init(nodes: [Node], links: [Link], open: @escaping (String) -> Void) {
        self.nodes = nodes
        self.links = links
        self.open = open
    }

    private static var step: CGSize {
        CGSize(width: Size.graphNode + Spacing.xl * 2, height: Size.settingsRow + Spacing.xs)
    }

    public var body: some View {
        ScrollView(.horizontal) {
            ZStack(alignment: .topLeading) {
                ForEach(links, id: \.self) { link in
                    if let source = origin(of: link.source), let target = origin(of: link.target) {
                        LinkLine(
                            start: CGPoint(x: source.x + Size.graphNode, y: source.y + Size.profileBlock / 2),
                            end: CGPoint(x: target.x, y: target.y + Size.profileBlock / 2)
                        )
                        .stroke(theme.rule, style: StrokeStyle(lineWidth: Size.activeOutline, lineCap: .round))
                    }
                }
                ForEach(nodes) { node in
                    LinkGraphNode(node: node) { open(node.id) }
                        .offset(x: CGFloat(node.column) * Self.step.width, y: CGFloat(node.row) * Self.step.height)
                }
            }
            .frame(width: extent.width, height: extent.height, alignment: .topLeading)
        }
        .scrollIndicators(.never)
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        // A graph that scrolls runs to the edges of its page.
        .scrollClipDisabled()
    }

    private func origin(of id: String) -> CGPoint? {
        nodes.first { $0.id == id }.map {
            CGPoint(x: CGFloat($0.column) * Self.step.width, y: CGFloat($0.row) * Self.step.height)
        }
    }

    private var extent: CGSize {
        let columns = CGFloat(nodes.map(\.column).max() ?? 0)
        let rows = CGFloat(nodes.map(\.row).max() ?? 0)
        return CGSize(
            width: columns * Self.step.width + Size.graphNode, height: rows * Self.step.height + Size.profileBlock)
    }
}

/// LinkLine is the curve from a node to the one that waits for it, with the head of its arrow.
private struct LinkLine: Shape {
    let start: CGPoint
    let end: CGPoint

    func path(in rect: CGRect) -> Path {
        let tip = CGPoint(x: end.x - Spacing.xxs, y: end.y)
        let middle = (start.x + tip.x) / 2
        let head = Spacing.xxs
        return Path { path in
            path.move(to: start)
            path.addCurve(
                to: tip, control1: CGPoint(x: middle, y: start.y), control2: CGPoint(x: middle, y: tip.y))
            path.move(to: CGPoint(x: tip.x - head, y: tip.y - head))
            path.addLine(to: tip)
            path.addLine(to: CGPoint(x: tip.x - head, y: tip.y + head))
        }
    }
}

private struct LinkGraphNode: View {
    let node: LinkGraph.Node
    let open: () -> Void
    @State private var isHovered = false
    @Environment(\.theme) private var theme

    var body: some View {
        Button(action: open) {
            HStack(spacing: Spacing.xs) {
                StageIcon(node.stage)
                Text(node.title)
                    .textStyle(.heading, tone: node.isOutside ? .secondary : .primary, weight: .regular)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, Spacing.sm)
            .frame(width: Size.graphNode, height: Size.profileBlock)
            .background(
                isHovered ? theme.solidFill : node.isOutside ? theme.hoverFill : theme.surfaceSecondary,
                in: .rect(cornerRadius: Radius.small)
            )
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(Motion.quick) { isHovered = hovering }
        }
    }
}

// The previews show their samples as they are.
// swiftlint:disable design_system_text
private struct LinkGraphPreview: View {
    var body: some View {
        LinkGraph(
            nodes: [
                .init(id: "1", title: "Design", stage: .done, column: 0, row: 0, isOutside: true),
                .init(id: "2", title: "Model", stage: .done, column: 0, row: 1),
                .init(id: "3", title: "Routes", stage: .running, column: 1, row: 0),
                .init(id: "4", title: "Screen", stage: .todo, column: 2, row: 0),
            ],
            links: [.init(from: "2", to: "3"), .init(from: "3", to: "4"), .init(from: "1", to: "4")]
        ) { _ in }
    }
}

#Preview("Light") { LinkGraphPreview().previewSurface(.light, width: Size.gallery) }

#Preview("Dark") { LinkGraphPreview().previewSurface(.dark, width: Size.gallery) }
// swiftlint:enable design_system_text
