import Foundation

/// The text the agents write, placed in the text of the items it goes into.
extension Store {
    /// Places the live text of item after the text the durable item holds, at once, so the row shows
    /// the two in the same pass: drops what that text holds of it, all of it once it holds the text
    /// streamed so far.
    func settleLiveText(of item: Hubloo_V1_Item) {
        let sessionID = item.sessionID
        guard var span = liveSpans[sessionID]?[item.id] else { return }
        var shown: String?
        if let text = item.streamedText, span.hold(text.utf8.count) {
            liveSpans[sessionID]?[item.id] = span
            shown = span.shown
        } else {
            liveSpans[sessionID]?[item.id] = nil
        }
        changedSpans[sessionID]?.remove(item.id)
        showLiveText(shown, of: item.id, in: sessionID)
    }

    /// Shows text as the live text of an item, nil showing none, telling the readers of the session
    /// only when it changes.
    func showLiveText(_ text: String?, of itemID: String, in sessionID: String) {
        guard liveText[sessionID]?[itemID] != text else { return }
        liveText[sessionID, default: [:]][itemID] = text
    }

    /// Places a text delta in the span of its item, and tells whether the span grew. The first delta
    /// of an item is placed after the text the lists held give it: a delta of text it holds brings
    /// nothing.
    func take(_ delta: Hubloo_V1_TextDelta, of sessionID: String) -> Bool {
        let offset = Int(delta.offset)
        if let grew = liveSpans[sessionID]?[delta.itemID]?.append(delta.text, at: offset) {
            guard grew else { return false }
        } else {
            let held = heldText(of: delta.itemID, in: sessionID)?.utf8.count ?? 0
            guard let span = LiveSpan(delta.text, at: offset, held: held) else { return false }
            liveSpans[sessionID, default: [:]][delta.itemID] = span
        }
        changedSpans[sessionID, default: []].insert(delta.itemID)
        return true
    }

    /// The text the lists held give an item that text deltas append to; nil when none holds it.
    func heldText(of itemID: String, in sessionID: String) -> String? {
        for list in itemLists.keys where list.sessionID == sessionID {
            if let item = itemLists.item(itemID, in: list) { return item.streamedText }
        }
        return nil
    }
}
