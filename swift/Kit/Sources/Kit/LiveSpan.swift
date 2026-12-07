/// LiveSpan is the text streamed into an item, placed in the text of the item by the offsets of its
/// deltas, in bytes of UTF-8. It shows after the text the store holds of the item once it starts
/// where that text ends; until then, the deltas the stream sent while the app was not listening are
/// missing between them, and the next durable event of the item fills the gap. A delta past its end
/// is dropped for the same reason: what came in between was lost.
struct LiveSpan: Equatable {
    /// Where the text starts in the text of the item.
    private(set) var start: Int
    /// The text streamed from start.
    private(set) var text: String
    /// The length of the text the store holds of the item; 0 for an item it does not hold.
    private(set) var held: Int

    /// Where the text ends in the text of the item.
    var end: Int { start + text.utf8.count }

    /// The text that shows after the text held of the item; nil while text is missing between them.
    var shown: String? { start == held ? text : nil }

    /// The span of a delta at offset in the text of an item whose text held is held bytes long; nil
    /// when that text holds the whole delta already, or disagrees with it.
    init?(_ text: String, at offset: Int, held: Int) {
        start = offset
        self.text = text
        self.held = offset
        guard hold(held) else { return nil }
    }

    /// Appends what a delta at offset brings past the end, and tells whether the text grew: a delta
    /// it holds, one past its end, or one that starts inside a character of it brings nothing.
    mutating func append(_ delta: String, at offset: Int) -> Bool {
        let end = end
        guard offset <= end, offset + delta.utf8.count > end,
            let rest = String(delta.utf8.dropFirst(end - offset))
        else { return false }
        text += rest
        return true
    }

    /// Places the span after the text the store now holds of the item, length bytes long, dropping
    /// what that text holds of it. It tells whether anything is left to show: nothing is once that
    /// text holds it all, or ends inside a character of it, where the two disagree.
    mutating func hold(_ length: Int) -> Bool {
        held = length
        guard length < end else { return false }
        guard length > start else { return true }
        guard let rest = String(text.utf8.dropFirst(length - start)) else { return false }
        text = rest
        start = length
        return true
    }
}

extension Hubloo_V1_Item {
    /// The text the text deltas of the item append to: that of an answer or of a plan; nil for an
    /// item of another kind.
    var streamedText: String? {
        switch content {
        case .agentText(let answer): answer.text
        case .plan(let plan): plan.text
        default: nil
        }
    }
}
