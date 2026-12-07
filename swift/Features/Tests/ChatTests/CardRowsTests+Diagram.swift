import DesignSystem
import Foundation
import Testing

@testable import Chat
@testable import Kit

/// The diagram card: the graph the service parsed mapped onto the diagram of the design system.
extension CardRowsTests {
    /// A card of `show_diagram` holding diagram.
    static func diagramCard(_ diagram: Hubloo_V1_DiagramCard) -> Hubloo_V1_Card {
        .with {
            $0.cardID = "crd_11"
            $0.toolName = "show_diagram"
            $0.title = "How a prompt reaches the agent"
            $0.fallbackText = "App → Service: Unix socket"
            $0.symbol = "point.3.connected.trianglepath.dotted"
            $0.state = .shown
            $0.diagram = diagram
        }
    }

    /// A flowchart of nodes labelled by names, and its edges.
    static func diagramFlowchart(
        _ names: [String], edges: [Hubloo_V1_DiagramEdge], direction: Hubloo_V1_DiagramDirection = .leftRight
    ) -> Hubloo_V1_DiagramCard {
        .with { card in
            card.source = "flowchart LR"
            card.flowchart = .with { chart in
                chart.direction = direction
                chart.nodes = names.map { name in .with { $0.label = name } }
                chart.edges = edges
            }
        }
    }

    /// An edge of a flowchart, between the nodes at origin and destination.
    static func diagramEdge(
        _ origin: UInt32, _ destination: UInt32, label: String = "", line: Hubloo_V1_DiagramLine = .unspecified,
        arrow: Hubloo_V1_DiagramArrow = .unspecified
    ) -> Hubloo_V1_DiagramEdge {
        .with {
            $0.from = origin
            $0.to = destination
            $0.label = label
            $0.line = line
            $0.arrow = arrow
        }
    }

    @Test func aFlowchartMapsItsNodesAndEdgesOntoTheDesignSystem() throws {
        var source = Self.diagramFlowchart(
            ["App", "Service", "Store"],
            edges: [
                Self.diagramEdge(0, 1, label: "Unix socket"),
                Self.diagramEdge(1, 2, line: .dotted, arrow: .both),
                Self.diagramEdge(2, 0, line: .thick, arrow: .cross),
            ])
        source.flowchart.nodes[1].highlighted = true
        source.flowchart.nodes[2].shape = .cylinder

        guard case .flowchart(let chart) = try #require(CardRows.diagramContent(source)) else {
            Issue.record("a flowchart is mapped onto a flowchart")
            return
        }

        #expect(chart.direction == .leftRight)
        #expect(chart.nodes.map(\.label) == ["App", "Service", "Store"])
        #expect(chart.nodes.map(\.shape) == [.rectangle, .rectangle, .cylinder])
        #expect(chart.nodes.map(\.isHighlighted) == [false, true, false])
        #expect(chart.edges.map(\.source) == [0, 1, 2] && chart.edges.map(\.target) == [1, 2, 0])
        #expect(chart.edges.map(\.label) == ["Unix socket", nil, nil], "an empty label is none")
        #expect(chart.edges.map(\.line) == [.solid, .dotted, .thick])
        #expect(chart.edges.map(\.arrow) == [.end, .both, .cross])
    }

    @Test func whatANewerServiceSendsFallsBackToTheDefaults() {
        #expect(CardRows.diagramDirection(.UNRECOGNIZED(9)) == .topBottom)
        #expect(CardRows.diagramDirection(.unspecified) == .topBottom)
        #expect(CardRows.diagramShape(.UNRECOGNIZED(9)) == .rectangle)
        #expect(CardRows.diagramLine(.UNRECOGNIZED(9)) == .solid)
        #expect(CardRows.diagramArrow(.UNRECOGNIZED(9)) == .end)
        #expect(CardRows.diagramPlace(.UNRECOGNIZED(9)) == .over)
        #expect(CardRows.diagramContent(Hubloo_V1_DiagramCard()) == nil, "a type this app does not know")
        #expect(CardRows.diagramContent(Self.diagramFlowchart([], edges: [])) == nil, "a flowchart without a node")
    }

    /// A user prompting the service, a note over both, a step of a newer service and the reply.
    static var diagramExchange: Hubloo_V1_DiagramCard {
        Hubloo_V1_DiagramCard.with { card in
            card.sequence = .with { sequence in
                sequence.participants = [
                    .with {
                        $0.label = "User"
                        $0.actor = true
                    },
                    .with {
                        $0.label = "Service"
                        $0.highlighted = true
                    },
                ]
                sequence.steps = [
                    .with {
                        $0.message = .with {
                            $0.from = 0
                            $0.to = 1
                            $0.text = "prompt"
                        }
                    },
                    .with {
                        $0.note = .with {
                            $0.from = 0
                            $0.to = 1
                            $0.place = .unspecified
                            $0.text = "over the socket"
                        }
                    },
                    Hubloo_V1_DiagramStep(),
                    .with {
                        $0.message = .with {
                            $0.from = 1
                            $0.to = 0
                            $0.line = .dotted
                            $0.arrow = .end
                        }
                    },
                ]
            }
        }
    }

    @Test func aSequenceMapsItsParticipantsAndStepsInOrder() throws {
        let source = Self.diagramExchange

        guard case .sequence(let sequence) = try #require(CardRows.diagramContent(source)) else {
            Issue.record("a sequence is mapped onto a sequence")
            return
        }

        #expect(sequence.participants.map(\.label) == ["User", "Service"])
        #expect(sequence.participants.map(\.isActor) == [true, false])
        #expect(sequence.participants.map(\.isHighlighted) == [false, true])
        #expect(sequence.steps.count == 3, "a step of a kind this app does not know is dropped")
        guard case .message(let call) = sequence.steps[0], case .note(let note) = sequence.steps[1],
            case .message(let reply) = sequence.steps[2]
        else {
            Issue.record("the steps keep their order")
            return
        }
        #expect(call.sender == 0 && call.receiver == 1 && call.text == "prompt")
        #expect(note.first == 0 && note.last == 1 && note.place == .over && note.text == "over the socket")
        #expect(reply.text == nil && reply.line == .dotted && reply.arrow == .end, "an empty text is none")
    }

    @Test func aDiagramCardDrawsItsGraphAndSpeaksIt() {
        let card = Self.diagramCard(
            Self.diagramFlowchart(["App", "Service"], edges: [Self.diagramEdge(0, 1, label: "Unix socket")]))

        let laid = cardLayout(card)

        #expect(texts(laid).contains("How a prompt reaches the agent"))
        #expect(texts(laid).contains("App") && texts(laid).contains("Unix socket"))
        #expect(!texts(laid).contains("App → Service: Unix socket"), "the graph, not the fallback")
        #expect(laid.spokenText.contains("App to Service, Unix socket"), "VoiceOver reads an edge a sentence")
        #expect(laid.hits.isEmpty, "a diagram asks nothing")

        let unknown = cardLayout(Self.diagramCard(Hubloo_V1_DiagramCard()))
        #expect(texts(unknown).contains("App → Service: Unix socket"), "an unknown type draws its fallback")
    }
}
