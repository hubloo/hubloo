import Kit

extension ChatModel {
    /// The ids of the cards the chat shows waiting for an answer, in its order, which a message of
    /// the composer answers: read from the rows, never from the cards the builder kept, which hold
    /// those a rewind took out of the conversation.
    var waitingCardIDs: [String] {
        rows.compactMap { row in
            guard case .card(let entry) = row, entry.card.state == .waiting else { return nil }
            return entry.card.cardID
        }
    }
}
