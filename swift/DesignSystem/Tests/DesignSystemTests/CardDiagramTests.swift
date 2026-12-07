import AppKit
import Testing

@testable import DesignSystem

/// The body of the diagram card: a flowchart in ranks along its direction, a sequence diagram in
/// columns, fitted to the width, and what VoiceOver says of them.
@Suite struct CardDiagramTests {
    private let width: CGFloat = 466
    private let english = Locale(identifier: "en")
    private let french = Locale(identifier: "fr")

    private typealias Node = DiagramCardContent.Node
    private typealias Edge = DiagramCardContent.Edge

    /// A line a layout strokes.
    private struct Stroke {
        let frame: CGRect
        let color: NativeColor
        let width: CGFloat
        let dash: [CGFloat]
    }

    private func strokes(_ layout: RowLayout) -> [Stroke] {
        layout.items.compactMap { item in
            if case .stroke(_, let color, let width, let dash) = item {
                Stroke(frame: item.frame, color: color, width: width, dash: dash)
            } else {
                nil
            }
        }
    }

    /// The frame of the text string in layout.
    private func frame(_ string: String, in layout: RowLayout) throws -> CGRect {
        let text = try #require(layout.texts.first { $0.block.text.string == string }, "\(string)")
        return CGRect(origin: text.origin, size: text.block.size)
    }

