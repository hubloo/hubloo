import Foundation

#if os(macOS)
    import AppKit
#endif

/// DiagramCardContent is what a diagram card shows: a flowchart or a sequence diagram the agent
/// wrote in Mermaid, which the card lays out and draws with the rows of the conversation.
public enum DiagramCardContent: Sendable, Hashable {
    /// Nodes and the edges between them, laid out in ranks.
    case flowchart(Flowchart)
    /// Participants side by side, and the messages between them from top to bottom.
    case sequence(SequenceDiagram)

    /// Flowchart is a flowchart: nodes, and the edges between them.
    public struct Flowchart: Sendable, Hashable {
        /// The way the ranks run.
        public var direction: DiagramDirection
        /// The nodes, in the order the agent named them, which each rank keeps where it can.
        public var nodes: [Node]
        /// The edges, between nodes of `nodes` named by their index.
        public var edges: [Edge]

        public init(direction: DiagramDirection = .topBottom, nodes: [Node], edges: [Edge]) {
            self.direction = direction
            self.nodes = nodes
            self.edges = edges
        }
    }

    /// Node is a node of a flowchart.
    public struct Node: Sendable, Hashable {
        /// Its text, its lines split by a line feed.
        public var label: String
        /// Its outline.
        public var shape: DiagramShape
        /// Whether the agent points the reader at it: its outline heavier, its label in bold,
        /// and VoiceOver says so.
        public var isHighlighted: Bool

        public init(_ label: String, shape: DiagramShape = .rectangle, isHighlighted: Bool = false) {
            self.label = label
            self.shape = shape
            self.isHighlighted = isHighlighted
        }
    }

    /// Edge is an edge of a flowchart, from the node at index source to the node at index target.
    public struct Edge: Sendable, Hashable {
        public var source: Int
        public var target: Int
        /// The text along the edge; nil for none.
        public var label: String?
        public var line: DiagramLine
        public var arrow: DiagramArrow

        public init(
            from source: Int, to target: Int, label: String? = nil, line: DiagramLine = .solid,
            arrow: DiagramArrow = .end
        ) {
            self.source = source
            self.target = target
            self.label = label
            self.line = line
            self.arrow = arrow
        }
    }

    /// SequenceDiagram is a sequence diagram: participants, and the steps between them in order.
    public struct SequenceDiagram: Sendable, Hashable {
        /// The participants, from left to right.
        public var participants: [Participant]
        /// The messages and the notes, in the order they happen.
        public var steps: [Step]

        public init(participants: [Participant], steps: [Step]) {
            self.participants = participants
            self.steps = steps
        }
    }

    /// Participant is a participant of a sequence diagram.
    public struct Participant: Sendable, Hashable {
        /// Its name, its lines split by a line feed.
        public var label: String
        /// Whether it is a person, drawn as a figure rather than a box.
        public var isActor: Bool
        /// Whether the agent points the reader at it, as a highlighted node.
        public var isHighlighted: Bool

        public init(_ label: String, isActor: Bool = false, isHighlighted: Bool = false) {
            self.label = label
            self.isActor = isActor
            self.isHighlighted = isHighlighted
        }
    }

    /// Step is a step of a sequence diagram.
    public enum Step: Sendable, Hashable {
        /// A message from a participant to another, or to itself.
        case message(Message)
        /// A note beside or over participants.
        case note(Note)
    }

    /// Message is a message of a sequence diagram, from the participant at index sender to the one
    /// at index receiver.
    public struct Message: Sendable, Hashable {
        public var sender: Int
        public var receiver: Int
        /// Its text; nil for none.
        public var text: String?
        /// Solid for a call, dotted for a reply.
        public var line: DiagramLine
        public var arrow: DiagramArrow

        public init(
            from sender: Int, to receiver: Int, text: String? = nil, line: DiagramLine = .solid,
            arrow: DiagramArrow = .end
        ) {
            self.sender = sender
            self.receiver = receiver
            self.text = text
            self.line = line
            self.arrow = arrow
        }
    }

    /// Note is a note of a sequence diagram, by the participants from the index first to the index
    /// last, the same for one.
    public struct Note: Sendable, Hashable {
        public var first: Int
        public var last: Int
        public var place: DiagramNotePlace
        public var text: String

        public init(over first: Int, to last: Int? = nil, place: DiagramNotePlace = .over, text: String) {
            self.first = first
            self.last = last ?? first
            self.place = place
            self.text = text
        }
    }
}

/// DiagramDirection is the way the ranks of a flowchart run.
public enum DiagramDirection: Sendable, Hashable, CaseIterable {
    case topBottom
    case bottomTop
    case leftRight
    case rightLeft
}

/// DiagramShape is the outline of a node of a flowchart.
public enum DiagramShape: Sendable, Hashable, CaseIterable {
    /// A rectangle, its corners barely round.
    case rectangle
    /// A rectangle with round corners.
    case rounded
    /// A rectangle with round ends.
    case stadium
    /// A circle.
    case circle
    /// A rhombus: a decision.
    case diamond
    /// A hexagon.
    case hexagon
    /// A cylinder: a store of data.
    case cylinder
}

/// DiagramLine is how a line of a diagram is drawn.
public enum DiagramLine: Sendable, Hashable, CaseIterable {
    case solid
    case dotted
    case thick
}

/// DiagramArrow is where the heads of a line of a diagram stand.
public enum DiagramArrow: Sendable, Hashable, CaseIterable {
    /// One arrowhead, at the end the line reaches.
    case end
    /// No head.
    case none
    /// An arrowhead at each end.
    case both
    /// A cross at the end the line reaches: refused or lost.
    case cross
}

