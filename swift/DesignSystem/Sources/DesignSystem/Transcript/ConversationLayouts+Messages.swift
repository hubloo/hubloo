#if os(macOS)
    import AppKit

    extension ConversationLayouts {
        /// PeerMessageCard is what frames a message one agent sent another: the line naming the
        /// other agent, the state of the sending, and the title of what came back.
        public struct PeerMessageCard: Sendable, Hashable {
            /// The line over the message, which names its recipient or its sender.
            public var header: String
            /// The title of the well under the message: the reply, or why it was not delivered.
            public var replyHeader: String
            /// The state of the sending, nil for a message that has no state of its own.
            public var status: ActivityStatus?
            /// The session of the sender, which a click on the header opens; nil for a header that
            /// opens nothing.
            public var senderSessionID: String?

            public init(
                header: String, replyHeader: String = "", status: ActivityStatus? = nil, senderSessionID: String? = nil
            ) {
                self.header = header
                self.replyHeader = replyHeader
                self.status = status
                self.senderSessionID = senderSessionID
            }
        }

        /// The command that opens the session whose agent sent a message.
        public static func openSenderCommand(_ sessionID: String) -> String { "sender/open/\(sessionID)" }

        /// The width a message between agents laid out at width gives its text.
        public static func peerBodyWidth(_ width: CGFloat) -> CGFloat {
            max(width - peerTextLeft - Spacing.m, 1)
        }

        /// The width a message between agents laid out at width gives the text of its reply.
        public static func peerReplyWidth(_ width: CGFloat) -> CGFloat {
            wellBodyWidth(max(width - Spacing.m * 2, 1))
        }

        /// Where the text of a message between agents starts: under its header, past its icon.
        private static var peerTextLeft: CGFloat { Spacing.m + IconSize.medium.points + Spacing.s }

        /// A message between agents: a grey card whose header names the other agent, the text
        /// under it, laid out at `peerBodyWidth`, and the reply in a well, laid out at
        /// `peerReplyWidth`. The texts are selected and copied as those of any message; the headers
        /// are labels.
        public static func peerMessage(
            _ card: PeerMessageCard, body: RowLayout, reply: RowLayout?, width: CGFloat
        ) -> RowLayout {
            var result = RowLayout(width: width, height: 0)
            let padding = CGSize(width: Spacing.m, height: Spacing.s)
            let right = width - padding.width
            var top = padding.height
            let header = peerHeader(card, left: padding.width, top: top, right: right)
            result.append(header)
            top += header.height
            if body.height > 0 {
                top += Spacing.xs
                result.append(body.offset(right: peerTextLeft, down: top))
                top += body.height
            }
            if let reply {
                top += Spacing.s
                let well = peerWell(title: card.replyHeader, body: reply, width: max(right - padding.width, 1))
                result.append(well.offset(right: padding.width, down: top))
                top += well.height
            }
            top += padding.height
            result.items.insert(
                .fill(CGRect(x: 0, y: 0, width: width, height: top), radius: Radius.card, color: .surfaceSecondary),
                at: 0)
            result.height = top
            return result
        }

        /// The header of a message between agents: its icon, the label naming the other agent, which
        /// opens the session of a sender, and the state of the sending at the end of the line.
        private static func peerHeader(
            _ card: PeerMessageCard, left: CGFloat, top: CGFloat, right: CGFloat
        ) -> RowLayout {
            var result = RowLayout(width: right, height: 0)
            let icon = IconSize.medium.points
            let statusWidth = card.status == nil ? 0 : icon + Spacing.s
            let textX = left + icon + Spacing.s
            let label = TextBlock(
                NativeText.label(card.header, style: .heading, color: .textSecondary, weight: .regular),
                width: max(right - textX - statusWidth, 1), maximumLines: 1, lineBreak: .byTruncatingTail,
                selectable: false)
            let height = max(label.size.height, icon)
            result.items.append(
                .symbol(
                    .message, frame: CGRect(x: left, y: top, width: icon, height: height), size: .medium,
                    color: .textSecondary, rotation: 0))
            result.items.append(
                .text(label, origin: CGPoint(x: textX, y: top + (height - label.size.height) / 2), clip: nil))
            if let sessionID = card.senderSessionID {
                let frame = CGRect(x: left, y: top, width: textX + label.size.width - left, height: height)
                result.hits.append(
                    RowHit(frame, action: .command(openSenderCommand(sessionID)), label: card.header))
            }
            if let status = card.status {
                let frame = CGRect(x: right - icon, y: top, width: icon, height: height)
                if let item = statusItem(status, in: frame) { result.items.append(item) }
            }
            result.height = height
            return result
        }

        /// A text in a well under a small grey title: the reply to a message, the prompt of a
        /// sub-agent. The body is laid out at `wellBodyWidth(width)`.
        static func peerWell(title: String, body: RowLayout, width: CGFloat) -> RowLayout {
            var result = RowLayout(width: width, height: 0)
            let inner = wellBodyWidth(width)
            var top = Spacing.s
            if !title.isEmpty {
                let label = TextBlock(
                    NativeText.label(title, style: .subtitle, color: .textSecondary), width: inner, maximumLines: 1,
                    lineBreak: .byTruncatingTail, selectable: false)
                result.items.append(.text(label, origin: CGPoint(x: Spacing.m, y: top), clip: nil))
                top += label.size.height + Spacing.xxs
            }
            result.append(body.offset(right: Spacing.m, down: top))
            top += body.height + Spacing.s
            result.items.insert(
                .fill(CGRect(x: 0, y: 0, width: width, height: top), radius: Radius.well, color: .surfaceWell), at: 0)
            result.height = top
            return result
        }

        /// What the app itself says in the conversation, laid out as a text of the agent (`AgentText`): a
        /// label, which the reader neither selects nor copies among the messages.
        public static func appMessage(
            _ text: AttributedString, readingSize: ReadingSize, width: CGFloat
        ) -> RowLayout {
            let style = NativeText.Style(role: .text, readingSize: readingSize)
            let block = TextBlock(NativeText.reading(text, style: style), width: width, selectable: false)
            return RowLayout(width: width, height: block.size.height, items: [.text(block, origin: .zero, clip: nil)])
        }

        /// The icon of a state: a spinner while it works, its symbol otherwise.
        static func statusItem(_ status: ActivityStatus, in frame: CGRect) -> DrawItem? {
            if status == .working {
                return .spinner(frame.insetBy(dx: 0, dy: (frame.height - IconSize.medium.points) / 2), color: .accent)
            }
            return status.symbol.map {
                .symbol($0, frame: frame, size: .medium, color: NativeColor(status), rotation: 0)
            }
        }
    }
#endif