    /// The outline drawn around the text string in layout: the smallest stroke holding it.
    private func outline(_ string: String, in layout: RowLayout) throws -> Stroke {
        let label = try frame(string, in: layout)
        return try #require(
            strokes(layout).filter { $0.frame.contains(label) }.min { $0.frame.width < $1.frame.width }, "\(string)")
    }

    /// The arrowheads of a layout: the short wide strokes.
    private func heads(_ layout: RowLayout) -> [Stroke] {
        strokes(layout).filter { $0.width == Spacing.xxxs && max($0.frame.width, $0.frame.height) < Spacing.m }
    }

    private func flowchart(_ direction: DiagramDirection, _ nodes: [Node], _ edges: [Edge]) -> DiagramCardContent {
        .flowchart(DiagramCardContent.Flowchart(direction: direction, nodes: nodes, edges: edges))
    }

    /// A flowchart running down.
    private func flowchart(_ nodes: [Node], _ edges: [Edge]) -> DiagramCardContent {
        flowchart(.topBottom, nodes, edges)
    }

    @Test func aFlowchartStandsItsNodesInRanksAlongItsDirection() throws {
        let nodes = [Node("Start", shape: .stadium), Node("Build"), Node("Test"), Node("Ship", shape: .rounded)]
        let edges = [Edge(from: 0, to: 1), Edge(from: 0, to: 2), Edge(from: 1, to: 3), Edge(from: 2, to: 3)]

        let down = ConversationLayouts.diagramBody(flowchart(nodes, edges), width: width, locale: english)

        let start = try frame("Start", in: down)
        let build = try frame("Build", in: down)
        let test = try frame("Test", in: down)
        let ship = try frame("Ship", in: down)
        #expect(start.maxY < build.minY, "a rank a row")
        #expect(build.midY == test.midY)
        #expect(test.maxY < ship.minY)
        #expect(build.maxX < test.minX, "in the order they were named")
        #expect(abs(start.midX - (build.midX + test.midX) / 2) < 1, "a node between the nodes it reaches")
        for label in ["Start", "Build", "Test", "Ship"] {
            let outline = try outline(label, in: down)
            #expect(outline.color == .textSecondary && outline.dash.isEmpty && outline.width == Spacing.hairline)
        }
        #expect(heads(down).count == 4, "an arrowhead per edge")
        #expect(down.items.allSatisfy { $0.frame.minX >= 0 && $0.frame.maxX <= width }, "within its width")
        #expect(down.height >= (down.items.map(\.frame.maxY).max() ?? 0))
        #expect(down.hits.isEmpty, "a diagram asks nothing")
        #expect(down.texts.allSatisfy { $0.block.isSelectable }, "the reader copies its labels")

        let right = ConversationLayouts.diagramBody(flowchart(.leftRight, nodes, edges), width: width, locale: english)
        let (rightStart, rightBuild) = (try frame("Start", in: right), try frame("Build", in: right))
        #expect(rightStart.maxX < rightBuild.minX, "ranks run right")
        let upward = ConversationLayouts.diagramBody(flowchart(.bottomTop, nodes, edges), width: width, locale: english)
        let (upStart, upBuild) = (try frame("Start", in: upward), try frame("Build", in: upward))
        #expect(upStart.minY > upBuild.maxY, "ranks run up")
        let left = ConversationLayouts.diagramBody(flowchart(.rightLeft, nodes, edges), width: width, locale: english)
        let (leftStart, leftBuild) = (try frame("Start", in: left), try frame("Build", in: left))
        #expect(leftStart.minX > leftBuild.maxX, "ranks run left")
    }

    @Test func aDiagramStandsCenteredInItsWidth() throws {
        let layout = ConversationLayouts.diagramBody(
            flowchart([Node("Alone")], []), width: width, locale: english)

        let alone = try frame("Alone", in: layout)
        #expect(abs(alone.midX - width / 2) < 1)
        #expect(layout.width == width)
    }

    @Test func anEdgeEndsAsItsHeadsSay() throws {
        func layout(_ arrow: DiagramArrow, _ line: DiagramLine = .solid) -> RowLayout {
            ConversationLayouts.diagramBody(
                flowchart([Node("From"), Node("To")], [Edge(from: 0, to: 1, line: line, arrow: arrow)]), width: width,
                locale: english)
        }

        let end = layout(.end)
        let target = try outline("To", in: end).frame
        let head = try #require(heads(end).first)
        #expect(heads(end).count == 1)
        #expect(abs(head.frame.maxY - target.minY) < 1.5, "the tip touches the node it reaches")
        #expect(heads(layout(.none)).isEmpty)
        #expect(heads(layout(.both)).count == 2)
        #expect(heads(layout(.cross)).count == 1)
        let dotted = strokes(layout(.end, .dotted)).filter { !$0.dash.isEmpty }
        #expect(dotted.count == 1, "the line alone is dotted, not its head")
        let thick = strokes(layout(.none, .thick)).filter { $0.width == Spacing.xxxs }
        #expect(thick.count == 1)
    }

    @Test func theLabelOfAnEdgeStandsOnItsLineOverTheGreyOfTheCard() throws {
        let layout = ConversationLayouts.diagramBody(
            flowchart([Node("App"), Node("Service")], [Edge(from: 0, to: 1, label: "Unix socket")]), width: width,
            locale: english)

        let label = try frame("Unix socket", in: layout)
        let (app, service) = (try frame("App", in: layout), try frame("Service", in: layout))
        #expect(label.minY > app.maxY && label.maxY < service.minY)
        let masks = layout.items.compactMap { item -> CGRect? in
            if case .fill(let rect, _, .surfaceSecondary) = item { rect } else { nil }
        }
        #expect(masks.contains { $0.contains(label) }, "the line stops at the edges of its label")
        let text = try #require(layout.texts.first { $0.block.text.string == "Unix socket" })
        let grey = text.block.text.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
        #expect(grey == NativeColor.textSecondary.nsColor)
        let head = try #require(heads(layout).first)
        #expect(!head.frame.intersects(label), "the label leaves its arrowhead room")
    }

    @Test func aHighlightedNodeIsOutlinedHeavierInGreyAndLabelledInBold() throws {
        let layout = ConversationLayouts.diagramBody(
            flowchart([Node("Service"), Node("Runner", isHighlighted: true)], [Edge(from: 0, to: 1)]), width: width,
            locale: english)

        let (runnerOutline, serviceOutline) = (try outline("Runner", in: layout), try outline("Service", in: layout))
        #expect(runnerOutline.color == .textSecondary && runnerOutline.width == Spacing.xxxs, "grey, never the accent")
        #expect(serviceOutline.color == .textSecondary && serviceOutline.width == Spacing.hairline)
        let runner = try #require(layout.texts.first { $0.block.text.string == "Runner" })
        let font = runner.block.text.attribute(.font, at: 0, effectiveRange: nil) as? NSFont
        #expect(font == NativeFont.style(.text, weight: .semibold))
    }

    @Test func aFlowchartTooWideTurnsThenWritesSmaller() throws {
        let chain = (0..<7).map { Node("Step number \($0)") }
        let edges = (0..<6).map { Edge(from: $0, to: $0 + 1) }

        let turned = ConversationLayouts.diagramBody(flowchart(.leftRight, chain, edges), width: width, locale: english)

        let (stepOne, stepZero) = (try frame("Step number 1", in: turned), try frame("Step number 0", in: turned))
        #expect(stepOne.minY > stepZero.maxY, "turned down")
        #expect(turned.items.allSatisfy { $0.frame.minX >= 0 && $0.frame.maxX <= width })
        let regular = try #require(turned.texts.first { $0.block.text.string == "Step number 0" })
        let regularFont = regular.block.text.attribute(.font, at: 0, effectiveRange: nil) as? NSFont
        #expect(regularFont?.pointSize == TextStyle.text.size)

        // Three ranks of eight wrapping labels fit neither way at the reading size.
        let label = "A label long enough to wrap"
        let nodes = (0..<24).map { Node("\(label) \($0)") }
        let links = (0..<16).map { Edge(from: $0, to: $0 + 8) }
        let small = ConversationLayouts.diagramBody(flowchart(.topBottom, nodes, links), width: width, locale: english)

        #expect(small.items.allSatisfy { $0.frame.minX >= 0 && $0.frame.maxX <= width })
        let first = try #require(small.texts.first { $0.block.text.string == "\(label) 0" })
        let font = first.block.text.attribute(.font, at: 0, effectiveRange: nil) as? NSFont
        #expect(font?.pointSize == TextStyle.subtitle.size, "the smaller style")
        let (eighth, zeroth) = (try frame("\(label) 8", in: small), try frame("\(label) 0", in: small))
        #expect(eighth.minX > zeroth.maxX, "turned right")
    }

    @Test func aCycleAnEdgeAcrossRanksAndALoopAreDrawn() throws {
        let nodes = [Node("Plan"), Node("Code"), Node("Review", shape: .diamond), Node("Merge", shape: .circle)]
        let edges = [
            Edge(from: 0, to: 1), Edge(from: 1, to: 2), Edge(from: 2, to: 1, label: "changes"),
            Edge(from: 2, to: 3, label: "approved"), Edge(from: 0, to: 3, line: .dotted),
            Edge(from: 1, to: 1, label: "retry"), Edge(from: 7, to: 1),
        ]

        let layout = ConversationLayouts.diagramBody(flowchart(nodes, edges), width: width, locale: english)

        #expect(heads(layout).count == 6, "the edge naming no node is dropped")
        let code = try outline("Code", in: layout).frame
        let retry = try frame("retry", in: layout)
        #expect(retry.minX > code.maxX, "the loop and its label beside its node")
        let review = try outline("Review", in: layout).frame
        let dotted = try #require(strokes(layout).first { !$0.dash.isEmpty })
        #expect(!dotted.frame.contains(CGPoint(x: review.midX, y: review.midY)), "the long edge passes beside")
        let changes = try frame("changes", in: layout)
        #expect(changes.maxY <= review.minY, "the edge back up stands between its ranks")
        #expect(layout.items.allSatisfy { $0.frame.minX >= 0 && $0.frame.maxX <= width })
    }

    @Test func anEmptyDiagramDrawsNothing() {
        let flow = ConversationLayouts.diagramBody(flowchart([], []), width: width, locale: english)
        let sequence = ConversationLayouts.diagramBody(
            .sequence(DiagramCardContent.SequenceDiagram(participants: [], steps: [])), width: width, locale: english)

        #expect(flow.height == 0 && flow.items.isEmpty)
        #expect(sequence.height == 0 && sequence.items.isEmpty)
    }
}

