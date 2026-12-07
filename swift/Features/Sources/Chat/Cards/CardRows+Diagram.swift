import DesignSystem
import Foundation
import Kit
import SwiftUI

/// The card of `show_diagram` (`DiagramCard`), mapped onto the design system: its flowchart or its
/// sequence diagram drawn natively from the graph the service parsed. It hosts no view, sends no
/// answer and takes no command of its own.
extension CardRows {
    /// The diagram card laid out at width, in the state the reader left it in.
    static func diagram(
        _ entry: CardEntry, state: CardRowState, context: CardContext, width: CGFloat, locale: Locale
    ) -> RowLayout {
        guard let content = diagramContent(entry.card.diagram) else {
            return fallback(entry, state: state, width: width, locale: locale)
        }
        return ConversationLayouts.card(
            header: header(entry, default: .diagram), state: displayState(entry, locale: locale), isOpen: state.isOpen,
            isSending: state.isSending, buttons: [], actions: actionButtons(entry), width: width, locale: locale
        ) { ConversationLayouts.diagramBody(content, width: $0, locale: locale) }
    }

    /// The diagram as the design system draws it; nil for a type this app does not know, or one
    /// without a node or a participant, which draws its fallback. An edge, a message or a note
    /// naming what the diagram does not hold, which the service never sends, is dropped by the
    /// design system.
    static func diagramContent(_ diagram: Hubloo_V1_DiagramCard) -> DiagramCardContent? {
        switch diagram.diagram {
        case .flowchart(let flowchart) where !flowchart.nodes.isEmpty:
            return .flowchart(
                DiagramCardContent.Flowchart(
                    direction: diagramDirection(flowchart.direction),
                    nodes: flowchart.nodes.map {
                        DiagramCardContent.Node($0.label, shape: diagramShape($0.shape), isHighlighted: $0.highlighted)
                    },
                    edges: flowchart.edges.map {
                        DiagramCardContent.Edge(
                            from: Int($0.from), to: Int($0.to), label: $0.label.isEmpty ? nil : $0.label,
                            line: diagramLine($0.line), arrow: diagramArrow($0.arrow))
                    }))
        case .sequence(let sequence) where !sequence.participants.isEmpty:
            return .sequence(
                DiagramCardContent.SequenceDiagram(
                    participants: sequence.participants.map {
                        DiagramCardContent.Participant($0.label, isActor: $0.actor, isHighlighted: $0.highlighted)
                    },
                    steps: sequence.steps.compactMap(diagramStep)))
        case .flowchart, .sequence, nil:
            return nil
        }
    }

    /// A step of a sequence diagram; nil for one of a kind this app does not know.
    private static func diagramStep(_ step: Hubloo_V1_DiagramStep) -> DiagramCardContent.Step? {
        switch step.step {
        case .message(let message):
            .message(
                DiagramCardContent.Message(
                    from: Int(message.from), to: Int(message.to), text: message.text.isEmpty ? nil : message.text,
                    line: diagramLine(message.line), arrow: diagramArrow(message.arrow)))
        case .note(let note):
            .note(
                DiagramCardContent.Note(
                    over: Int(note.from), to: Int(note.to), place: diagramPlace(note.place), text: note.text))
        case nil:
            nil
        }
    }

    /// The direction of a flowchart; down for none or for one this app does not know.
    static func diagramDirection(_ direction: Hubloo_V1_DiagramDirection) -> DiagramDirection {
        switch direction {
        case .bottomTop: .bottomTop
        case .leftRight: .leftRight
        case .rightLeft: .rightLeft
        case .topBottom, .unspecified, .UNRECOGNIZED: .topBottom
        }
    }

    /// The outline of a node; a rectangle for none or for one this app does not know.
    static func diagramShape(_ shape: Hubloo_V1_DiagramShape) -> DiagramShape {
        switch shape {
        case .rounded: .rounded
        case .stadium: .stadium
        case .circle: .circle
        case .diamond: .diamond
        case .hexagon: .hexagon
        case .cylinder: .cylinder
        case .rectangle, .unspecified, .UNRECOGNIZED: .rectangle
        }
    }

    /// How a line is drawn; solid for none or for a way this app does not know.
    static func diagramLine(_ line: Hubloo_V1_DiagramLine) -> DiagramLine {
        switch line {
        case .dotted: .dotted
        case .thick: .thick
        case .solid, .unspecified, .UNRECOGNIZED: .solid
        }
    }

    /// The heads of a line; an arrowhead at its end for none or for heads this app does not know.
    static func diagramArrow(_ arrow: Hubloo_V1_DiagramArrow) -> DiagramArrow {
        switch arrow {
        case .none: .none
        case .both: .both
        case .cross: .cross
        case .end, .unspecified, .UNRECOGNIZED: .end
        }
    }

    /// Where a note stands; over its participants for none or for a place this app does not know.
    static func diagramPlace(_ place: Hubloo_V1_DiagramNotePlace) -> DiagramNotePlace {
        switch place {
        case .left: .left
        case .right: .right
        case .over, .unspecified, .UNRECOGNIZED: .over
        }
    }

    /// The view the diagram card hosts in its slot: none.
    @MainActor
    static func diagramView(_ entry: CardEntry, state: CardRowState, context: CardContext) -> AnyView? {
        nil
    }

    /// The answer the diagram card sends: none.
    static func diagramAnswer(
        for entry: CardEntry, state: CardRowState, context: CardContext
    ) -> Hubloo_V1_CardAnswer? {
        nil
    }

    /// Runs a command of the diagram card: it takes none.
    @MainActor
    static func performDiagram(
        _ command: String, entry: CardEntry, state: inout CardRowState, context: CardContext
    ) async -> Bool {
        false
    }
}