/// DiagramNotePlace is where a note of a sequence diagram stands.
public enum DiagramNotePlace: Sendable, Hashable, CaseIterable {
    /// Over its participants, spanning them.
    case over
    /// On the left of its participant.
    case left
    /// On the right of its participant.
    case right
}

#if os(macOS)
    extension ConversationLayouts {
        /// The body of a diagram card: the diagram drawn natively, centered in the width. A
        /// flowchart lays its nodes out in ranks along its direction, its edges curves between them,
        /// turned or written smaller when it would not fit the width; a sequence diagram stands its
        /// participants in columns over dashed lifelines, its messages arrows between them from top
        /// to bottom. Its labels are texts of the conversation the reader selects; its lines are
        /// grey, and what the agent highlights is outlined heavier and labelled in bold.
        /// VoiceOver reads it as a sentence per edge or step, then what is highlighted.
        public static func diagramBody(_ content: DiagramCardContent, width: CGFloat, locale: Locale) -> RowLayout {
            var result =
                switch content {
                case .flowchart(let flowchart): FlowchartLayout.best(flowchart, width: width)
                case .sequence(let sequence): SequenceLayout(sequence, width: width).layout()
                }
            result.accessibilityLabel = diagramSpokenText(content, locale: locale)
            return result
        }

        /// What VoiceOver says of a diagram, in place of its labels: a sentence per edge of a
        /// flowchart, then its nodes without an edge, or the participants of a sequence diagram,
        /// then a sentence per step; and last, what the agent highlights.
        private static func diagramSpokenText(_ content: DiagramCardContent, locale: Locale) -> String {
            let words = DiagramWords(locale: locale)
            var lines: [String] = []
            let highlighted: [String]
            switch content {
            case .flowchart(let flowchart):
                let nodes = flowchart.nodes
                var linked = Set<Int>()
                for edge in flowchart.edges
                where nodes.indices.contains(edge.source) && nodes.indices.contains(edge.target) {
                    linked.formUnion([edge.source, edge.target])
                    let link = words.link(nodes[edge.source].label, nodes[edge.target].label, arrow: edge.arrow)
                    lines.append(AccessibilityText.sentence([link, edge.label.map(DiagramWords.spoken)]))
                }
                lines += nodes.indices.filter { !linked.contains($0) }.map { DiagramWords.spoken(nodes[$0].label) }
                highlighted = nodes.filter(\.isHighlighted).map(\.label)
            case .sequence(let sequence):
                let names = sequence.participants.map(\.label)
                lines.append(words.participants(names))
                lines += sequence.steps.compactMap { words.step($0, names: names) }
                highlighted = sequence.participants.filter(\.isHighlighted).map(\.label)
            }
            if !highlighted.isEmpty { lines.append(words.highlighted(highlighted)) }
            return lines.filter { !$0.isEmpty }.joined(separator: "\n")
        }
    }

    /// DiagramWords writes what VoiceOver says of a diagram in the language of its reader.
    private struct DiagramWords {
        let locale: Locale

        /// A label on one line, as VoiceOver reads it.
        static func spoken(_ label: String) -> String {
            label.split(whereSeparator: \.isNewline).joined(separator: " ")
        }

        /// A line from source to target, said by its heads.
        func link(_ source: String, _ target: String, arrow: DiagramArrow) -> String {
            let (origin, destination) = (Self.spoken(source), Self.spoken(target))
            let words: LocalizedStringResource =
                switch arrow {
                case .end:
                    LocalizedStringResource("\(origin) to \(destination)", table: "CardDiagram", bundle: #bundle)
                case .none:
                    LocalizedStringResource(
                        "\(origin) linked to \(destination)", table: "CardDiagram", bundle: #bundle)
                case .both:
                    LocalizedStringResource(
                        "\(origin) and \(destination), both ways", table: "CardDiagram", bundle: #bundle)
                case .cross:
                    LocalizedStringResource(
                        "\(origin) to \(destination), failed", table: "CardDiagram", bundle: #bundle)
                }
            return words.string(in: locale)
        }

        /// The participants of a sequence diagram, in their order.
        func participants(_ names: [String]) -> String {
            let list = names.map(Self.spoken).formatted(.list(type: .and).locale(locale))
            return LocalizedStringResource("Participants: \(list)", table: "CardDiagram", bundle: #bundle)
                .string(in: locale)
        }

        /// A step of a sequence diagram, nil for one naming a participant it does not hold.
        func step(_ step: DiagramCardContent.Step, names: [String]) -> String? {
            switch step {
            case .message(let message):
                guard names.indices.contains(message.sender), names.indices.contains(message.receiver) else {
                    return nil
                }
                let link = link(names[message.sender], names[message.receiver], arrow: message.arrow)
                return AccessibilityText.sentence([link, message.text.map(Self.spoken)])
            case .note(let note):
                guard names.indices.contains(note.first), names.indices.contains(note.last) else { return nil }
                let spanned = Array(Set([note.first, note.last])).sorted().map { Self.spoken(names[$0]) }
                let list = spanned.formatted(.list(type: .and).locale(locale))
                let spot = LocalizedStringResource("Note on \(list)", table: "CardDiagram", bundle: #bundle)
                return AccessibilityText.sentence([spot.string(in: locale), Self.spoken(note.text)])
            }
        }

        /// What the agent highlights.
        func highlighted(_ labels: [String]) -> String {
            let list = labels.map(Self.spoken).formatted(.list(type: .and).locale(locale))
            return LocalizedStringResource("Highlighted: \(list)", table: "CardDiagram", bundle: #bundle)
                .string(in: locale)
        }
    }
#endif