/// The sequence diagrams, and what VoiceOver says of a diagram.
extension CardDiagramTests {
    /// A user sending a prompt through the app to the service, which answers.
    private var exchange: DiagramCardContent {
        .sequence(
            DiagramCardContent.SequenceDiagram(
                participants: [
                    DiagramCardContent.Participant("User", isActor: true), DiagramCardContent.Participant("App"),
                    DiagramCardContent.Participant("Service", isHighlighted: true),
                ],
                steps: [
                    .message(DiagramCardContent.Message(from: 0, to: 1, text: "send")),
                    .message(DiagramCardContent.Message(from: 1, to: 2, text: "POST /prompt")),
                    .message(DiagramCardContent.Message(from: 2, to: 2, text: "store")),
                    .note(DiagramCardContent.Note(over: 1, to: 2, text: "over the Unix socket")),
                    .message(DiagramCardContent.Message(from: 2, to: 1, text: "202", line: .dotted)),
                    .message(DiagramCardContent.Message(from: 1, to: 9, text: "nobody")),
                ]))
    }

    @Test func aSequenceStandsItsParticipantsInColumnsAndItsStepsInOrder() throws {
        let layout = ConversationLayouts.diagramBody(exchange, width: width, locale: english)

        let user = try frame("User", in: layout)
        let app = try frame("App", in: layout)
        let service = try frame("Service", in: layout)
        #expect(user.maxX < app.minX && app.maxX < service.minX, "the participants left to right")
        #expect(abs(user.maxY - app.maxY) < 1.5 && abs(app.maxY - service.maxY) < 1.5, "their names on one line")
        let serviceOutline = try outline("Service", in: layout)
        #expect(serviceOutline.color == .textSecondary && serviceOutline.width == Spacing.xxxs)
        let lifelines = strokes(layout).filter { $0.color == .strongFill && !$0.dash.isEmpty }
        #expect(lifelines.count == 3, "a dashed lifeline per participant")
        let rows = try ["send", "POST /prompt", "store", "over the Unix socket", "202"].map {
            try frame($0, in: layout)
        }
        #expect(zip(rows, rows.dropFirst()).allSatisfy { $0.maxY <= $1.minY }, "the steps in order")
        #expect(rows[0].midX > user.midX && rows[0].midX < app.midX, "a message between its participants")
        #expect(rows[2].minX > service.midX, "a message to itself on the right of its lifeline")
        #expect(!layout.texts.contains { $0.block.text.string == "nobody" }, "a message to no participant is dropped")
        let note = try #require(layout.texts.first { $0.block.text.string == "over the Unix socket" })
        let grey = note.block.text.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
        #expect(grey == NativeColor.textSecondary.nsColor)
        #expect(heads(layout).count == 4)
        #expect(strokes(layout).contains { $0.color == .textSecondary && !$0.dash.isEmpty }, "the reply is dotted")
        #expect(layout.items.allSatisfy { $0.frame.minX >= 0 && $0.frame.maxX <= width })
    }

    @Test func aSequenceTooWideSharesTheWidth() throws {
        let participants = (0..<8).map { DiagramCardContent.Participant("Participant number \($0)") }
        let steps = (0..<7).map { index in
            DiagramCardContent.Step.message(
                DiagramCardContent.Message(
                    from: index, to: index + 1, text: "A message far too long for its gap \(index)"))
        }

        let layout = ConversationLayouts.diagramBody(
            .sequence(DiagramCardContent.SequenceDiagram(participants: participants, steps: steps)), width: width,
            locale: english)

        #expect(layout.items.allSatisfy { $0.frame.minX >= -0.5 && $0.frame.maxX <= width + 0.5 })
        let names = try (0..<8).map { try frame("Participant number \($0)", in: layout) }
        #expect(zip(names, names.dropFirst()).allSatisfy { $0.midX < $1.midX })
    }

    @Test func aDiagramIsSpokenAsASentencePerEdgeOrStep() {
        let nodes = [
            Node("App"), Node("Service", isHighlighted: true), Node("Runner"), Node("Store"), Node("Lone\nnode"),
        ]
        let edges = [
            Edge(from: 0, to: 1, label: "Unix\nsocket"), Edge(from: 1, to: 2, arrow: .both),
            Edge(from: 1, to: 3, arrow: .none),
            Edge(from: 2, to: 3, arrow: .cross),
        ]
        let content = flowchart(nodes, edges)

        let inEnglish = ConversationLayouts.diagramBody(content, width: width, locale: english).spokenText
        let inFrench = ConversationLayouts.diagramBody(content, width: width, locale: french).spokenText

        #expect(
            inEnglish.components(separatedBy: "\n") == [
                "App to Service, Unix socket", "Service and Runner, both ways", "Service linked to Store",
                "Runner to Store, failed", "Lone node", "Highlighted: Service",
            ])
        #expect(
            inFrench.components(separatedBy: "\n") == [
                "App vers Service, Unix socket", "Service et Runner, dans les deux sens", "Service relié à Store",
                "Runner vers Store, en échec", "Lone node", "Mis en avant : Service",
            ])

        let sequence = ConversationLayouts.diagramBody(exchange, width: width, locale: french).spokenText
        #expect(
            sequence.components(separatedBy: "\n") == [
                "Participants : User, App et Service", "User vers App, send", "App vers Service, POST /prompt",
                "Service vers Service, store", "Note sur App et Service, over the Unix socket", "Service vers App, 202",
                "Mis en avant : Service",
            ])
        let english = ConversationLayouts.diagramBody(exchange, width: width, locale: english).spokenText
        #expect(english.hasPrefix("Participants: User, App, and Service\nUser to App, send"))

        // The card reads it after its heading.
        let card = ConversationLayouts.card(
            header: CardHeader(symbol: .diagram, title: "Flow"), state: .shown, isOpen: false, isSending: false,
            buttons: [], actions: [], width: width, locale: self.english
        ) { ConversationLayouts.diagramBody(content, width: $0, locale: self.english) }
        #expect(card.spokenText.hasPrefix("Flow\n") && card.spokenText.hasSuffix("\n" + inEnglish))
    }
}
